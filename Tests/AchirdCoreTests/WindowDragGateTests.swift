import XCTest
@testable import AchirdCore

final class WindowDragGateTests: XCTestCase {
    /// 다른 앱 창 제목줄을 노치 밖에서 눌러 끌고 와 노치에 들어온다(드래그 대지 그대로).
    func testWindowDragFromOutsideDoesNotOpen() {
        var gate = WindowDragGate()
        gate.pressed(inPanel: false, dragCount: 5)
        XCTAssertFalse(gate.allowsHoverEntry(buttonDown: true, dragCount: 5))
    }

    /// 창을 놓은 뒤 노치 안에 그대로 있으면 진입 사건이 새로 생기지 않는다(컨트롤러는 안팎이 바뀔 때만 묻는다).
    /// 노치 밖으로 나갔다가 단추 없이 다시 들어오면 보통 hover 진입이다.
    func testExitAndReenterAfterReleaseOpens() {
        var gate = WindowDragGate()
        gate.pressed(inPanel: false, dragCount: 5)
        XCTAssertFalse(gate.allowsHoverEntry(buttonDown: true, dragCount: 5))
        XCTAssertTrue(gate.allowsHoverEntry(buttonDown: false, dragCount: 5))
    }

    /// 단추를 누른 채 나갔다가 다시 들어오면(창을 계속 끄는 중) 여전히 막는다.
    func testReenterWhileStillDraggingStaysClosed() {
        var gate = WindowDragGate()
        gate.pressed(inPanel: false, dragCount: 5)
        XCTAssertFalse(gate.allowsHoverEntry(buttonDown: true, dragCount: 5))
        XCTAssertFalse(gate.allowsHoverEntry(buttonDown: true, dragCount: 5))
    }

    /// 파일 끌기는 누른 뒤 드래그 대지가 바뀐다(드래그 세션). 막지 않는다(드롭 존 경로도 그대로).
    func testFileDragIsNotBlocked() {
        var gate = WindowDragGate()
        gate.pressed(inPanel: false, dragCount: 5)
        XCTAssertTrue(gate.allowsHoverEntry(buttonDown: true, dragCount: 6))
    }

    /// 노치 패널 안에서 누른 동작(페이지 끌기·선반 항목 끌어내기 뒤 되돌아옴)은 막지 않는다.
    func testPressInsidePanelIsNotBlocked() {
        var gate = WindowDragGate()
        gate.pressed(inPanel: true, dragCount: 5)
        XCTAssertTrue(gate.allowsHoverEntry(buttonDown: true, dragCount: 5))
    }

    /// 패널이 아직 통과 상태라 노치 위 왼쪽 누름이 다른 앱으로 갔다(커서 이동보다 누름이 먼저 처리됨).
    /// 노치 위에서 누른 것은 창 끌기가 아니므로, 단추를 누른 채 안으로 친 진입도 hover 진입이다.
    /// 막으면 단추를 떼도 안팎이 바뀌지 않아 다시 묻지 않으므로 hover 펼침이 사라진다(최종 검토 2 재검토 N1).
    func testPressOnNotchWhilePassingThroughIsNotWindowDrag() {
        var gate = WindowDragGate()
        var machine = NotchMachine(trigger: .hover)
        gate.pressed(inPanel: false, onNotch: true, dragCount: 5)
        XCTAssertTrue(gate.allowsHoverEntry(buttonDown: true, dragCount: 5))
        XCTAssertEqual(machine.handle(.pointerEntered), [.startHoverTimer])
        _ = machine.handle(.hoverDelayElapsed)
        XCTAssertEqual(machine.state, .expanded(page: 0))
    }

    /// 같은 통과 상태라도 노치 밖에서 누른 것(창 제목줄)은 그대로 창 끌기로 막는다.
    func testPressOffNotchWhilePassingThroughStillBlocks() {
        var gate = WindowDragGate()
        gate.pressed(inPanel: false, onNotch: false, dragCount: 5)
        XCTAssertFalse(gate.allowsHoverEntry(buttonDown: true, dragCount: 5))
        // 노치 위 누름 뒤 새 누름이 노치 밖이면 다시 막는다.
        gate.pressed(inPanel: false, onNotch: true, dragCount: 5)
        gate.pressed(inPanel: false, onNotch: false, dragCount: 5)
        XCTAssertFalse(gate.allowsHoverEntry(buttonDown: true, dragCount: 5))
    }

    /// 단추를 누르지 않은 보통 hover 는 언제나 지나간다.
    func testPlainHoverPasses() {
        var gate = WindowDragGate()
        XCTAssertTrue(gate.allowsHoverEntry(buttonDown: false, dragCount: 0))
        gate.pressed(inPanel: false, dragCount: 5)
        XCTAssertTrue(gate.allowsHoverEntry(buttonDown: false, dragCount: 9))
    }

    /// 새 누름이 앞선 누름 정보를 덮는다: 패널 안 클릭 뒤 바깥에서 창을 끌면 막는다.
    func testLatestPressWins() {
        var gate = WindowDragGate()
        gate.pressed(inPanel: true, dragCount: 5)
        gate.pressed(inPanel: false, dragCount: 7)
        XCTAssertFalse(gate.allowsHoverEntry(buttonDown: true, dragCount: 7))
    }

    /// 누름을 보지 못한 채(실행 직후) 단추가 눌려 있으면 창 끌기로 본다.
    func testUnseenPressCountsAsWindowDrag() {
        let gate = WindowDragGate()
        XCTAssertFalse(gate.allowsHoverEntry(buttonDown: true, dragCount: 3))
    }

    /// 컨트롤러 배선과 같은 순서로 상태 기계에 보낸다: 막힌 진입은 보내지 않고 이탈은 늘 보낸다.
    func testWithMachineHoverMode() {
        var gate = WindowDragGate()
        var machine = NotchMachine(trigger: .hover)
        func enter(buttonDown: Bool) -> [NotchEffect] {
            gate.allowsHoverEntry(buttonDown: buttonDown, dragCount: 5) ? machine.handle(.pointerEntered) : []
        }
        gate.pressed(inPanel: false, dragCount: 5)
        XCTAssertEqual(enter(buttonDown: true), [], "창 끌기 진입은 hover 타이머를 시작하지 않는다")
        XCTAssertEqual(machine.state, .idle)
        // 놓은 뒤 노치 안 클릭은 지금처럼 펼친다.
        _ = machine.handle(.clicked)
        XCTAssertEqual(machine.state, .expanded(page: 0))
        _ = machine.handle(.clickedOutside)
        XCTAssertEqual(machine.handle(.pointerExited), [.cancelTimers])
        XCTAssertEqual(enter(buttonDown: false), [.startHoverTimer], "나갔다 들어오면 hover")
    }

    /// 클릭 모드는 포인터 진입에 반응하지 않으므로 거르든 말든 같고, 클릭은 그대로 펼친다.
    func testClickModeUnaffected() {
        var gate = WindowDragGate()
        var machine = NotchMachine(trigger: .click)
        gate.pressed(inPanel: false, dragCount: 5)
        XCTAssertFalse(gate.allowsHoverEntry(buttonDown: true, dragCount: 5))
        XCTAssertEqual(machine.handle(.pointerEntered), [])
        _ = machine.handle(.clicked)
        XCTAssertEqual(machine.state, .expanded(page: 0))
    }
}
