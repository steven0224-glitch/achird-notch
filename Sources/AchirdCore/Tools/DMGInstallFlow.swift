import Foundation

/// DMG 한 개를 설치하는 순서: 열기 → 안의 앱 찾기·서명 확인 → (호출한 쪽의) 확인 → 복사 → 꺼내기.
/// 이 흐름이 붙인 이미지는 앱이 없든, 사용자가 취소하든, 복사가 실패하든 반드시 꺼낸다(꺼내기는 `work` 의 결과와 상관없이 한 곳에서만 부른다).
/// 사용자가 이미 붙여 둔 이미지(Finder 더블클릭·Safari 등)는 그 마운트를 읽기만 하고 꺼내지 않는다.
/// 화면은 모른다: 단계 알림(`stage`)과 확인(`confirm`)은 호출한 쪽이 채운다. 로그에는 종류·예/아니오·걸린 시간만 남긴다(이름·경로 없음).
public enum DMGInstallFlow {
    public enum Stage: Sendable { case opening, verifying, awaitingConfirmation, installing }

    /// 확인 창에 보여 줄 내용.
    public struct Plan: Sendable {
        public let app: URL
        public let info: AppInfo
        public let verification: Verification
        /// 대상에 이미 있는 같은 이름 앱. 있으면 확인 후 기존 앱을 휴지통으로 옮기고 바꾼다.
        public let existing: AppInfo?
    }

    public enum Outcome: Sendable, Equatable {
        case installed, cancelled, noApp
        case failed(DMGError)
    }

    public struct Report: Sendable {
        public let outcome: Outcome
        /// 이 흐름이 붙인 이미지가 더 이상 붙어 있지 않다. 사용자가 이미 붙여 둔 이미지는 꺼내지 않고 true 다.
        public let detached: Bool
    }

    /// 블로킹 도구 호출이 많아 메인 스레드 밖에서 돈다. `stage`·`confirm` 은 호출한 쪽이 메인 액터로 넘길 수 있다.
    @concurrent
    public static func run(dmg: URL, destination: URL, log: (@Sendable (String, [String: String]) -> Void)? = nil,
                           stage: @Sendable (Stage) async -> Void,
                           confirm: @Sendable (Plan) async -> Bool) async -> Report {
        await stage(.opening)
        let attachStart = Date()
        let attachment: Attachment
        do {
            attachment = try await offCooperativePool { try DMGInstaller.attachTracked(dmg) }
        } catch {
            let failure = error as? DMGError ?? .attachFailed
            log?("attach", ["ok": "no", "error": "\(failure)", "ms": ms(attachStart)])
            return Report(outcome: .failed(failure), detached: true)
        }
        log?("attach", ["ok": "yes", "owned": yn(attachment.ownsImage), "ms": ms(attachStart)])

        let outcome = await work(mount: attachment.mount, destination: destination, log: log, stage: stage, confirm: confirm)

        let detachStart = Date()
        let detached = await offCooperativePool { DMGInstaller.release(attachment) }
        log?("detach", ["ok": yn(detached), "owned": yn(attachment.ownsImage), "ms": ms(detachStart)])
        return Report(outcome: outcome, detached: detached)
    }

    /// 마운트된 이미지에서 하는 일. 던지지 않고 결과만 돌려줘서 부른 쪽이 항상 이미지를 꺼낼 수 있다.
    private static func work(mount: URL, destination: URL, log: (@Sendable (String, [String: String]) -> Void)?,
                             stage: @Sendable (Stage) async -> Void, confirm: @Sendable (Plan) async -> Bool) async -> Outcome {
        await stage(.verifying)
        let verifyStart = Date()
        guard let app = await offCooperativePool({ DMGInstaller.findInstallableApp(in: mount) }) else {
            log?("noApp", ["ms": ms(verifyStart)])
            return .noApp
        }
        let plan = await offCooperativePool {
            Plan(app: app, info: DMGInstaller.appInfo(of: app), verification: DMGInstaller.verify(app: app),
                 existing: DMGInstaller.existingCopy(of: app, in: destination).map { DMGInstaller.appInfo(of: $0) })
        }
        log?("verify", ["codesign": yn(plan.verification.codesignOK), "gatekeeper": yn(plan.verification.gatekeeperOK),
                        "existing": yn(plan.existing != nil), "ms": ms(verifyStart)])

        await stage(.awaitingConfirmation)
        guard await confirm(plan) else {
            log?("decision", ["choice": "cancel"])
            return .cancelled
        }
        log?("decision", ["choice": "install"])

        await stage(.installing)
        let installStart = Date()
        let replacing = plan.existing != nil
        do {
            // 원본 서명은 위에서 이미 확인했으므로 다시 확인하지 않고 그 결과를 넘긴다.
            _ = try await offCooperativePool {
                try DMGInstaller.install(app: app, into: destination, replaceExisting: replacing,
                                         sourceCodesignOK: plan.verification.codesignOK)
            }
            log?("install", ["result": "ok", "replaced": yn(replacing), "ms": ms(installStart)])
            return .installed
        } catch {
            let failure = error as? DMGError ?? .copyFailed
            log?("install", ["result": "\(failure)", "replaced": yn(replacing), "ms": ms(installStart)])
            return .failed(failure)
        }
    }

    /// 외부 도구 블로킹 실행을 Swift 협력 스레드 풀 밖의 GCD 큐에서 돌려 동시 OCR·스캔의 스레드 고갈을 막는다.
    private static func offCooperativePool<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async { continuation.resume(returning: work()) }
        }
    }

    private static func offCooperativePool<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                do { continuation.resume(returning: try work()) }
                catch { continuation.resume(throwing: error) }
            }
        }
    }

    private static func yn(_ value: Bool) -> String { value ? "yes" : "no" }
    private static func ms(_ start: Date) -> String { String(Int(Date().timeIntervalSince(start) * 1000)) }
}
