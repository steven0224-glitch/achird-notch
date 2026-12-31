import XCTest
@testable import AchirdCore

final class ClaudeDeepLinkTests: XCTestCase {
    func testDeepLinkAcceptsLocalId() {
        XCTAssertEqual(ClaudeDeepLink.url(hostSessionId: "local_0b49cf43-629c")?.absoluteString,
                       "claude://code/continue?session=local_0b49cf43-629c")
        XCTAssertNotNil(ClaudeDeepLink.url(hostSessionId: "local_" + String(repeating: "a", count: 64)), "64자까지")
    }

    /// CLI 세션 id·쿼리 주입·너무 긴 id 는 링크를 만들지 않는다(추측한 URL 을 열지 않게).
    func testDeepLinkRejectsCliIdAndInjection() {
        for id in ["abc", "local_x&y=1", "local_" + String(repeating: "a", count: 65), "local_", "0b49cf43-629c",
                   "local_가나", "local_x y", "LOCAL_x"] {
            XCTAssertNil(ClaudeDeepLink.url(hostSessionId: id), id)
        }
    }
}

final class ClaudeQuestionFormTests: XCTestCase {
    private func input(_ questions: [JSONValue]) -> JSONValue { .object(["questions": .array(questions)]) }

    private func question(_ text: String, multi: Bool = false, _ labels: [String]) -> JSONValue {
        .object([
            "question": .string(text), "header": .string("h"), "multiSelect": .bool(multi),
            "options": .array(labels.map { .object(["label": .string($0), "description": .string("about \($0)")]) }),
        ])
    }

    func testParsesQuestionsInOrder() throws {
        let qs = try XCTUnwrap(ClaudeQuestionForm.questions(input([question("A?", ["x", "y"]), question("B?", multi: true, ["p"])])))
        XCTAssertEqual(qs.map(\.text), ["A?", "B?"])
        XCTAssertEqual(qs.map(\.multiSelect), [false, true])
        XCTAssertEqual(qs[0].options, [.init(label: "x", description: "about x"), .init(label: "y", description: "about y")])
    }

    /// 노치에서 답할 수 없는 모양이면 nil — 카드는 [데스크탑에서 답하기]만 보인다.
    func testUnanswerableShapesAreNil() {
        XCTAssertNil(ClaudeQuestionForm.questions(nil))
        XCTAssertNil(ClaudeQuestionForm.questions(input([])))
        XCTAssertNil(ClaudeQuestionForm.questions(input([question("A?", [])])), "선택지 없는 질문")
        XCTAssertNil(ClaudeQuestionForm.questions(input([question("A?", ["x"]), question("A?", ["y"])])), "같은 문장 두 번")
        XCTAssertNil(ClaudeQuestionForm.questions(input([question("  ", ["x"])])), "빈 문장")
        XCTAssertNil(ClaudeQuestionForm.questions(input([question("A?", ["x", "x"])])), "같은 라벨 두 번")
        XCTAssertNil(ClaudeQuestionForm.questions(input([question("A?", ["x", " \n"])])), "공백뿐인 라벨")
    }

    func testAnswersNeedEveryQuestion() throws {
        let qs = try XCTUnwrap(ClaudeQuestionForm.questions(input([question("A?", ["x", "y"]), question("B?", multi: true, ["p", "q", "r"])])))
        XCTAssertNil(ClaudeQuestionForm.answers(qs, selected: ["A?": ["x"]]))
        XCTAssertNil(ClaudeQuestionForm.answers(qs, selected: ["A?": ["x"], "B?": []]))
        XCTAssertEqual(ClaudeQuestionForm.answers(qs, selected: ["A?": ["y"], "B?": ["r", "p"]]), ["A?": "y", "B?": "p, r"],
                       "여러 개 고르기는 선택지 순서로 잇는다")
        XCTAssertNil(ClaudeQuestionForm.answers(qs, selected: ["A?": ["x", "y"], "B?": ["p"]]), "하나 고르기에 둘")
        XCTAssertNil(ClaudeQuestionForm.answers(qs, selected: ["A?": ["z"], "B?": ["p"]]), "없는 라벨")
    }
}
