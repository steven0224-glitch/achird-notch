import SwiftUI

@main
struct AchirdNotchApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        // 설정 창은 AppDelegate 의 SettingsWindowController 가 직접 만든다(보조 앱에서는 SwiftUI 설정 씬을 여는 동작이 불안정하다).
        // 이 씬은 App 이 요구하는 빈 자리이고, 앱 메뉴의 "설정…"(⌘,)이 빈 창을 열지 않고 진짜 설정 창을 열도록 바꿔 둔다.
        Settings { EmptyView() }
            .commands {
                CommandGroup(replacing: .appSettings) {
                    Button("설정…") { appDelegate.showSettings() }.keyboardShortcut(",")
                }
            }
    }
}
