import XCTest
@testable import AchirdCore

private func json(_ text: String) -> JSONValue {
    try! JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))
}

private func plan(_ statuses: String...) -> [PlanItem] {
    statuses.enumerated().map { PlanItem(content: "step \($0.offset + 1)", status: $0.element) }
}

private func statuses(_ plan: [PlanItem]) -> [String] { plan.map(\.status) }

final class ClaudePlanReducerTests: XCTestCase {
    func testItemsReplaceThePlan() {
        let old = plan("completed")
        let new = PlanReducer.apply(json(#"{"items":[{"content":"a","status":"in_progress"},{"content":"b","status":"pending","extra":1}],"scope":"x"}"#), to: old)
        XCTAssertEqual(new, [PlanItem(content: "a", status: "in_progress"), PlanItem(content: "b", status: "pending")])
    }

    func testItemsSkipEntriesWithoutContentAndDefaultMissingStatus() {
        let new = PlanReducer.apply(json(#"{"items":[{"status":"pending"},{"content":"keep"}]}"#), to: [])
        XCTAssertEqual(new, [PlanItem(content: "keep", status: "pending")])
    }

    func testAdvanceCompletesCurrentAndStartsNextPending() {
        XCTAssertEqual(statuses(PlanReducer.apply(json(#"{"advance":true}"#), to: plan("in_progress", "pending", "pending"))),
                       ["completed", "in_progress", "pending"])
    }

    func testAdvanceOnLastItemOnlyCompletes() {
        XCTAssertEqual(statuses(PlanReducer.apply(json(#"{"advance":true}"#), to: plan("completed", "in_progress"))),
                       ["completed", "completed"])
    }

    func testAdvanceWithoutCurrentStartsFirstPending() {
        XCTAssertEqual(statuses(PlanReducer.apply(json(#"{"advance":true}"#), to: plan("completed", "pending", "pending"))),
                       ["completed", "in_progress", "pending"])
    }

    func testAdvanceFalseIsIgnored() {
        let p = plan("in_progress", "pending")
        XCTAssertEqual(PlanReducer.apply(json(#"{"advance":false}"#), to: p), p)
    }

    func testDoneIsOneBasedAndIgnoresOutOfRange() {
        XCTAssertEqual(statuses(PlanReducer.apply(json(#"{"done":[1,3,0,9]}"#), to: plan("in_progress", "pending", "pending"))),
                       ["completed", "pending", "completed"])
    }

    func testStartIsOneBased() {
        XCTAssertEqual(statuses(PlanReducer.apply(json(#"{"start":3}"#), to: plan("completed", "pending", "pending"))),
                       ["completed", "pending", "in_progress"])
        let p = plan("pending")
        XCTAssertEqual(PlanReducer.apply(json(#"{"start":2}"#), to: p), p)
    }

    func testDoneAndStartInOneCall() {
        XCTAssertEqual(statuses(PlanReducer.apply(json(#"{"done":[2],"start":4}"#), to: plan("completed", "in_progress", "pending", "pending"))),
                       ["completed", "completed", "pending", "in_progress"])
    }

    func testItemsThenAdvanceInOneCall() {
        let new = PlanReducer.apply(json(#"{"items":[{"content":"a","status":"in_progress"},{"content":"b","status":"pending"}],"advance":true}"#), to: [])
        XCTAssertEqual(statuses(new), ["completed", "in_progress"])
    }

    func testUnknownOrEmptyInputLeavesPlanUnchanged() {
        let p = plan("in_progress", "pending")
        XCTAssertEqual(PlanReducer.apply(json("{}"), to: p), p)
        XCTAssertEqual(PlanReducer.apply(json(#"{"scope":"new_task"}"#), to: p), p)
        XCTAssertEqual(PlanReducer.apply(json(#"{"done":"1","start":"2"}"#), to: p), p)
        XCTAssertEqual(PlanReducer.apply(json(#"[1,2]"#), to: p), p)
        XCTAssertEqual(PlanReducer.apply(.null, to: p), p)
    }
}
