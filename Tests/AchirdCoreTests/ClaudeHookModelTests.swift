import XCTest
@testable import AchirdCore

// 픽스처(`Fixtures/claude/*.json`)는 Claude Code 훅 페이로드의 필드 구성만 따라 지어낸 예시다. 실제 대화 내용은 없다.
private func fixture(_ name: String) throws -> Data {
    let url = try XCTUnwrap(Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures/claude"))
    return try Data(contentsOf: url)
}

private func event(_ name: String) throws -> HookEvent {
    try XCTUnwrap(HookEvent.parse(try fixture(name)), name)
}

private func jsonObject(_ data: Data) throws -> [String: Any] {
    try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
}

private func decision(_ data: Data) throws -> [String: Any] {
    let root = try jsonObject(data)
    let output = try XCTUnwrap(root["hookSpecificOutput"] as? [String: Any])
    XCTAssertEqual(output["hookEventName"] as? String, "PermissionRequest")
    return try XCTUnwrap(output["decision"] as? [String: Any])
}

private func json(_ text: String) throws -> JSONValue {
    try JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))
}

final class ClaudeHookModelTests: XCTestCase {
    // MARK: 이벤트 파싱

    func testParsePermissionRequest() throws {
        let e = try event("permission-request-bash")
        XCTAssertEqual(e.name, "PermissionRequest")
        XCTAssertEqual(e.toolName, "Bash")
        XCTAssertNil(e.toolUseId)
        XCTAssertNil(e.agentId)
        XCTAssertEqual(e.sessionId, "5f0c7a1e-0000-4000-8000-0000000000a1")
        XCTAssertEqual(e.cwd, "/Users/example/demo")
        XCTAssertEqual(e.permissionMode, "default")
        XCTAssertEqual(e.toolInput?["command"]?.string, "python3 fit.py --all")
    }

    func testParseSubagentEvent() throws {
        let e = try event("pre-tool-use-subagent")
        XCTAssertEqual(e.name, "PreToolUse")
        XCTAssertEqual(e.agentId, "agent-3b9d")
        XCTAssertEqual(e.toolUseId, "toolu_example_01")
    }

    func testParseEventsWithoutTool() throws {
        let stop = try event("stop")
        XCTAssertEqual(stop.name, "Stop")
        XCTAssertNil(stop.toolName)
        XCTAssertNil(stop.toolInput)
        XCTAssertEqual(try event("post-tool-use").toolUseId, "toolu_example_02")
    }

