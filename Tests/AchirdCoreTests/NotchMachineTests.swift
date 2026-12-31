import XCTest
@testable import AchirdCore

final class NotchMachineTests: XCTestCase {
    func testAnsweringNotchReturnsAfterFileDragPasses() {
        for hold: NotchHold in [.claudeReply, .claudeApproval, .geminiApproval, .gptApproval] {
            var m = machine(.expanded(page: 1), activity: .music)
            _ = m.handle(.holdBegan(hold))
            _ = m.handle(.fileDragEntered)
            _ = m.handle(.holdEnded(hold)) // 드롭 존이 카드를 가려 컨트롤러가 붙잡기를 놓는다.
            XCTAssertEqual(m.handle(.fileDragExited), [.startCollapseTimer], "포인터가 밖이면 보통처럼 접힌다")
            XCTAssertEqual(m.state, .expanded(page: 1))
            _ = m.handle(.holdBegan(hold))
            XCTAssertEqual(m.handle(.collapseDelayElapsed), [])
            XCTAssertEqual(m.state, .expanded(page: 1), "카드가 다시 보여 붙잡으면 접히지 않는다")
        }
        // 붙잡기 없던 드롭 존이 앞서 기억한 페이지로 돌아가지 않는다.
        var m = machine(.expanded(page: 1), activity: .music)
        _ = m.handle(.holdBegan(.menu))
        _ = m.handle(.fileDragEntered)
        _ = m.handle(.fileDropped)
        XCTAssertEqual(m.state, .collapsed(.music))
    }

    /// 곡 변경 띠만 hover 를 띠 없는 음악 날개 모양으로 잰다. 나머지 상태는 그대로.
    func testHoverShapeStateIgnoresPeekStrip() {
        XCTAssertEqual(NotchState.collapsed(.musicPeek).hoverShapeState, .collapsed(.music))
        for s: NotchState in [.idle, .collapsed(.music), .collapsed(.power), .expanded(page: 1), .dropZone] {
            XCTAssertEqual(s.hoverShapeState, s)
        }
    }

    private func machine(_ state: NotchState = .idle, trigger: ExpandTrigger = .hover,
                         activity: ActivityKind? = nil) -> NotchMachine {
        NotchMachine(state: state, trigger: trigger, currentActivity: activity,
                     initialPageProvider: { $0 == .music ? 2 : $0 == .claude ? 3 : 0 })
    }

    func testHoverExpandsAfterDelay() {
        var m = machine()
        XCTAssertEqual(m.handle(.pointerEntered), [.startHoverTimer])
        XCTAssertEqual(m.state, .idle)
        XCTAssertEqual(m.handle(.hoverDelayElapsed), [])
        XCTAssertEqual(m.state, .expanded(page: 0))
        var c = machine(.collapsed(.music), activity: .music)
        _ = c.handle(.hoverDelayElapsed)
        XCTAssertEqual(c.state, .expanded(page: 2))
        var k = machine(.idle, trigger: .click)
        XCTAssertEqual(k.handle(.clicked), [])
        XCTAssertEqual(k.state, .expanded(page: 0))
        var h = machine(.idle)
        _ = h.handle(.clicked)
        XCTAssertEqual(h.state, .expanded(page: 0))
    }

    /// 올림·클릭은 마지막 탭으로, 거품·승인 카드는 그 종류의 탭으로 펼친다.
    func testReopeningPageWinsExceptForRequestedPages() {
        var m = machine(.collapsed(.music), activity: .music)
        m.reopeningPageProvider = { _ in 5 }
        XCTAssertEqual(m.openingPage, 5)
        var hover = m, click = m, bubble = m
        _ = hover.handle(.hoverDelayElapsed)
        _ = click.handle(.clicked)
        _ = bubble.handle(.expandRequested(.claude))
        XCTAssertEqual(hover.state, .expanded(page: 5))
        XCTAssertEqual(click.state, .expanded(page: 5))
        XCTAssertEqual(bubble.state, .expanded(page: 3))
        m.reopeningPageProvider = { _ in nil }
        XCTAssertEqual(m.openingPage, 2)
    }

