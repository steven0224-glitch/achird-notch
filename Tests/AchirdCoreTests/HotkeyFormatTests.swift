import XCTest
@testable import AchirdCore

final class HotkeyFormatTests: XCTestCase {
    func testOnlyEscWithoutShortcutModifiersCancelsRecording() {
        XCTAssertTrue(Hotkey(keyCode: 53, modifiers: 0).cancelsRecording)
        XCTAssertFalse(Hotkey(keyCode: 53, modifiers: 0x100).cancelsRecording)
        XCTAssertFalse(Hotkey(keyCode: 9, modifiers: 0).cancelsRecording)
    }

    func testDefaultsDisplayWithAppleModifierOrder() {
        XCTAssertEqual(Hotkey.pickerDefault.displayString, "⌃⌥V")
        XCTAssertEqual(Hotkey.ocrDefault.displayString, "⌃⌥O")
        XCTAssertEqual(Hotkey.notchDefault.displayString, "⌃⌥N")
    }

    func testModifierMaskMatchesCarbonValues() {
        XCTAssertEqual(Hotkey.modifierMask(command: false, shift: false, option: true, control: true), 0x1800)
        XCTAssertEqual(Hotkey.modifierMask(command: true, shift: true, option: false, control: false), 0x300)
        XCTAssertEqual(Hotkey.modifierMask(command: false, shift: false, option: false, control: false), 0)
    }

    func testAllModifiersAndSpecialKeys() {
        let all = Hotkey.modifierMask(command: true, shift: true, option: true, control: true)
        XCTAssertEqual(Hotkey(keyCode: 49, modifiers: all).displayString, "⌃⌥⇧⌘Space")
        XCTAssertEqual(Hotkey(keyCode: 122, modifiers: 0x100).displayString, "⌘F1")
        XCTAssertEqual(Hotkey(keyCode: 126, modifiers: 0x100).displayString, "⌘↑")
        XCTAssertEqual(Hotkey(keyCode: 18, modifiers: 0x800).displayString, "⌥1")
    }

    func testUnknownKeyCodeStillShowsSomething() {
        XCTAssertEqual(Hotkey(keyCode: 200, modifiers: 0x100).displayString, "⌘키 200")
    }

    func testGlobalHotkeyNeedsControlOptionOrCommand() {
        XCTAssertTrue(Hotkey.pickerDefault.isAcceptableGlobal)
        XCTAssertTrue(Hotkey(keyCode: 9, modifiers: 0x100).isAcceptableGlobal)
        XCTAssertFalse(Hotkey(keyCode: 9, modifiers: 0).isAcceptableGlobal, "수정 키 없는 글자 키는 타이핑을 가로챈다")
        XCTAssertFalse(Hotkey(keyCode: 9, modifiers: 0x200).isAcceptableGlobal, "⇧ 만으로도 타이핑을 가로챈다")
    }
}