    func testParseNotificationTypeAndRejectsMalformedPayloads() throws {
        let note = HookEvent.parse(Data(#"{"hook_event_name":"Notification","session_id":"s1","notification_type":"permission_prompt"}"#.utf8))
        XCTAssertEqual(note?.notificationType, "permission_prompt")
        XCTAssertNil(HookEvent.parse(Data("not json".utf8)))
        XCTAssertNil(HookEvent.parse(Data("[1,2]".utf8)))
        XCTAssertNil(HookEvent.parse(Data(#"{"session_id":"s1"}"#.utf8)), "이벤트 이름이 없다")
        XCTAssertNil(HookEvent.parse(Data(#"{"hook_event_name":"Stop"}"#.utf8)), "세션 id 가 없다")
        XCTAssertNil(HookEvent.parse(Data(#"{"hook_event_name":"Stop","session_id":""}"#.utf8)), "세션 id 가 비었다")
    }

    func testFailureKindIsReadOnlyFromStopFailure() {
        func parse(_ name: String) -> HookEvent? {
            HookEvent.parse(Data(#"{"hook_event_name":"\#(name)","session_id":"s1","error":"rate_limit","error_details":"429"}"#.utf8))
        }
        XCTAssertEqual(parse("StopFailure")?.failureKind, "rate_limit")
        XCTAssertNil(parse("PostToolUseFailure")?.failureKind, "도구 오류의 error 는 자유 글이다")
        XCTAssertEqual(HookEvent.parse(Data(#"{"hook_event_name":"SubagentStop","session_id":"s1","agent_id":"def456","agent_type":"Explore"}"#.utf8))?.agentId, "def456")
    }

    // MARK: 정규 JSON·해시

    func testCanonicalHashIgnoresKeyOrder() throws {
        let a = try json(#"{"b":1,"a":"x"}"#)
        let b = try json(#"{"a":"x","b":1}"#)
        XCTAssertEqual(a.stableHash, b.stableHash)
        XCTAssertNotEqual(a.stableHash, try json(#"{"a":"y"}"#).stableHash)
        XCTAssertEqual(a.stableHash.count, 64)
        XCTAssertEqual(JSONValue.string("x").stableHash, "ba2df4903a2c14e86dc3bcca58911b44ac1d2514b7227bf6eb08cfb978f55a1b")
    }

    func testCanonicalStringSortsKeysDropsSpacesAndNormalizesNumbers() throws {
        let v = try json(#"{ "z": [1.0, 2, -0.0, 1.5, 1e20], "a": {"y": null, "x": true}, "s": "a\"b\\c\n\u0001é/" }"#)
        XCTAssertEqual(v.canonicalString(), "{\"a\":{\"x\":true,\"y\":null},\"s\":\"a\\\"b\\\\c\\n\\u0001é/\",\"z\":[1,2,0,1.5,1e+20]}")
        XCTAssertEqual(try json("1").canonicalString(), try json("1.0").canonicalString())
    }

    func testCanonicalStringIsValidJSONThatRoundTrips() throws {
        let v = try json(#"{"k":["a\tb","한글",{"n":-3,"f":0.25}],"e":{}}"#)
        let again = try JSONDecoder().decode(JSONValue.self, from: Data(v.canonicalString().utf8))
        XCTAssertEqual(again, v)
    }

    // MARK: 응답

    func testAllowOnceIsExactLiteral() {
        XCTAssertEqual(
            String(data: HookResponse.allowOnce(), encoding: .utf8),
            #"{"hookSpecificOutput":{"hookEventName":"PermissionRequest","decision":{"behavior":"allow"}}}"#
        )
    }

    func testDenyHasMessageAndNoInterrupt() throws {
        let d = try decision(HookResponse.deny(message: HookResponse.notchDenyMessage))
        XCTAssertEqual(d["behavior"] as? String, "deny")
        XCTAssertEqual(d["message"] as? String, "사용자가 노치에서 거절함. 다른 방법을 쓰거나 멈추고 사용자에게 물을 것")
        XCTAssertNil(d["interrupt"])
    }

    func testDenyEscapesMessage() throws {
        let tricky = "따옴표 \" 역슬래시 \\ 줄바꿈 \n 제어 \u{7}"
        XCTAssertEqual(try decision(HookResponse.deny(message: tricky))["message"] as? String, tricky)
    }

    /// 세션 허용은 Claude Code 가 제안한 규칙만 그대로 쓰고, 저장 위치만 `session` 으로 바꾼다(설정 파일에 남기지 않는다).
    func testAllowForSessionEchoesSuggestionsAsSessionRules() throws {
        let suggestion = try json(#"{"type":"addRules","rules":[{"toolName":"Bash","ruleContent":"npm test"}],"behavior":"allow","destination":"localSettings"}"#)
        let d = try decision(try XCTUnwrap(HookResponse.allowForSession(suggestions: [suggestion])))
        XCTAssertEqual(d["behavior"] as? String, "allow")
        let rules = try XCTUnwrap(d["updatedPermissions"] as? [[String: Any]])
        XCTAssertEqual(rules.count, 1)
        XCTAssertEqual(rules[0]["type"] as? String, "addRules")
        XCTAssertEqual(rules[0]["behavior"] as? String, "allow")
        XCTAssertEqual(rules[0]["destination"] as? String, "session")
        let toolRules = try XCTUnwrap(rules[0]["rules"] as? [[String: Any]])
        XCTAssertEqual(toolRules.count, 1)
        XCTAssertEqual(toolRules[0]["toolName"] as? String, "Bash")
        XCTAssertEqual(toolRules[0]["ruleContent"] as? String, "npm test")
    }

    /// 제안이 없으면 세션 허용을 만들지 않는다(도구 전체 규칙을 지어내지 않는다).
    func testAllowForSessionWithoutSuggestionsIsNil() throws {
        XCTAssertNil(HookResponse.allowForSession(suggestions: nil))
        XCTAssertNil(HookResponse.allowForSession(suggestions: []))
        XCTAssertNil(HookResponse.allowForSession(suggestions: [.string("Bash")]))
    }

    func testParsePermissionSuggestions() throws {
        let with = try XCTUnwrap(HookEvent.parse(Data(#"{"hook_event_name":"PermissionRequest","session_id":"s","tool_name":"Bash","permission_suggestions":[{"type":"addRules","rules":[{"toolName":"Bash","ruleContent":"ls"}],"behavior":"allow","destination":"localSettings"}]}"#.utf8)))
        XCTAssertEqual(with.permissionSuggestions?.count, 1)
        let empty = try XCTUnwrap(HookEvent.parse(Data(#"{"hook_event_name":"PermissionRequest","session_id":"s","tool_name":"Bash","permission_suggestions":[]}"#.utf8)))
        XCTAssertNil(empty.permissionSuggestions)
        let missing = try XCTUnwrap(HookEvent.parse(Data(#"{"hook_event_name":"PermissionRequest","session_id":"s","tool_name":"Bash"}"#.utf8)))
        XCTAssertNil(missing.permissionSuggestions)
        let junk = try XCTUnwrap(HookEvent.parse(Data(#"{"hook_event_name":"PermissionRequest","session_id":"s","tool_name":"Bash","permission_suggestions":["Bash",1]}"#.utf8)))
        XCTAssertNil(junk.permissionSuggestions, "쓸 수 없는 제안만 있으면 버튼을 보이지 않는다")
    }

    /// `Stop` 의 `background_tasks` 에서 서브에이전트·워크플로만 센다(셸·모니터·팀원은 세지 않는다).
    func testParseStopRunningAgentTasks() throws {
        let stop = try XCTUnwrap(HookEvent.parse(Data(#"{"hook_event_name":"Stop","session_id":"s","background_tasks":[{"id":"1","type":"subagent","status":"running"},{"id":"2","type":"workflow","status":"running"},{"id":"3","type":"shell","status":"running"},{"id":"4","type":"monitor","status":"running"},{"id":"5","type":"teammate","status":"idle"}]}"#.utf8)))
        XCTAssertEqual(stop.runningAgentTasks, 2)
        let idle = try XCTUnwrap(HookEvent.parse(Data(#"{"hook_event_name":"Stop","session_id":"s","background_tasks":[]}"#.utf8)))
        XCTAssertEqual(idle.runningAgentTasks, 0)
        let old = try XCTUnwrap(HookEvent.parse(Data(#"{"hook_event_name":"Stop","session_id":"s"}"#.utf8)))
        XCTAssertEqual(old.runningAgentTasks, 0)
    }

    func testAnswerQuestionsKeepsInputAndAddsAnswers() throws {
        let e = try event("permission-request-ask-user-question")
        let input = try XCTUnwrap(e.toolInput)
        let d = try decision(HookResponse.answerQuestions(original: input, answers: ["Q1": "A", "Q2": "B, C"]))
        XCTAssertEqual(d["behavior"] as? String, "allow")
        let updated = try XCTUnwrap(d["updatedInput"] as? [String: Any])
        // 원본 questions 는 값이 그대로여야 한다(없거나 바뀌면 Claude Code 가 죽는다).
        let sent = try JSONDecoder().decode(JSONValue.self, from: JSONSerialization.data(withJSONObject: try XCTUnwrap(updated["questions"])))
        XCTAssertEqual(sent, input["questions"])
        XCTAssertEqual(updated["answers"] as? [String: String], ["Q1": "A", "Q2": "B, C"])
        XCTAssertNil(updated["answer"], "스칼라 answer 키는 보내지 않는다")
    }

    func testAnswerQuestionsKeepsUnknownInputKeys() throws {
        let input = try json(#"{"questions":[],"metadata":{"source":"x"}}"#)
        let updated = try XCTUnwrap(decision(HookResponse.answerQuestions(original: input, answers: [:]))["updatedInput"] as? [String: Any])
        XCTAssertEqual((updated["metadata"] as? [String: Any])?["source"] as? String, "x")
    }

    func testAnswerQuestionsWithoutQuestionsFallsBackToNoDecision() throws {
        XCTAssertEqual(HookResponse.answerQuestions(original: try json(#"{"question":"?"}"#), answers: ["?": "a"]), HookResponse.noDecision)
        XCTAssertEqual(HookResponse.answerQuestions(original: try json(#""x""#), answers: [:]), HookResponse.noDecision)
    }

    func testMultiSelectAnswerFollowsOptionOrder() {
        let options = ["csv", "png", "pdf"]
        XCTAssertEqual(HookResponse.multiSelectAnswer(selected: ["pdf", "csv"], optionOrder: options), "csv, pdf")
        XCTAssertEqual(HookResponse.multiSelectAnswer(selected: ["png"], optionOrder: options), "png")
        XCTAssertEqual(HookResponse.multiSelectAnswer(selected: [], optionOrder: options), "")
    }

    func testNoDecisionIsEmptyObject() {
        XCTAssertEqual(HookResponse.noDecision, Data("{}".utf8))
    }

    // MARK: 카드 분류·요약

    func testCardKinds() throws {
        let any = try json(#"{"command":"ls","file_path":"/a/b.txt","new_string":"x","old_string":"y","content":"z","notebook_path":"/a/n.ipynb","new_source":"s","url":"https://example.com","questions":[{"question":"q?"}]}"#)
        for tool in ["Bash", "Edit", "Write", "NotebookEdit", "WebFetch"] {
            XCTAssertEqual(ToolInputSummary.make(toolName: tool, input: any).kind, .approval, tool)
        }
        XCTAssertEqual(ToolInputSummary.make(toolName: "AskUserQuestion", input: any).kind, .question)
        for tool in ["ExitPlanMode", "mcp__x__y", "Task"] {
            XCTAssertEqual(ToolInputSummary.make(toolName: tool, input: any).kind, .summary, tool)
        }
    }

    func testApprovalWithoutDisplayableContentBecomesSummary() throws {
        // 보여 줄 내용이 없는 요청에 허용 버튼을 달지 않는다.
        XCTAssertEqual(ToolInputSummary.make(toolName: "Bash", input: nil).kind, .summary)
        XCTAssertEqual(ToolInputSummary.make(toolName: "Bash", input: try json(#"{"description":"x"}"#)).kind, .summary)
        XCTAssertEqual(ToolInputSummary.make(toolName: "Edit", input: try json(#"{"file_path":"/a/b"}"#)).kind, .summary)
        XCTAssertEqual(ToolInputSummary.make(toolName: "NotebookEdit", input: try json(#"{"notebook_path":"/a/n.ipynb","edit_mode":"delete"}"#)).kind, .summary)
        XCTAssertEqual(ToolInputSummary.make(toolName: "WebFetch", input: try json(#"{"prompt":"p"}"#)).kind, .summary)
        // 질문 카드도 질문 문장이 하나도 없으면 요약 카드다.
        for input in [#"{}"#, #"{"questions":[]}"#, #"{"questions":[{"header":"h"}]}"#, #"{"questions":[{"question":"  "}]}"#] {
            XCTAssertEqual(ToolInputSummary.make(toolName: "AskUserQuestion", input: try json(input)).kind, .summary, input)
        }
    }

    func testApprovalWithBlankContentBecomesSummary() throws {
        // 키는 있지만 값이 비었거나 공백뿐이면 보이는 것이 없으니 허용 버튼을 달지 않는다.
        let cases: [(String, String)] = [
            ("Bash", #"{"command":"","description":"설명만 있음"}"#),
            ("Bash", #"{"command":"  \n\t"}"#),
            ("Write", #"{"file_path":"/a/empty.txt","content":""}"#),
            ("Write", #"{"file_path":"/a/empty.txt","content":"\n\n"}"#),
            ("NotebookEdit", #"{"notebook_path":"/a/n.ipynb","new_source":""}"#),
            ("WebFetch", #"{"url":"","prompt":"p"}"#),
            ("Edit", #"{"file_path":"/a/b.py","old_string":"","new_string":""}"#),
            ("Edit", #"{"file_path":"/a/b.py","old_string":"  \n","new_string":" "}"#),
            ("Edit", #"{"file_path":"/a/b.py","new_string":""}"#),
        ]
        for (tool, input) in cases {
            XCTAssertEqual(ToolInputSummary.make(toolName: tool, input: try json(input)).kind, .summary, "\(tool) \(input)")
        }
    }

    func testEditThatDeletesTextShowsTheRemovedLines() throws {
        let input = try json(#"{"file_path":"/Users/example/demo/src/fit.py","old_string":"alpha = 0.1\nbeta = 2","new_string":""}"#)
        let s = ToolInputSummary.make(toolName: "Edit", input: input)
        XCTAssertEqual(s.kind, .approval)
        XCTAssertEqual(s.title, "Edit · fit.py")
        XCTAssertEqual(s.body, "- alpha = 0.1\n- beta = 2")
        XCTAssertEqual(s.detail, "/Users/example/demo/src/fit.py")
        // 공백만 남기는 편집도 지워지는 줄을 보여 준다.
        let blanked = try json(#"{"file_path":"/a/b.py","old_string":"x = 1","new_string":"\n"}"#)
        XCTAssertEqual(ToolInputSummary.make(toolName: "Edit", input: blanked).body, "- x = 1")
        // 끝의 줄바꿈은 빈 "- " 줄을 만들지 않는다.
        let trailing = try json(#"{"file_path":"/a/b.py","old_string":"alpha\n","new_string":""}"#)
        XCTAssertEqual(ToolInputSummary.make(toolName: "Edit", input: trailing).body, "- alpha")
        // 공통 본문은 새 문자열이며, Edit 승인 카드는 두 원문을 함께 받는다.
        let replaced = try json(#"{"file_path":"/a/b.py","old_string":"x = 1","new_string":"x = 2"}"#)
        XCTAssertEqual(ToolInputSummary.make(toolName: "Edit", input: replaced).body, "x = 2")
    }

    func testEditComparisonPreservesBothOriginalBlocksAndReplacementScope() {
        let old = "  첫째\r\n\t둘째\n"
        func summary(_ after: String, _ before: JSONValue?, all: Bool = false) -> ToolInputSummary {
            var input: [String: JSONValue] = ["file_path": .string("/tmp/example"), "new_string": .string(after), "replace_all": .bool(all)]
            input["old_string"] = before
            return ToolInputSummary.make(toolName: "Edit", input: .object(input))
        }
        for new in ["  바뀐 값\n", "\n\t", ""] {
            let result = summary(new, .string(old), all: true)
            XCTAssertEqual(result.kind, .approval)
            XCTAssertEqual(result.editComparison?.before, old)
            XCTAssertEqual(result.editComparison?.after, new)
            XCTAssertEqual(result.editComparison?.replacesAll, true)
        }
        XCTAssertEqual(summary("추가", .string("")).editComparison?.before, "")
        XCTAssertEqual(summary("추가", .string("")).editComparison?.replacesAll, false)
        XCTAssertNil(summary("수정", nil).editComparison)
        XCTAssertEqual(summary("\n", .string(" ")).kind, .summary)
    }

    func testBashSummaryShowsFullCommand() throws {
        let s = ToolInputSummary.make(toolName: "Bash", input: try json(#"{"command":"python3 fit.py --all","description":"재계산"}"#))
        XCTAssertEqual(s.title, "Bash")
        XCTAssertEqual(s.body, "python3 fit.py --all")
        XCTAssertEqual(s.detail, "재계산")
        let long = String(repeating: "echo hello; ", count: 100)
        XCTAssertEqual(ToolInputSummary.make(toolName: "Bash", input: .object(["command": .string(long)])).body, long)
        XCTAssertNil(ToolInputSummary.make(toolName: "Bash", input: .object(["command": .string("ls")])).detail)
    }

    func testEditSummaryShowsPathAndHead() throws {
        let e = try event("permission-request-edit")
        let s = ToolInputSummary.make(toolName: "Edit", input: e.toolInput)
        XCTAssertEqual(s.kind, .approval)
        XCTAssertTrue(s.title.contains("fit.py"))
        XCTAssertTrue(s.body.hasPrefix("alpha = 0.25"))
        XCTAssertEqual(s.body, "alpha = 0.25\nbeta = 2\nprint(alpha, beta)")
        XCTAssertEqual(s.detail, "/Users/example/demo/src/fit.py")
    }

    func testWriteAndNotebookAndWebFetchSummaries() throws {
        let w = ToolInputSummary.make(toolName: "Write", input: try json(#"{"file_path":"/a/out.csv","content":"x,y\n1,2"}"#))
        XCTAssertEqual(w.title, "Write · out.csv")
        XCTAssertEqual(w.body, "x,y\n1,2")
        XCTAssertEqual(w.detail, "/a/out.csv")
        let n = ToolInputSummary.make(toolName: "NotebookEdit", input: try json(#"{"notebook_path":"/a/n.ipynb","new_source":"print(1)"}"#))
        XCTAssertEqual(n.title, "NotebookEdit · n.ipynb")
        XCTAssertEqual(n.body, "print(1)")
        XCTAssertEqual(n.detail, "/a/n.ipynb")
        let f = ToolInputSummary.make(toolName: "WebFetch", input: try json(#"{"url":"https://example.com/a?b=1","prompt":"요약"}"#))
        XCTAssertEqual(f.body, "https://example.com/a?b=1")
        XCTAssertEqual(f.detail, "요약")
    }

    func testQuestionSummaryListsQuestionTexts() throws {
        let e = try event("permission-request-ask-user-question")
        let s = ToolInputSummary.make(toolName: "AskUserQuestion", input: e.toolInput)
        XCTAssertEqual(s.kind, .question)
        XCTAssertEqual(s.body, "어느 곡선으로 맞출까요?\n내보낼 형식은?")
    }

    func testSummaryCardListsSortedKeysWithShortenedValues() throws {
        let e = try event("permission-request-mcp")
        let s = ToolInputSummary.make(toolName: "mcp__lab__run_fit", input: e.toolInput)
        XCTAssertEqual(s.kind, .summary)
        XCTAssertEqual(s.title, "mcp__lab__run_fit")
        XCTAssertEqual(s.body, "cycles: 3\ndry_run: false\nnote: 첫 번째 줄…\nsample: A-17\ntemperature: 298.15")
        let plan = ToolInputSummary.make(toolName: "ExitPlanMode", input: try event("permission-request-exit-plan-mode").toolInput)
        XCTAssertEqual(plan.body, "plan: 1. 데이터 읽기…")
        let long = ToolInputSummary.make(toolName: "Task", input: .object(["prompt": .string(String(repeating: "가", count: 200))]))
        XCTAssertEqual(long.body, "prompt: " + String(repeating: "가", count: 120) + "…")
        XCTAssertEqual(ToolInputSummary.make(toolName: "Task", input: nil).body, "")
    }

    func testMCPToolName() {
        XCTAssertEqual(MCPToolName("mcp__lab__run_fit")?.tool, "run_fit")
        XCTAssertEqual(MCPToolName("mcp__lab__run_fit")?.note, "외부 도구 · lab")
        XCTAssertEqual(MCPToolName("mcp__ccd_turn__update__plan")?.tool, "update__plan")
        XCTAssertEqual(MCPToolName("mcp__1a59c906-04da-521d-bda7-7f71b9f9e01c__batch")?.note, "외부 도구")
        for name in ["Bash", "mcp__", "mcp__lab", "mcp__lab__", "mcp____run"] { XCTAssertNil(MCPToolName(name), name) }
    }
}