    func testClickModeIgnoresHoverDelay() {
        var m = machine(.idle, trigger: .click)
        XCTAssertEqual(m.handle(.pointerEntered), [])
        XCTAssertEqual(m.handle(.hoverDelayElapsed), [])
        XCTAssertEqual(m.state, .idle)
    }

    func testExitStartsCollapseTimer() {
        var m = machine(.expanded(page: 1))
        XCTAssertEqual(m.handle(.pointerExited), [.startCollapseTimer])
        XCTAssertEqual(m.state, .expanded(page: 1))
        var k = machine(.expanded(page: 1), trigger: .click)
        XCTAssertEqual(k.handle(.pointerExited), [])
        XCTAssertEqual(k.handle(.collapseDelayElapsed), [])
        XCTAssertEqual(k.state, .expanded(page: 1))
    }

    /// 포인터가 hover 영역 밖일 때 눌러 펼친 경우(위성 거품): 진입 없이 펼쳤으므로 컨트롤러가 펼친 직후 이탈을 알린다.
    /// hover 모드면 그 이탈이 접기 타이머를 걸어 보통처럼 접히고, 클릭 모드·핀·붙잡기는 이탈을 무시한다.
    func testClickedFromOutsideThenExitCollapsesOnlyInHoverMode() {
        var m = machine(.collapsed(.music), activity: .music)
        XCTAssertEqual(m.handle(.clicked), [])
        XCTAssertEqual(m.state, .expanded(page: 2))
        XCTAssertFalse(m.pointerInside)
        XCTAssertEqual(m.handle(.pointerExited), [.startCollapseTimer])
        XCTAssertEqual(m.handle(.collapseDelayElapsed), [])
        XCTAssertEqual(m.state, .collapsed(.music))

        var k = machine(.collapsed(.music), trigger: .click, activity: .music)
        _ = k.handle(.clicked)
        XCTAssertEqual(k.handle(.pointerExited), [])
        XCTAssertEqual(k.state, .expanded(page: 2))

        var pinned = machine(.idle)
        _ = pinned.handle(.clicked)
        _ = pinned.handle(.pinToggled)
        XCTAssertEqual(pinned.handle(.pointerExited), [])
        XCTAssertEqual(pinned.handle(.collapseDelayElapsed), [])
        XCTAssertEqual(pinned.state, .expanded(page: 0))

        var held = machine(.idle)
        _ = held.handle(.clicked)
        _ = held.handle(.holdBegan(.menu))
        XCTAssertEqual(held.handle(.pointerExited), [])
        XCTAssertEqual(held.state, .expanded(page: 0))
    }

    func testExitWhileIdleOrCollapsedCancelsHoverTimer() {
        for s: NotchState in [.idle, .collapsed(.music)] {
            var m = machine(s, activity: .music)
            XCTAssertEqual(m.handle(.pointerExited), [.cancelTimers])
            XCTAssertEqual(m.state, s)
            var k = machine(s, trigger: .click, activity: .music)
            XCTAssertEqual(k.handle(.pointerExited), [])
            XCTAssertEqual(k.state, s)
        }
    }

    func testReenterCancelsCollapse() {
        var m = machine(.expanded(page: 1))
        XCTAssertEqual(m.handle(.pointerEntered), [.cancelTimers])
        XCTAssertEqual(m.state, .expanded(page: 1))
        var k = machine(.expanded(page: 1), trigger: .click)
        XCTAssertEqual(k.handle(.pointerEntered), [])
    }

    func testCollapseReturnsToActivity() {
        var m = machine(.expanded(page: 0), activity: .power)
        _ = m.handle(.collapseDelayElapsed)
        XCTAssertEqual(m.state, .collapsed(.power))
        var n = machine(.expanded(page: 0))
        _ = n.handle(.collapseDelayElapsed)
        XCTAssertEqual(n.state, .idle)
        var c = machine(.expanded(page: 0), trigger: .click)
        _ = c.handle(.clickedOutside)
        XCTAssertEqual(c.state, .idle)
    }

