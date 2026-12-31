import AchirdCore
import SwiftUI

/// "Gemini 연동": 켜기·자동 펼침·끝남 알림, 노치 승인 대상 도구 선택, `~/.gemini/config/hooks.json` 훅 설치·제거(미리보기 → 쓰기).
struct GeminiPane: View {
    @Bindable var store: SettingsStore
    let center: GeminiCenter
    let connection: ClaudeCenter
    let log: (String, [String: String]) -> Void

    private struct Disk {
        var original = Data()
        var exists = false
        var readFailed = false
        var isSymlink = false
        var status: GeminiHookStatus?
        var dbExists = false
    }

    private struct Plan {
        enum Action: String { case install, uninstall }
        let action: Action
        let text: String
        let original: Data
    }

    @State private var disk = Disk()
    @State private var plan: Plan?
    @State private var message: (text: String, isError: Bool)?

    var body: some View {
        SettingsForm {
            Section {
                Toggle("Gemini 연동 켜기", isOn: $store.settings.geminiEnabled)
                Toggle("승인 요청이 오면 노치 펼치기", isOn: $store.settings.geminiAutoExpand)
                    .disabled(!store.settings.geminiEnabled)
                Toggle("작업이 끝나면 접힌 노치에 알림", isOn: $store.settings.geminiDoneNotice)
                    .disabled(!store.settings.geminiEnabled)
                Toggle("요금제 한도가 90%를 넘거나 초기화되면 접힌 노치에 알림", isOn: $store.settings.geminiLimitNotice)
                    .disabled(!store.settings.geminiEnabled)
                ConnectionProblemRow(problem: connection.connectionProblem)
            } footer: {
                FootNote(String(localized: "끄면 노치의 Gemini 페이지와 위성을 숨기고 요청을 받지 않습니다. 훅이 남아 있어도 승인은 Antigravity의 승인 창에서 그대로 묻습니다."))
            }

            approvalToolsSection
            hookSection
                .onChange(of: store.settings.geminiApprovalTools) {
                    // 승인 대상 도구를 바꾼 뒤 옛 도구 목록의 미리보기로 잘못 쓰지 않게 비운다.
                    plan = nil
                    message = nil
                    reload()
                }
        }
        .navigationTitle("Gemini 연동")
        .onAppear { reload() }
    }

    // MARK: 승인 대상 도구

