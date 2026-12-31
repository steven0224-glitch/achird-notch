import Foundation

extension Hotkey {
    /// Carbon 수정자 마스크(`Hotkey.modifiers`) 만들기. 마스크 값은 Carbon 의 cmdKey 0x100, shiftKey 0x200, optionKey 0x800, controlKey 0x1000.
    public static func modifierMask(command: Bool, shift: Bool, option: Bool, control: Bool) -> UInt32 {
        (command ? 0x100 : 0) | (shift ? 0x200 : 0) | (option ? 0x800 : 0) | (control ? 0x1000 : 0)
    }

    /// 전역 단축키로 써도 되는가: ⌃ ⌥ ⌘ 중 하나는 있어야 한다(없거나 ⇧ 뿐이면 글자 입력을 가로챈다).
    public var isAcceptableGlobal: Bool { modifiers & (0x100 | 0x800 | 0x1000) != 0 }

    /// "⌃⌥V" 형태. 수정자는 애플 표기 순서(⌃ ⌥ ⇧ ⌘).
    public var displayString: String {
        var s = ""
        if modifiers & 0x1000 != 0 { s += "⌃" }
        if modifiers & 0x800 != 0 { s += "⌥" }
        if modifiers & 0x200 != 0 { s += "⇧" }
        if modifiers & 0x100 != 0 { s += "⌘" }
        return s + (Self.keyNames[keyCode] ?? String(localized: "키 \(String(keyCode))"))
    }

    /// 가상 키 코드(kVK_*, 자판 배열과 무관한 물리 키) → 표시 이름. ANSI 자판 기준.
    private static let keyNames: [UInt32: String] = [
        0: "A", 1: "S", 2: "D", 3: "F", 4: "H", 5: "G", 6: "Z", 7: "X", 8: "C", 9: "V", 11: "B", 12: "Q", 13: "W",
        14: "E", 15: "R", 16: "Y", 17: "T", 18: "1", 19: "2", 20: "3", 21: "4", 22: "6", 23: "5", 24: "=", 25: "9",
        26: "7", 27: "-", 28: "8", 29: "0", 30: "]", 31: "O", 32: "U", 33: "[", 34: "I", 35: "P", 37: "L", 38: "J",
        39: "'", 40: "K", 41: ";", 42: "\\", 43: ",", 44: "/", 45: "N", 46: "M", 47: ".", 50: "`",
        36: "Return", 48: "Tab", 49: "Space", 51: "Delete", 53: "Esc", 76: "Enter",
        96: "F5", 97: "F6", 98: "F7", 99: "F3", 100: "F8", 101: "F9", 103: "F11", 109: "F10", 111: "F12",
        118: "F4", 120: "F2", 122: "F1", 123: "←", 124: "→", 125: "↓", 126: "↑",
    ]
}