    func testDragEnterFromAnyStateGoesDropZone() {
        for s: NotchState in [.idle, .collapsed(.music), .expanded(page: 1), .dropZone] {
            var m = machine(s)
            XCTAssertEqual(m.handle(.fileDragEntered), [.cancelTimers])
            XCTAssertEqual(m.state, .dropZone)
        }
    }

    func testDropReturnsToCollapsedOrIdle() {
        var m = machine(.dropZone, activity: .music)
        _ = m.handle(.fileDragExited)
        XCTAssertEqual(m.state, .collapsed(.music))
        var n = machine(.dropZone)
        _ = n.handle(.fileDropped)
        XCTAssertEqual(n.state, .idle)
    }

    func testActivityChangeWhileExpandedKeepsState() {
        var m = machine(.expanded(page: 1))
        _ = m.handle(.activityChanged(.power))
        XCTAssertEqual(m.state, .expanded(page: 1))
        XCTAssertEqual(m.currentActivity, .power)
        var d = machine(.dropZone)
        _ = d.handle(.activityChanged(.music))
        XCTAssertEqual(d.state, .dropZone)
        XCTAssertEqual(d.currentActivity, .music)
        var i = machine(.idle)
        _ = i.handle(.activityChanged(.music))
        XCTAssertEqual(i.state, .collapsed(.music))
        _ = i.handle(.activityChanged(nil))
        XCTAssertEqual(i.state, .idle)
    }

    func testEscapeCollapses() {
        var m = machine(.expanded(page: 0), activity: .music)
        _ = m.handle(.escapePressed)
        XCTAssertEqual(m.state, .collapsed(.music))
    }

    // MARK: - 핀·붙잡기 (Task 25)

    func testPinKeepsExpandedOpenUntilPinButton() {
        var m = machine(.expanded(page: 1), activity: .music)
        _ = m.handle(.pointerEntered)
        XCTAssertEqual(m.handle(.pinToggled), [.cancelTimers])
        XCTAssertTrue(m.pinned)
        XCTAssertEqual(m.handle(.pointerExited), [])
        XCTAssertEqual(m.handle(.collapseDelayElapsed), [])
        XCTAssertEqual(m.handle(.clickedOutside), [])
        XCTAssertEqual(m.state, .expanded(page: 1))
        // 핀 단추로 풀 때 포인터가 이미 밖이면 보통처럼 접기 타이머.
        XCTAssertEqual(m.handle(.pinToggled), [.startCollapseTimer])
        XCTAssertFalse(m.pinned)
        _ = m.handle(.collapseDelayElapsed)
        XCTAssertEqual(m.state, .collapsed(.music))
        // 포인터가 안에서 풀면 타이머 없음.
        var n = machine(.expanded(page: 0))
        _ = n.handle(.pointerEntered)
        _ = n.handle(.pinToggled)
        XCTAssertEqual(n.handle(.pinToggled), [])
        XCTAssertEqual(n.handle(.pointerExited), [.startCollapseTimer])
    }

    func testEscapeCollapsesPinnedAndUnpins() {
        var m = machine(.expanded(page: 0), activity: .music)
        _ = m.handle(.pinToggled)
        _ = m.handle(.escapePressed)
        XCTAssertEqual(m.state, .collapsed(.music))
        XCTAssertFalse(m.pinned)
        // 다음 펼침은 핀 없이 시작한다.
        _ = m.handle(.clicked)
        XCTAssertFalse(m.pinned)
        XCTAssertEqual(m.handle(.pointerExited), [.startCollapseTimer])
    }

    func testPinOnlyWhileExpanded() {
        for s: NotchState in [.idle, .collapsed(.music), .dropZone] {
            var m = machine(s, activity: .music)
            XCTAssertEqual(m.handle(.pinToggled), [])
            XCTAssertFalse(m.pinned)
            XCTAssertEqual(m.state, s)
        }
    }

