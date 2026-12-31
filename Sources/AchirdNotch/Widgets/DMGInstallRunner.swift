import AchirdCore
import AppKit

/// DMG 설치 한 건의 화면 쪽: 진행 라이브 액티비티, 확인 창, 결과 표시. 순서와 이미지 꺼내기는 `DMGInstallFlow` 가 맡는다.
/// 로그에는 종류·확인 결과(예/아니오)·걸린 시간만 남는다(앱 이름·경로 없음).
@MainActor
final class DMGInstallRunner {
    private let progress: TaskProgressCenter
    private let eventLog: EventLog
    private let destination: URL
    private var isBusy = false

    init(services: Services, destination: URL = URL(filePath: "/Applications", directoryHint: .isDirectory)) {
        progress = services.taskProgress
        eventLog = services.eventLog
        self.destination = destination
    }

    func install(dmgAt url: URL) {
        // 확인 창이 둘 겹치지 않게 한 번에 하나만 한다.
        guard !isBusy else {
            progress.finish("dmg-busy", title: String(localized: "다른 설치 중"), outcome: .failure)
            return
        }
        isBusy = true
        let id = "dmg-\(UUID().uuidString)"
        let progress = progress
        let eventLog = eventLog
        Task {
            let report = await DMGInstallFlow.run(
                dmg: url, destination: destination,
                log: { eventLog.log("dmg", $0, $1) },
                stage: { stage in await progress.begin(id, title: Self.title(for: stage)) },
                confirm: { [weak self] plan in await self?.confirm(plan) ?? false })
            finish(id, report)
            if report.outcome == .failed(.oldAppInTrash) { await explainOldAppInTrash() }
            isBusy = false
        }
    }

    /// 결과를 라이브 액티비티에 띄운다. 이미지를 못 꺼냈으면 어떤 결과든 그 사실이 보인다(남은 이미지는 보이지 않는 마운트라 놓치기 쉽다).
    private func finish(_ id: String, _ report: DMGInstallFlow.Report) {
        let stuck = !report.detached
        let stuckSeconds: TimeInterval = 6
        switch report.outcome {
        case .installed:
            progress.finish(id, title: stuck ? String(localized: "설치됨 · 꺼내기 실패") : String(localized: "설치 완료"), outcome: stuck ? .failure : .success,
                            seconds: stuck ? stuckSeconds : 2.5)
        case .cancelled where !stuck:
            progress.end(id)
        case .cancelled:
            progress.finish(id, title: String(localized: "꺼내기 실패"), outcome: .failure, seconds: stuckSeconds)
        case .noApp:
            progress.finish(id, title: stuck ? String(localized: "꺼내기 실패") : String(localized: "설치할 앱 없음"), outcome: .failure, seconds: stuck ? stuckSeconds : 2.5)
        case .failed(let error):
            progress.finish(id, title: stuck ? String(localized: "꺼내기 실패") : Self.failureTitle(error), outcome: .failure, seconds: stuck ? stuckSeconds : 2.5)
        }
    }

    /// 새 앱을 놓지 못했고 휴지통의 기존 앱도 되돌리지 못한 드문 경우: 날개 문구만으로는 부족해 창으로 알린다.
    private func explainOldAppInTrash() async {
        let alert = NSAlert()
        alert.messageText = String(localized: "기존 앱이 휴지통에 있습니다")
        alert.informativeText = String(localized: "새 앱을 설치하지 못했고, 휴지통으로 옮긴 기존 앱을 원래 자리로 되돌리지도 못했습니다. 휴지통에서 해당 앱을 선택해 ‘되돌려놓기’를 하세요.")
        alert.alertStyle = .warning
        alert.addButton(withTitle: String(localized: "확인"))
        _ = await alert.runModalAfterActivating()
    }

    // MARK: 확인 창

    /// 앱 이름·버전·서명/Gatekeeper 결과·기존 앱 여부를 보여 주고 설치할지 묻는다. 확인이 하나라도 실패했으면 취소가 기본 단추다.
    private func confirm(_ plan: DMGInstallFlow.Plan) async -> Bool {
        let verified = plan.verification.codesignOK && plan.verification.gatekeeperOK
        var lines: [String] = []
        if let version = plan.info.version { lines.append(String(localized: "버전 \(version)")) }
        lines.append(String(localized: "설치 위치: \(destination.path(percentEncoded: false))"))
        lines.append(plan.verification.summary)
        if !verified { lines.append(String(localized: "서명 또는 Gatekeeper 확인을 통과하지 못했습니다. 받은 곳을 알고 믿을 수 있을 때만 설치하세요.")) }
        if let old = plan.existing {
            lines.append(String(localized: "같은 이름의 앱\(old.version.map { String(localized: "(버전 \($0))") } ?? "")이 이미 있습니다. 설치하면 기존 앱을 휴지통으로 옮깁니다."))
        }
        lines.append(String(localized: "설치한 앱은 자동으로 실행하지 않습니다."))

        let alert = NSAlert()
        alert.messageText = String(localized: "“\(plan.info.name)” 설치")
        alert.informativeText = lines.joined(separator: "\n")
        alert.icon = NSWorkspace.shared.icon(forFile: plan.app.path(percentEncoded: false))
        alert.alertStyle = verified ? .informational : .warning
        let install = plan.existing == nil ? String(localized: "설치") : String(localized: "교체하고 설치")
        if verified {
            alert.addButton(withTitle: install)
            alert.addButton(withTitle: String(localized: "취소")).keyEquivalent = "\u{1b}"
        } else {
            alert.addButton(withTitle: String(localized: "취소"))
            alert.addButton(withTitle: String(localized: "그래도 \(install)")).hasDestructiveAction = true
        }
        return await alert.runModalAfterActivating() == (verified ? .alertFirstButtonReturn : .alertSecondButtonReturn)
    }

    // MARK: 표시

    private static func title(for stage: DMGInstallFlow.Stage) -> String {
        switch stage {
        case .opening: String(localized: "이미지 여는 중")
        case .verifying: String(localized: "서명 확인 중")
        case .awaitingConfirmation: String(localized: "설치 확인 대기")
        case .installing: String(localized: "설치하는 중")
        }
    }

    private static func failureTitle(_ error: DMGError) -> String {
        switch error {
        case .attachFailed, .noMountPoint: String(localized: "이미지 열기 실패")
        case .timedOut: String(localized: "설치 시간 초과")
        case .exists: String(localized: "같은 이름 앱 있음")
        case .trashFailed: String(localized: "기존 앱 이동 실패")
        case .copyVerificationFailed: String(localized: "복사본 검증 실패")
        case .oldAppInTrash: String(localized: "기존 앱이 휴지통에")
        case .copyFailed, .sourceInvalid: String(localized: "복사 실패")
        case .detachFailed: String(localized: "설치 실패")
        }
    }
}
