import AppKit

extension NSAlert {
    /// 보조(LSUIElement) 앱의 `NSApp.activate()` 는 바로 끝나지 않는다. 활성화 전에 `runModal` 을 시작하면 창이 키 창이 아니어서
    /// 첫 클릭이 활성화에 쓰이고 단추가 눌리지 않았다. 앱이 활성화될 때까지(최대 0.5초) 기다린 뒤 띄운다.
    /// `activate(ignoringOtherApps:)` 는 macOS 14 부터 deprecated 라 쓰지 않는다.
    @MainActor
    func runModalAfterActivating() async -> NSApplication.ModalResponse {
        NSApp.activate()
        for _ in 0..<20 where !NSApp.isActive { try? await Task.sleep(for: .milliseconds(25)) }
        // 메인 액터 작업 안에서 바로 띄우면 답할 때까지 다른 메인 액터 작업(Claude 승인 요청 등)이 멈춘다.
        return await withCheckedContinuation { continuation in
            RunLoop.main.perform(inModes: [.common]) {
                continuation.resume(returning: MainActor.assumeIsolated { self.runModal() })
            }
        }
    }
}