    func testPinnedNotchStillTakesFileDrags() {
        // 고정한 노치에도 드롭 존은 열린다. 끌기가 지나가거나 파일을 놓으면 보던 페이지로 펼친 채 핀이 남는다.
        for end: NotchEvent in [.fileDragExited, .fileDropped] {
            var m = machine(.expanded(page: 0), activity: .music)
            _ = m.handle(.pinToggled)
            m.pageShown(1) // 펼친 뒤 컨트롤러가 1쪽으로 넘겼다(음악의 첫 페이지는 2).
            XCTAssertEqual(m.handle(.fileDragEntered), [.cancelTimers])
            XCTAssertEqual(m.state, .dropZone)
            XCTAssertTrue(m.pinned)
            _ = m.handle(.fileDragEntered) // 드롭 존 안에서 다시 들어와도 기억한 페이지 그대로.
            _ = m.handle(end)
            XCTAssertEqual(m.state, .expanded(page: 1))
            XCTAssertTrue(m.pinned)
            XCTAssertEqual(m.handle(.pointerExited), [])
            XCTAssertEqual(m.handle(.clickedOutside), [])
            XCTAssertEqual(m.state, .expanded(page: 1))
        }
        // 핀 없이 들어온 드롭 존은 예전처럼 쉬는 상태로 돌아간다.
        var n = machine(.expanded(page: 0), activity: .music)
        n.pageShown(1)
        _ = n.handle(.fileDragEntered)
        _ = n.handle(.fileDropped)
        XCTAssertEqual(n.state, .collapsed(.music))
        XCTAssertFalse(n.pinned)
    }

    func testPageShownOnlyMovesExpandedPage() {
        var m = machine(.expanded(page: 0))
        XCTAssertEqual(m.handle(.pointerEntered), [.cancelTimers])
        m.pageShown(2)
        XCTAssertEqual(m.state, .expanded(page: 2))
        for s: NotchState in [.idle, .collapsed(.music), .dropZone] {
            var k = machine(s, activity: .music)
            k.pageShown(3)
            XCTAssertEqual(k.state, s)
        }
    }

    func testPinInClickModeIgnoresOutsideClick() {
        var k = machine(.expanded(page: 0), trigger: .click)
        XCTAssertEqual(k.handle(.pinToggled), [.cancelTimers])
        XCTAssertEqual(k.handle(.clickedOutside), [])
        XCTAssertEqual(k.state, .expanded(page: 0))
        XCTAssertEqual(k.handle(.pinToggled), []) // 클릭 모드는 접기 타이머가 없다.
        _ = k.handle(.clickedOutside)
        XCTAssertEqual(k.state, .idle)
    }

    func testHoldKeepsOpenAndReleaseCollapsesIfPointerLeft() {
        var m = machine(.expanded(page: 0))
        _ = m.handle(.pointerEntered)
        XCTAssertEqual(m.handle(.holdBegan(.menu)), [.cancelTimers])
        XCTAssertTrue(m.keepsOpen)
        XCTAssertEqual(m.handle(.pointerExited), [])
        XCTAssertEqual(m.handle(.collapseDelayElapsed), [])
        XCTAssertEqual(m.handle(.clickedOutside), [])
        XCTAssertEqual(m.state, .expanded(page: 0))
        XCTAssertEqual(m.handle(.holdEnded(.menu)), [.startCollapseTimer])
        XCTAssertFalse(m.keepsOpen)
        XCTAssertEqual(m.handle(.holdEnded(.menu)), []) // 두 번 끝내도 한 번.
        // 포인터가 안이면 끝나도 그대로.
        var n = machine(.expanded(page: 0))
        _ = n.handle(.pointerEntered)
        _ = n.handle(.holdBegan(.menu))
        XCTAssertEqual(n.handle(.holdEnded(.menu)), [])
        // 핀이 남아 있으면 붙잡기가 끝나도 접지 않는다.
        var p = machine(.expanded(page: 0))
        _ = p.handle(.pinToggled)
        _ = p.handle(.holdBegan(.menu))
        _ = p.handle(.pointerExited)
        XCTAssertEqual(p.handle(.holdEnded(.menu)), [])
        XCTAssertTrue(p.pinned)
        // Esc 는 붙잡는 중에도 접는다.
        var e = machine(.expanded(page: 0))
        _ = e.handle(.holdBegan(.menu))
        _ = e.handle(.escapePressed)
        XCTAssertEqual(e.state, .idle)
    }