    @ViewBuilder private var approvalToolsSection: some View {
        Section {
            ForEach(GeminiApp.configurableApprovalTools, id: \.id) { tool in
                Toggle(isOn: Binding(
                    get: { store.settings.geminiApprovalTools.contains(tool.id) },
                    set: { on in
                        if on { store.settings.geminiApprovalTools.insert(tool.id) }
                        else { store.settings.geminiApprovalTools.remove(tool.id) }
                    }
                )) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(tool.title)
                        Text(tool.detail).font(.caption).foregroundStyle(.secondary)
                    }
                }
                .disabled(!store.settings.geminiEnabled)
            }
        } header: {
            Text("노치에서 승인받을 도구")
        } footer: {
            FootNote(String(localized: "선택한 도구가 실행되기 직전에 노치 승인 카드를 띄웁니다. 선택하지 않은 도구는 Antigravity의 권한 설정을 그대로 따릅니다. 선택을 바꾸면 아래에서 훅을 다시 설치해야 적용됩니다."))
        }
    }

    // MARK: 훅

    @ViewBuilder private var hookSection: some View {
        Section {
            LabeledContent("Antigravity 대화 DB") {
                Text(!disk.dbExists ? "없음 (~/.gemini/antigravity/conversation_summaries.db)" : center.databaseUnreadable ? "읽지 못함" : "연결됨 (읽기 전용)")
                    .foregroundStyle(disk.dbExists && center.databaseUnreadable ? .red : .secondary)
            }
            LabeledContent("훅 상태") {
                Text(statusText).foregroundStyle((disk.readFailed || disk.status?.isObject == false) && disk.exists ? .red : .secondary)
            }
            if let others = disk.status?.otherHookNames, !others.isEmpty {
                LabeledContent("다른 훅") {
                    Text(others.joined(separator: ", ") + String(localized: " (그대로 둡니다)")).foregroundStyle(.secondary)
                }
            }
            if disk.isSymlink {
                Label("hooks.json이 심링크라 쓰지 않습니다. 링크를 풀고 실제 파일로 둔 뒤 다시 여세요.",
                      systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
            }
            HStack {
                Button("설치…") { makePlan(.install) }.disabled(disk.readFailed)
                Button("제거…") { makePlan(.uninstall) }.disabled(disk.readFailed || disk.status?.isInstalled != true)
                Spacer()
                Button("다시 읽기") {
                    // 다시 읽은 뒤 이전 파일 기준의 낡은 미리보기를 남기지 않는다.
                    plan = nil
                    message = nil
                    reload()
                }
            }
            if let plan {
                VStack(alignment: .leading, spacing: 6) {
                    Text(plan.action == .install ? "설치하면 hooks.json이 이렇게 바뀝니다" : "제거하면 hooks.json이 이렇게 바뀝니다")
                        .font(.callout.weight(.semibold))
                    ScrollView {
                        Text(plan.text)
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
            Text("훅 (~/.gemini/config/hooks.json)")
        } footer: {
            FootNote(String(localized: "`achird-notch` 키만 추가·제거하고 나머지 훅은 그대로 둡니다. 저장하기 전에 같은 폴더에 hooks.json.achird-backup-날짜 백업을 만듭니다."))
        }
    }

    private var statusText: String {
        guard disk.exists else { return String(localized: "설치 안 됨") }
        guard !disk.readFailed else { return String(localized: "읽을 수 없음 (파일을 열지 못함)") }
        guard let status = disk.status, status.isObject else { return String(localized: "읽을 수 없음 (JSON 객체가 아님)") }
        if status.isOutdated { return String(localized: "지금 설정과 다름 (‘설치…’로 갱신)") }
        return status.isInstalled ? String(localized: "설치됨 (\(GeminiHookInstaller.events.count)개 이벤트)") : String(localized: "설치 안 됨")
    }

    // MARK: 동작

    private func reload() {
        let fm = FileManager.default
        let url = GeminiApp.hooksURL
        var next = Disk()
        next.dbExists = fm.fileExists(atPath: GeminiApp.databaseURL.path)
        let attrs = try? fm.attributesOfItem(atPath: url.path)
        next.exists = attrs != nil
        next.isSymlink = attrs?[.type] as? FileAttributeType == .typeSymbolicLink
        let read = next.exists ? (try? Data(contentsOf: url)) : Data()
        next.readFailed = read == nil
        next.original = read ?? Data()
        if !next.readFailed {
            next.status = GeminiHookInstaller.analyze(next.original.isEmpty ? Data("{}\n".utf8) : next.original,
                                                      tools: store.settings.geminiApprovalTools)
        }
        disk = next
    }

    private func makePlan(_ action: Plan.Action) {
        message = nil
        guard !disk.readFailed else {
            plan = nil
            message = (String(localized: "hooks.json을 열지 못해 고치지 않습니다."), true)
            return
        }
        let result = action == .install
            ? GeminiHookInstaller.plannedInstall(disk.original, tools: store.settings.geminiApprovalTools)
            : GeminiHookInstaller.plannedUninstall(disk.original)
        switch result {
        case .success(let text):
            if action == .uninstall, disk.status?.isInstalled != true {
                plan = nil
                message = (String(localized: "뺄 노치 훅이 없습니다."), false)
                return
            }
            if action == .install, Data(text.utf8) == disk.original {
                plan = nil
                message = (String(localized: "노치 훅이 이미 최신 상태로 설치되어 있습니다."), false)
                return
            }
            plan = Plan(action: action, text: text, original: disk.original)
        case .failure:
            plan = nil
            message = (String(localized: "안전하게 고칠 수 없는 형식이라(JSON 객체가 아님) 고치지 않습니다."), true)
        }
    }

    private func write(_ plan: Plan) {
        do {
            try GeminiHookInstaller.write(plan.text, to: GeminiApp.hooksURL, expectedOriginal: plan.original)
            log("hooks", ["action": plan.action.rawValue, "result": "ok"])
            self.plan = nil
            reload()
            message = (String(localized: "저장했습니다. 새 Antigravity 세션부터 적용됩니다."), false)
        } catch GeminiHookInstallError.changedSinceRead {
            log("hooks", ["action": plan.action.rawValue, "result": "changedSinceRead"])
            reload()
            makePlan(plan.action)
            if self.plan != nil {
                message = (String(localized: "미리보기를 만든 뒤 파일이 바뀌어 저장하지 않았습니다. 다시 읽었으니 확인 후 다시 저장하세요."), true)
            }
        } catch GeminiHookInstallError.symlink {
            log("hooks", ["action": plan.action.rawValue, "result": "symlink"])
            reload()
            message = (String(localized: "hooks.json이 심링크라 저장하지 않았습니다."), true)
        } catch {
            log("hooks", ["action": plan.action.rawValue, "result": "error"])
            message = (String(localized: "저장하지 못했습니다: \(error.localizedDescription)"), true)
        }
    }
}
