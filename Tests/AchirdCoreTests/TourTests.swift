import XCTest
@testable import AchirdCore

final class TourTests: XCTestCase {
    func testStepsAdvanceOnlyForTheirOwnAction() {
        var tour = Tour()
        XCTAssertEqual(tour.steps, [.open, .turn, .drop, .agents, .cards])
        XCTAssertFalse(tour.did(.turn), "지금 단계가 아닌 일은 치지 않는다")
        XCTAssertTrue(tour.did(.open))
        XCTAssertFalse(tour.did(.open), "체크를 보이는 동안 다시 해도 한 번만 넘어간다")
        XCTAssertTrue(tour.isDone)
        XCTAssertTrue(tour.advance())
        XCTAssertEqual(tour.step, .turn)
        XCTAssertFalse(tour.isDone)
    }

    func testChoosingStepsWaitForTheButtonAndTheLastStepEnds() {
        var tour = Tour()
        while tour.step != .agents { XCTAssertTrue(tour.advance()) }
        XCTAssertFalse(tour.did(.agents))
        XCTAssertTrue(tour.advance())
        XCTAssertTrue(tour.isLast)
        XCTAssertFalse(tour.advance())
        XCTAssertEqual(tour.step, .cards)
    }

    func testGoingBackShowsTheStepAgainWithoutMovingOnByItself() {
        var tour = Tour()
        XCTAssertTrue(tour.isFirst)
        tour.goBack()
        XCTAssertEqual(tour.step, .open, "첫 단계보다 앞은 없다")
        XCTAssertTrue(tour.did(.open))
        XCTAssertTrue(tour.advance())
        XCTAssertTrue(tour.advance())
        XCTAssertFalse(tour.isReviewing)
        tour.goBack()
        XCTAssertEqual(tour.step, .turn)
        XCTAssertTrue(tour.isReviewing)
        XCTAssertFalse(tour.isDone)
        XCTAssertTrue(tour.advance())
        XCTAssertEqual(tour.step, .drop)
        XCTAssertFalse(tour.isReviewing, "멈춰 있던 단계로 돌아오면 다시 저절로 넘어간다")
    }

    func testStepsThatCannotBeDoneAreLeftOut() {
        XCTAssertEqual(Tour(canTurn: false, canDrop: false).steps, [.open, .agents, .cards])
        XCTAssertEqual(Tour(canTurn: true, canDrop: false).steps, [.open, .turn, .agents, .cards])
    }

    @MainActor
    func testTourIsPendingOnlyOnAMacWithoutSavedSettings() throws {
        let name = "TourTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }

        XCTAssertTrue(TourMemory(defaults: defaults).isPending)
        SettingsStore(defaults: defaults).save()
        XCTAssertTrue(TourMemory(defaults: defaults).isPending, "중간에 끄면 다음 실행에 다시 띄운다")
        TourMemory(defaults: defaults).finish()
        XCTAssertFalse(TourMemory(defaults: defaults).isPending)
    }

    @MainActor
    func testExistingUserNeverSeesTheTour() throws {
        let name = "TourTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        SettingsStore(defaults: defaults).save()
        XCTAssertFalse(TourMemory(defaults: defaults).isPending)
    }

    func testTourKeepsTheNotchOpenThroughAFileDrop() {
        var machine = NotchMachine()
        _ = machine.handle(.holdBegan(.tour))
        _ = machine.handle(.expandRequested(nil))
        _ = machine.handle(.pointerEntered)
        XCTAssertEqual(machine.handle(.pointerExited), [])
        _ = machine.handle(.clickedOutside)
        XCTAssertTrue(machine.state.isExpanded, "Finder 를 눌러도 접히지 않는다")
        machine.pageShown(2)
        _ = machine.handle(.fileDragEntered)
        XCTAssertEqual(machine.state, .dropZone)
        _ = machine.handle(.fileDropped)
        XCTAssertEqual(machine.state, .expanded(page: 2))
        XCTAssertEqual(machine.handle(.holdEnded(.tour)), [.startCollapseTimer])
    }
}