    /// Quick Look·공유 창도 메뉴처럼 붙잡고, 이유마다 따로 풀린다(모두 풀려야 접기 타이머).
    func testQuickLookAndShareHoldsAreIndependent() {
        var m = machine(.expanded(page: 0))
        _ = m.handle(.pointerEntered)
        XCTAssertEqual(m.handle(.holdBegan(.menu)), [.cancelTimers])
        XCTAssertEqual(m.handle(.holdBegan(.quickLook)), [.cancelTimers]) // 메뉴의 "미리보기" 를 눌렀다.
        _ = m.handle(.pointerExited)
        XCTAssertEqual(m.handle(.holdEnded(.menu)), [], "Quick Look 이 남아 있다")
        XCTAssertEqual(m.handle(.collapseDelayElapsed), [])
        XCTAssertEqual(m.handle(.clickedOutside), [])
        XCTAssertEqual(m.state, .expanded(page: 0))
        XCTAssertEqual(m.handle(.holdBegan(.share)), [.cancelTimers])
        XCTAssertEqual(m.handle(.holdEnded(.quickLook)), [])
        XCTAssertEqual(m.handle(.holdEnded(.share)), [.startCollapseTimer])
        _ = m.handle(.collapseDelayElapsed)
        XCTAssertEqual(m.state, .idle)
    }

    /// 끝 알림을 놓쳐도 컨트롤러가 이 시간 뒤 스스로 푼다. 공유 창(AirDrop)은 짧게, 미리보기는 길게.
    func testHoldSafetyLimits() {
        XCTAssertEqual(NotchHold.share.safetyLimit, 120)
        XCTAssertEqual(NotchHold.quickLook.safetyLimit, 1800)
        XCTAssertEqual(NotchHold.menu.safetyLimit, 1800)
    }

    /// 앱이 펼침을 요청하면(Claude 승인 카드·거품 클릭) 펼침 방식과 상관없이 그 종류의 페이지로 펼친다. 펼친 채면 페이지만 옮긴다.
    func testExpandRequestedOpensClaudePageInHoverMode() {
        for s: NotchState in [.idle, .collapsed(.music), .expanded(page: 0)] {
            var m = machine(s, activity: .music)
            XCTAssertEqual(m.handle(.expandRequested(.claude)), [.cancelTimers], "\(s)")
            XCTAssertEqual(m.state, .expanded(page: 3), "\(s)")
        }
        var k = machine(.idle, trigger: .click)
        XCTAssertEqual(k.handle(.expandRequested(.claude)), [.cancelTimers])
        XCTAssertEqual(k.state, .expanded(page: 3))
        var n = machine(.collapsed(.music), activity: .music)
        _ = n.handle(.expandRequested(nil))
        XCTAssertEqual(n.state, .expanded(page: 0))
        // 접힐 때는 보통처럼 날개 활동으로 돌아간다.
        _ = n.handle(.escapePressed)
        XCTAssertEqual(n.state, .collapsed(.music))
    }

    /// R15: 붙잡기 없는 펼침 요청 뒤 포인터가 밖이면(컨트롤러가 이탈을 알린다) hover 모드는 보통처럼 접기 타이머를 건다.
    /// 승인 카드처럼 붙잡기가 있으면 걸지 않고, 클릭 모드도 걸지 않는다.
    func testExpandRequestedWithPointerOutsideArmsCollapseTimer() {
        for s: NotchState in [.idle, .expanded(page: 0)] {
            var m = machine(s, activity: .music)
            _ = m.handle(.expandRequested(.claude))
            XCTAssertEqual(m.handle(.pointerExited), [.startCollapseTimer], "\(s)")
            _ = m.handle(.collapseDelayElapsed)
            XCTAssertEqual(m.state, .collapsed(.music), "\(s)")
        }
        var held = machine(.idle)
        _ = held.handle(.holdBegan(.claudeApproval))
        _ = held.handle(.expandRequested(.claude))
        XCTAssertEqual(held.handle(.pointerExited), [])
        var click = machine(.idle, trigger: .click)
        _ = click.handle(.expandRequested(.claude))
        XCTAssertEqual(click.handle(.pointerExited), [])
    }

