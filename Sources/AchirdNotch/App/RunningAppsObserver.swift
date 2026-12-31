import AppKit

/// 앱이 켜지고 꺼지는 것을 알린다. 도우미 프로세스까지 한꺼번에 몰려오므로 0.5초 동안의 변화를 한 번으로 모은다.
///
/// didLaunch/didTerminateApplicationNotification 은 Dock 에 없는 앱(Sapphire·boringNotch 같은 메뉴바 앱)에는 오지 않는다.
/// runningApplications KVO 는 실행·종료를 모두 알린다.
@MainActor
final class RunningAppsObserver {
    private var observation: NSKeyValueObservation?
    private var pending: Task<Void, Never>?
    private let onChange: @MainActor () -> Void

    init(onChange: @escaping @MainActor () -> Void) {
        self.onChange = onChange
        observation = NSWorkspace.shared.observe(\.runningApplications) { [weak self] _, _ in
            Task { @MainActor in self?.changed() }
        }
    }

    private func changed() {
        guard pending == nil else { return }
        pending = Task { [weak self] in
            try? await Task.sleep(for: .seconds(0.5))
            self?.pending = nil
            self?.onChange()
        }
    }
}
