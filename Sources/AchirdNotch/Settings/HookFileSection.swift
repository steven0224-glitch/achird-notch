import AchirdCore
import SwiftUI

/// 훅 설정 파일 하나의 상태·설치·제거(미리보기 → 저장). Claude·GPT 화면이 함께 쓴다.
/// 파일은 창을 열 때와 쓴 뒤에만 한 번 읽는다. 저장은 미리보기를 만든 바로 그 원문을 `expectedOriginal` 로 넘겨,
/// 그사이 다른 프로그램이 파일을 고쳤으면 쓰지 않고 다시 읽는다(덮지 않는다).
struct HookFileSection<Extra: View>: View {
    let hooks: HookInstaller.Hooks
    let url: URL
    let footer: String
    var savedNote = String(localized: "저장했습니다.")
    /// 노치 훅과 함께 두는 다른 앱의 훅 상태를 보인다(Claude 만).
    var showsLogi = false
    let log: (String, [String: String]) -> Void
    var onReload: () -> Void = {}
    @ViewBuilder let extra: Extra

    private struct Disk {
        /// 읽은 원문. 파일이 없거나 열지 못했으면 빈 Data.
        var original = Data()
        var exists = false
        /// 파일은 있는데 열지 못함(권한·끊긴 심링크 등). 이때는 계획·쓰기를 하지 않는다.
        var readFailed = false
        var isSymlink = false
        var status: HookStatus?
        /// 뺄 노치 훅이 있다.
        var removable = false
    }

    private struct Plan {
        enum Action: String { case install, uninstall }
        let action: Action
        let text: String
        /// 계획을 만든 원문(`expectedOriginal`).
        let original: Data
        let hooksPreview: String
    }

    @State private var disk = Disk()
    @State private var plan: Plan?
    @State private var message: (text: String, isError: Bool)?

    private var file: String { url.lastPathComponent }