    /// 드롭 존 동안의 펼침 요청은 버린다(컨트롤러가 끌기가 끝난 뒤 다시 보낸다).
    func testExpandRequestedIgnoredInDropZone() {
        var m = machine(.dropZone, activity: .music)
        XCTAssertEqual(m.handle(.expandRequested(.claude)), [])
        XCTAssertEqual(m.state, .dropZone)
    }

    /// Claude 승인 카드는 포인터 이탈·접기 타이머·바깥 클릭에도 열린 채 남는다. 안전 한도 뒤에는 접히고 요청은 남는다.
    func testClaudeApprovalHoldKeepsOpenAndSafetyLimit340() {
        XCTAssertEqual(NotchHold.claudeApproval.safetyLimit, 340)
        var m = machine(.idle)
        _ = m.handle(.expandRequested(.claude))
        XCTAssertEqual(m.handle(.holdBegan(.claudeApproval)), [.cancelTimers])
        XCTAssertTrue(m.keepsOpen)
        XCTAssertEqual(m.handle(.pointerExited), [])
        XCTAssertEqual(m.handle(.collapseDelayElapsed), [])
        XCTAssertEqual(m.handle(.clickedOutside), [])
        XCTAssertEqual(m.state, .expanded(page: 3))
        XCTAssertEqual(m.handle(.holdEnded(.claudeApproval)), [.startCollapseTimer])
        _ = m.handle(.collapseDelayElapsed)
        XCTAssertEqual(m.state, .idle)
    }

    func testAnsweredNoticeHoldsUntilDeadlineThenClosesEvenUnderPointer() {
        for trigger: ExpandTrigger in [.hover, .click] {
            var m = machine(.expanded(page: 3), trigger: trigger, activity: .music)
            _ = m.handle(.pointerEntered)
            XCTAssertEqual(m.handle(.holdBegan(.claudeAnswered)), [.cancelTimers])
            _ = m.handle(.pointerExited)
            _ = m.handle(.collapseDelayElapsed)
            XCTAssertEqual(m.state, .expanded(page: 3))
            _ = m.handle(.pointerEntered)
            _ = m.handle(.holdEnded(.claudeAnswered))
            _ = m.handle(.collapseRequested)
            XCTAssertEqual(m.state, .collapsed(.music))
            XCTAssertTrue(m.pointerInside)
            _ = m.handle(.collapseDelayElapsed)
            XCTAssertEqual(m.state, .collapsed(.music))
        }
    }

    func testPinAndInteractionHoldsSurviveAnswerCompletion() {
        var pinned = machine(.expanded(page: 3))
        _ = pinned.handle(.holdBegan(.claudeAnswered))
        _ = pinned.handle(.pinToggled)
        _ = pinned.handle(.holdEnded(.claudeAnswered))
        _ = pinned.handle(.collapseRequested)
        XCTAssertTrue(pinned.pinned)
        XCTAssertEqual(pinned.state, .expanded(page: 3))

        for hold: NotchHold in [.menu, .quickLook, .share, .claudeReply, .claudeApproval] {
            var held = machine(.expanded(page: 3))
            _ = held.handle(.holdBegan(.claudeAnswered))
            _ = held.handle(.holdBegan(hold))
            _ = held.handle(.holdEnded(.claudeAnswered))
            _ = held.handle(.collapseRequested)
            XCTAssertEqual(held.holds, [hold])
            XCTAssertEqual(held.state, .expanded(page: 3))
        }
    }

