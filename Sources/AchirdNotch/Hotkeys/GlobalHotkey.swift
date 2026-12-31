import AchirdCore
import Carbon.HIToolbox
import Observation

// Adapted from cshariq/Sapphire @45341a6 Sapphire/Services/Focus/FocusSessionShortcutMonitor.swift (AGPL-3.0):
//   `RegisterEventHotKey` + `InstallEventHandler(kEventHotKeyPressed)` 로 권한 없이 전역 단축키를 받는 구조.
//   Sapphire 는 단축키마다 핸들러를 하나씩 만들지만, 여기서는 핸들러를 한 번만 설치하고 `EventHotKeyID` 로 갈라 부른다.
// 이벤트 처리 순서는 Sapphire 의 FocusSessionShortcutMonitor 를 따랐다. 단축키 값은 Carbon 수정자 마스크(`Hotkey`)를 그대로 쓴다.

/// Carbon 전역 단축키 하나. 접근성·입력 모니터링 권한이 필요 없다. 등록에 실패하면(`isRegistered == false`) 눌러도 아무 일도 없다.
@MainActor
final class GlobalHotkey {
    private struct WeakBox {
        weak var value: GlobalHotkey?
    }

    private static let signature: OSType = 0x41434844 // 'ACHD'
    private static var nextID: UInt32 = 1
    private static var live: [UInt32: WeakBox] = [:]
    private static var handlerInstalled = false

    private let id: UInt32
    private var ref: EventHotKeyRef?
    private let handler: @MainActor () -> Void

    var isRegistered: Bool { ref != nil }

    init(_ hotkey: Hotkey, handler: @escaping @MainActor () -> Void) {
        id = Self.nextID
        Self.nextID += 1
        self.handler = handler
        Self.installHandlerOnce()
        let hotKeyID = EventHotKeyID(signature: Self.signature, id: id)
        var newRef: EventHotKeyRef?
        let status = RegisterEventHotKey(hotkey.keyCode, hotkey.modifiers, hotKeyID, GetEventDispatcherTarget(), 0, &newRef)
        guard status == noErr, let newRef else { return }
        ref = newRef
        Self.live[id] = WeakBox(value: self)
    }

    isolated deinit {
        unregister()
    }

    func unregister() {
        if let ref { UnregisterEventHotKey(ref) }
        ref = nil
        Self.live[id] = nil
    }

    private static func installHandlerOnce() {
        guard !handlerInstalled else { return }
        handlerInstalled = true
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetEventDispatcherTarget(), { _, event, _ -> OSStatus in
            var hotKeyID = EventHotKeyID()
            let status = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                           nil, MemoryLayout<EventHotKeyID>.size, nil, &hotKeyID)
            guard status == noErr, hotKeyID.signature == GlobalHotkey.signature else { return OSStatus(eventNotHandledErr) }
            // 이벤트 디스패처 타깃의 핸들러는 메인 스레드에서 불린다.
            MainActor.assumeIsolated {
                guard let box = GlobalHotkey.live[hotKeyID.id] else { return }
                guard let hotkey = box.value else { GlobalHotkey.live[hotKeyID.id] = nil; return }
                hotkey.handler()
            }
            return noErr
        }, 1, &spec, nil, nil)
    }
}

/// 등록하지 못한 단축키. 설정의 기록 칸이 보인다.
@MainActor @Observable
final class HotkeyFailures {
    static let shared = HotkeyFailures()
    fileprivate(set) var failed: Set<Hotkey> = []
}

/// 설정의 단축키 하나를 등록해 둔다. 값이 바뀌면 다시 등록하고, 실패했던 것은 `retryFailed` 때 한 번 더 해 본다.
@MainActor
final class HotkeySlot {
    private var hotkey: GlobalHotkey?
    private var registered: Hotkey?

    /// 등록을 시도해 결과가 새로우면(값이 바뀜·재시도 성공) `report` 로 알린다. 재시도가 계속 실패하는 것은 알리지 않는다.
    func apply(_ new: Hotkey, retryFailed: Bool, report: (_ ok: Bool) -> Void, handler: @escaping @MainActor () -> Void) {
        let changed = registered != new
        guard changed || (retryFailed && hotkey?.isRegistered != true) else { return }
        unregister()
        if let registered { HotkeyFailures.shared.failed.remove(registered) }
        hotkey = GlobalHotkey(new, handler: handler)
        registered = new
        let ok = hotkey?.isRegistered == true
        if ok { HotkeyFailures.shared.failed.remove(new) } else { HotkeyFailures.shared.failed.insert(new) }
        if changed || ok { report(ok) }
    }

    func unregister() { hotkey?.unregister() }
}