    var body: some View {
        Section {
            extra
            LabeledContent("훅 상태") {
                Text(statusText).foregroundStyle((disk.readFailed || disk.status?.isObject == false) && disk.exists ? .red : .secondary)
            }
            if showsLogi, disk.status?.hasLogi == true {
                LabeledContent("Logi 훅") {
                    Text("있음 (그대로 둡니다)").foregroundStyle(.secondary)
                }
            }
            if missingCount > 0 {
                Text("앱이 새로 쓰는 훅 \(missingCount)개가 빠져 있습니다. 아래 설치…를 누르면 빠진 것만 더합니다. 더하기 전에도 나머지 기능은 그대로 동작합니다.")
                    .font(.caption).foregroundStyle(.orange)
            }
            if let old = disk.status?.oursOutdated.count, old > 0 {
                Text("설치된 훅 \(old)개가 옛 설정입니다. 아래 설치…를 누르면 그 훅의 명령과 시간만 바꿉니다.")
                    .font(.caption).foregroundStyle(.orange)
            }
            if disk.isSymlink {
                Label("\(file)이 심링크라 저장하지 않습니다. 링크를 풀고 이 Mac의 실제 파일로 둔 뒤 다시 여세요.",
                      systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
            }
            HStack {
                Button("설치…") { makePlan(.install) }.disabled(disk.readFailed || upToDate)
                Button("제거…") { makePlan(.uninstall) }.disabled(!disk.removable)
                Spacer()
                Button("다시 읽기") {
                    // 다시 읽은 뒤 이전 원문으로 만든 낡은 미리보기를 남기지 않는다.
                    plan = nil
                    message = nil
                    reload()
                }
            }
            if let plan {
                VStack(alignment: .leading, spacing: 6) {
                    Text(plan.action == .install ? "설치하면 hooks가 이렇게 바뀝니다" : "제거하면 hooks가 이렇게 바뀝니다")
                        .font(.callout.weight(.semibold))
                    ScrollView {
                        Text(plan.hooksPreview)
                            .font(.system(size: 10, design: .monospaced))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(height: 180)
                    HStack {
                        Spacer()
                        Button("취소") { self.plan = nil }
                        Button("저장") { write(plan) }.disabled(disk.isSymlink)
                    }
                }
            }
            if let message {
                Text(message.text).font(.caption).foregroundStyle(message.isError ? .red : .secondary)
            }
        } header: {
            Text("훅 (\((url.path as NSString).abbreviatingWithTildeInPath))").onAppear { reload() }
        } footer: {
            FootNote(String(localized: "hooks 값만 바꾸고 나머지는 그대로 둡니다. 저장하기 전에 같은 폴더에 \(file).achird-backup-날짜 백업을 만듭니다. ") + footer)
        }
    }

    private var statusText: String {
        guard disk.exists else { return String(localized: "설치 안 됨") }
        guard !disk.readFailed else { return String(localized: "읽을 수 없음 (파일을 열지 못함)") }
        guard let status = disk.status, status.isObject else { return String(localized: "읽을 수 없음 (JSON 객체가 아님)") }
        return status.oursInstalled.isEmpty ? String(localized: "설치 안 됨") : String(localized: "설치됨 \(status.oursInstalled.count)/\(hooks.events.count)")
    }

    /// 설치해 둔 훅에서 빠진 수. 하나도 설치하지 않았으면 0(빠진 게 아니라 아직 설치 전이다).
    private var missingCount: Int {
        guard let status = disk.status, !status.oursInstalled.isEmpty else { return 0 }
        return status.oursMissing.count
    }

    /// 빠지거나 낡은 훅이 없어 설치할 것이 없다.
    private var upToDate: Bool {
        guard let status = disk.status, status.isObject else { return false }
        return !status.oursInstalled.isEmpty && status.oursMissing.isEmpty && status.oursOutdated.isEmpty
    }

    // MARK: 동작

    private func reload() {
        var next = Disk()
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        next.exists = attributes != nil
        next.isSymlink = attributes?[.type] as? FileAttributeType == .typeSymbolicLink
        let read = next.exists ? (try? Data(contentsOf: url)) : Data()
        next.readFailed = read == nil
        next.original = read ?? Data()
        // 열지 못했으면 빈 자리표시로 분석하지 않는다(실제 파일에 무엇이 있는지 모른다).
        if !next.readFailed {
            let input = Self.planningInput(next.original)
            next.status = HookInstaller.analyze(input, hooks: hooks)
            if case .success(let text) = HookInstaller.plannedUninstall(input) { next.removable = Data(text.utf8) != input }
        }
        disk = next
        onReload()
    }

    /// 파일이 없으면 빈 객체로 계획한다(쓸 때 `expectedOriginal` 은 빈 Data 그대로).
    private static func planningInput(_ original: Data) -> Data { original.isEmpty ? Data("{}\n".utf8) : original }

    private func makePlan(_ action: Plan.Action) {
        message = nil
        guard !disk.readFailed else {
            plan = nil
            message = (String(localized: "\(file)을 열지 못해 고치지 않습니다."), true)
            return
        }
        let input = Self.planningInput(disk.original)
        let result = action == .install ? HookInstaller.plannedInstall(input, hooks: hooks) : HookInstaller.plannedUninstall(input)
        switch result {
        case .success(let text):
            if action == .uninstall, Data(text.utf8) == input {
                plan = nil
                message = (String(localized: "뺄 노치 훅이 없습니다."), false)
                return
            }
            plan = Plan(action: action, text: text, original: disk.original, hooksPreview: Self.hooksPreview(text))
        case .failure(.alreadyInstalled):
            plan = nil
            message = (String(localized: "노치 훅이 이미 모두 설치되어 있습니다."), false)
        case .failure:
            plan = nil
            message = (String(localized: "안전하게 고칠 수 없는 형식이라(JSON 객체가 아니거나 CRLF 줄바꿈·BOM 등) 고치지 않습니다."), true)
        }
    }

    private static func hooksPreview(_ text: String) -> String {
        guard let root = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] else { return text }
        guard let hooks = root["hooks"],
              let data = try? JSONSerialization.data(withJSONObject: hooks, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        else { return String(localized: "(hooks 없음)") }
        return String(decoding: data, as: UTF8.self)
    }

    private func write(_ plan: Plan) {
        do {
            try HookInstaller.write(plan.text, to: url, expectedOriginal: plan.original, now: Date(), fileManager: .default)
            log("hooks", ["action": plan.action.rawValue, "result": "ok"])
            self.plan = nil
            reload()
            message = (plan.action == .install ? savedNote : String(localized: "저장했습니다."), false)
        } catch InstallError.changedSinceRead {
            log("hooks", ["action": plan.action.rawValue, "result": "changedSinceRead"])
            reload()
            makePlan(plan.action)
            // 새 미리보기가 있을 때만 다시 쓰라고 한다. 없으면(이미 설치됨·뺄 훅 없음·못 읽음) 그 이유를 그대로 보인다.
            if self.plan != nil {
                message = (String(localized: "미리보기를 만든 뒤 파일이 바뀌어 저장하지 않았습니다. 다시 읽었으니 새 미리보기를 확인하고 다시 저장하세요."), true)
            } else if let reason = message {
                message = (String(localized: "파일이 바뀌어 다시 읽었습니다. ") + reason.text, reason.isError)
            }
        } catch InstallError.symlink {
            log("hooks", ["action": plan.action.rawValue, "result": "symlink"])
            reload()
            message = (String(localized: "\(file)이 심링크라 저장하지 않았습니다."), true)
        } catch {
            log("hooks", ["action": plan.action.rawValue, "result": "error"])
            message = (String(localized: "저장하지 못했습니다: \(error.localizedDescription)"), true)
        }
    }
}