    /// Claude 승인과 메뉴는 따로 붙잡고 따로 풀린다(둘 다 풀려야 접기 타이머).
    func testHoldsIndependent() {
        var m = machine(.expanded(page: 3))
        _ = m.handle(.holdBegan(.claudeApproval))
        _ = m.handle(.holdBegan(.menu))
        _ = m.handle(.pointerExited)
        XCTAssertEqual(m.handle(.holdEnded(.claudeApproval)), [], "메뉴가 남아 있다")
        XCTAssertEqual(m.handle(.clickedOutside), [])
        XCTAssertEqual(m.state, .expanded(page: 3))
        _ = m.handle(.holdBegan(.claudeApproval))
        XCTAssertEqual(m.handle(.holdEnded(.menu)), [], "승인이 남아 있다")
        XCTAssertEqual(m.handle(.holdEnded(.claudeApproval)), [.startCollapseTimer])
    }

    func testHoldOutsideExpandedChangesNothing() {
        for s: NotchState in [.idle, .collapsed(.music), .dropZone] {
            var m = machine(s, activity: .music)
            XCTAssertEqual(m.handle(.holdBegan(.menu)), [])
            XCTAssertEqual(m.handle(.holdEnded(.menu)), [])
            XCTAssertEqual(m.state, s)
        }
        // 접힌 채 hover 타이머가 도는 중 메뉴가 떠도 기존처럼 타이머를 건드리지 않는다.
        var h = machine(.idle)
        XCTAssertEqual(h.handle(.pointerEntered), [.startHoverTimer])
        XCTAssertEqual(h.handle(.holdBegan(.menu)), [])
        _ = h.handle(.hoverDelayElapsed)
        XCTAssertEqual(h.state, .expanded(page: 0))
    }

    func testPointerInsideFollowsEnterAndExit() {
        var m = machine(.idle, trigger: .click)
        XCTAssertFalse(m.pointerInside)
        XCTAssertFalse(m.showsPrehover)
        _ = m.handle(.pointerEntered)
        XCTAssertTrue(m.pointerInside)
        XCTAssertTrue(m.showsPrehover)
        _ = m.handle(.clicked)
        XCTAssertFalse(m.showsPrehover) // 펼치면 부풂 없음.
        _ = m.handle(.clickedOutside)
        XCTAssertTrue(m.showsPrehover)
        _ = m.handle(.pointerExited)
        XCTAssertFalse(m.pointerInside)
        XCTAssertFalse(m.showsPrehover)
        // hover 모드는 곧 펼쳐지므로 부풀지 않는다.
        var h = machine(.collapsed(.music), activity: .music)
        _ = h.handle(.pointerEntered)
        XCTAssertTrue(h.pointerInside)
        XCTAssertFalse(h.showsPrehover)
    }

    /// 단축키로 펼치면 포인터가 밖이어도 남고, 바깥 클릭·Esc·포인터가 들어왔다 나감으로 접힌다.
    func testKeyboardHoldKeepsOpenUntilMouseOrEscape() {
        func opened() -> NotchMachine {
            var m = machine(.idle)
            _ = m.handle(.clicked)
            _ = m.handle(.pointerExited)
            XCTAssertEqual(m.handle(.holdBegan(.keyboard)), [.cancelTimers])
            _ = m.handle(.collapseDelayElapsed)
            XCTAssertTrue(m.state.isExpanded)
            return m
        }
        var outside = opened()
        _ = outside.handle(.clickedOutside)
        XCTAssertEqual(outside.state, .idle)

        var escape = opened()
        _ = escape.handle(.escapePressed)
        XCTAssertEqual(escape.state, .idle)
        XCTAssertTrue(escape.holds.isEmpty, "다음 펼침에 남지 않는다")

        var mouse = opened()
        _ = mouse.handle(.pointerEntered)
        XCTAssertEqual(mouse.handle(.pointerExited), [.startCollapseTimer])

        var approval = opened()
        _ = approval.handle(.holdBegan(.claudeApproval))
        _ = approval.handle(.clickedOutside)
        XCTAssertTrue(approval.state.isExpanded, "승인 카드는 바깥 클릭에 남는다")
    }
}
