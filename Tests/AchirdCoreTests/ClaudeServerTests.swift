import XCTest
@testable import AchirdCore

final class ClaudeServerTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("ClaudeServerTests-\(UUID().uuidString)")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    // MARK: parser

    private func raw(_ head: String, body: String = "") -> Data { Data((head + "\r\n\r\n" + body).utf8) }

    func testParsesCompleteRequest() throws {
        let data = raw("POST /achird/hook?event=PreToolUse HTTP/1.1\r\nHost: 127.0.0.1\r\nX-Achird-Token: abc\r\nContent-Length: 5", body: "hello")
        guard case .request(let r) = HTTPRequest.parseHTTP(data) else { return XCTFail("not a request") }
        XCTAssertEqual(r.method, "POST")
        XCTAssertEqual(r.path, "/achird/hook")
        XCTAssertEqual(r.query, ["event": "PreToolUse"])
        XCTAssertEqual(r.headers["x-achird-token"], "abc")
        XCTAssertEqual(r.headers["host"], "127.0.0.1")
        XCTAssertEqual(r.body, Data("hello".utf8))
    }

    func testIncompleteUntilBodyArrives() {
        XCTAssertEqual(HTTPRequest.parseHTTP(Data("POST /x HTTP/1.1\r\nContent-Le".utf8)), .incomplete)
        XCTAssertEqual(HTTPRequest.parseHTTP(raw("POST /x HTTP/1.1\r\nContent-Length: 5", body: "he")), .incomplete)
        guard case .request(let r) = HTTPRequest.parseHTTP(raw("POST /x HTTP/1.1\r\nContent-Length: 5", body: "hello")) else { return XCTFail() }
        XCTAssertEqual(r.body.count, 5)
    }

    func testOversizedBodyIsTooLargeBeforeAnyBodyArrives() {
        // 본문이 한 바이트도 오기 전에 선언만으로 거절한다.
        XCTAssertEqual(HTTPRequest.parseHTTP(raw("POST /x HTTP/1.1\r\nContent-Length: 1048577")), .tooLarge)
        XCTAssertEqual(HTTPRequest.parseHTTP(raw("POST /x HTTP/1.1\r\nContent-Length: 10"), maxBody: 9), .tooLarge)
        XCTAssertEqual(HTTPRequest.parseHTTP(raw("POST /x HTTP/1.1\r\nContent-Length: 99999999999999999999999")), .tooLarge)
        // 상한 정확히는 통과, 헤더가 안 끝났으면 아직 판정하지 않는다.
        XCTAssertEqual(HTTPRequest.parseHTTP(raw("POST /x HTTP/1.1\r\nContent-Length: 1048576")), .incomplete)
        XCTAssertEqual(HTTPRequest.parseHTTP(Data("POST /x HTTP/1.1\r\nContent-Length: 1048577\r\n".utf8)), .incomplete)
        guard case .request = HTTPRequest.parseHTTP(raw("POST /x HTTP/1.1\r\nContent-Length: 0")) else { return XCTFail() }
    }

    func testHeadParsedWithoutBody() throws {
        let data = raw("POST /achird/hook?event=Stop HTTP/1.1\r\nX-Achird-Token: abc\r\nContent-Length: 500")
        guard case .head(let head, let offset) = HTTPRequest.parseHead(data) else { return XCTFail("no head") }
        XCTAssertEqual(head.method, "POST")
        XCTAssertEqual(head.path, "/achird/hook")
        XCTAssertEqual(head.query, ["event": "Stop"])
        XCTAssertEqual(head.headers["x-achird-token"], "abc")
        XCTAssertEqual(head.contentLength, 500)
        XCTAssertEqual(offset, data.count)
        XCTAssertEqual(HTTPRequest.parseHead(Data("POST /x HTTP/1.1\r\nContent-Len".utf8)), .incomplete)
        XCTAssertEqual(HTTPRequest.parseHead(raw("nonsense")), .invalid)
    }

    func testHeadOffsetHonorsDataSlices() throws {
        let data = Data("junk".utf8) + raw("POST /x HTTP/1.1\r\nContent-Length: 2", body: "ok")
        let slice = data.dropFirst(4)
        guard case .head(_, let offset) = HTTPRequest.parseHead(slice) else { return XCTFail() }
        XCTAssertEqual(offset, slice.count - 2)
        guard case .request(let r) = HTTPRequest.parseHTTP(slice) else { return XCTFail() }
        XCTAssertEqual(r.body, Data("ok".utf8))
    }

    func testWrongTokenDecidedFromHeadersAloneBeforeBody() throws {
        // 헤더만 있고 본문은 한 바이트도 안 온 버퍼. 요청은 아직 없지만 머리로 401 이 나온다.
        let data = raw("POST /achird/hook?event=Stop HTTP/1.1\r\nX-Achird-Token: wrong\r\nContent-Length: 1000")
        XCTAssertEqual(HTTPRequest.parseHTTP(data), .incomplete)
        guard case .head(let head, _) = HTTPRequest.parseHead(data) else { return XCTFail() }
        XCTAssertEqual(ClaudeRoute.route(head: head, token: "secret"), .unauthorized)
    }

    func testRouteTooLargeIsReachableFromHead() throws {
        let data = raw("POST /achird/hook?event=Stop HTTP/1.1\r\nX-Achird-Token: secret\r\nContent-Length: 1048577")
        guard case .head(let head, _) = HTTPRequest.parseHead(data) else { return XCTFail() }
        XCTAssertEqual(ClaudeRoute.route(head: head, token: "secret"), .tooLarge)
        // 토큰이 틀린 큰 요청은 413 이 아니라 401.
        guard case .head(let bad, _) = HTTPRequest.parseHead(raw("POST /x HTTP/1.1\r\nX-Achird-Token: no\r\nContent-Length: 1048577")) else { return XCTFail() }
        XCTAssertEqual(ClaudeRoute.route(head: bad, token: "secret"), .unauthorized)
    }

    func testDuplicateContentLengthIsInvalid() {
        XCTAssertEqual(HTTPRequest.parseHead(raw("POST /x HTTP/1.1\r\nContent-Length: 1\r\nContent-Length: 1")), .invalid)
        XCTAssertEqual(HTTPRequest.parseHead(raw("POST /x HTTP/1.1\r\nX-Achird-Token: a\r\nX-Achird-Token: b")), .invalid)
        XCTAssertEqual(HTTPRequest.parseHead(raw("POST /x HTTP/1.1\r\nHost: 127.0.0.1\r\nHost: evil")), .invalid)
    }

    func testDescriptionsNeverContainHeaderValuesOrBody() throws {
        let data = raw("POST /achird/hook?event=Stop HTTP/1.1\r\nX-Achird-Token: s3cr3t-value\r\nContent-Length: 6", body: "BODYxx")
        guard case .request(let r) = HTTPRequest.parseHTTP(data), case .head(let head, _) = HTTPRequest.parseHead(data) else { return XCTFail() }
        let texts = [String(describing: r), String(reflecting: r), String(describing: head), String(reflecting: head),
                     String(describing: HTTPParse.request(r)), String(reflecting: HTTPParse.request(r)),
                     String(describing: HTTPHeadParse.head(head, bodyOffset: 1))]
        for t in texts {
            XCTAssertFalse(t.contains("s3cr3t-value"), t)
            XCTAssertFalse(t.contains("BODYxx"), t)
        }
    }

    func testParseResultsAreSendable() {
        func requireSendable<T: Sendable>(_: T.Type) {}
        requireSendable(HTTPParse.self); requireSendable(HTTPHeadParse.self); requireSendable(HTTPHead.self)
        requireSendable(HTTPRequest.self); requireSendable(ClaudeRoute.self)
    }

    func testMalformedInputIsInvalid() {
        XCTAssertEqual(HTTPRequest.parseHTTP(raw("garbage")), .invalid)
        XCTAssertEqual(HTTPRequest.parseHTTP(raw("POST /x HTTP/1.1\r\nTransfer-Encoding: chunked")), .invalid)
        XCTAssertEqual(HTTPRequest.parseHTTP(raw("POST /x HTTP/1.1\r\nContent-Length: -1")), .invalid)
        XCTAssertEqual(HTTPRequest.parseHTTP(raw("POST /x HTTP/1.1\r\nContent-Length: abc")), .invalid)
        XCTAssertEqual(HTTPRequest.parseHTTP(raw("POST /x HTTP/1.1\r\nNoColonHeader")), .invalid)
        XCTAssertEqual(HTTPRequest.parseHTTP(Data(repeating: 0x41, count: 20_000)), .invalid)
    }

    func testQueryIsPercentDecoded() throws {
        guard case .request(let r) = HTTPRequest.parseHTTP(raw("POST /achird/hook?event=Pre%20Tool&flag HTTP/1.1")) else { return XCTFail() }
        XCTAssertEqual(r.query, ["event": "Pre Tool", "flag": ""])
    }

    // MARK: routing

    private func request(_ target: String, token: String? = "secret", method: String = "POST", body: Data = Data()) -> HTTPRequest {
        var head = "\(method) \(target) HTTP/1.1"
        if let token { head += "\r\nX-Achird-Token: \(token)" }
        head += "\r\nContent-Length: \(body.count)"
        let data = Data((head + "\r\n\r\n").utf8) + body
        guard case .request(let r) = HTTPRequest.parseHTTP(data) else { fatalError("fixture did not parse") }
        return r
    }

    func testWrongTokenIsUnauthorized() {
        XCTAssertEqual(ClaudeRoute.route(request("/achird/hook?event=Stop", token: "wrong"), token: "secret"), .unauthorized)
        XCTAssertEqual(ClaudeRoute.route(request("/achird/hook?event=Stop", token: "secre"), token: "secret"), .unauthorized)
        // 토큰이 틀리면 없는 경로도 404 가 아니라 401.
        XCTAssertEqual(ClaudeRoute.route(request("/nope", token: "wrong"), token: "secret"), .unauthorized)
    }

    func testMissingTokenIsUnauthorized() {
        XCTAssertEqual(ClaudeRoute.route(request("/achird/hook?event=Stop", token: nil), token: "secret"), .unauthorized)
        XCTAssertEqual(ClaudeRoute.route(request("/achird/hook?event=Stop", token: ""), token: ""), .unauthorized)
    }

    func testHookRoute() {
        XCTAssertEqual(ClaudeRoute.route(request("/achird/hook?event=PreToolUse"), token: "secret"), .hook(event: "PreToolUse"))
        XCTAssertEqual(ClaudeRoute.route(request("/achird/hook"), token: "secret"), .notFound)
        XCTAssertEqual(ClaudeRoute.route(request("/achird/hook?event="), token: "secret"), .notFound)
    }

    func testGeminiRoute() {
        XCTAssertEqual(ClaudeRoute.route(request("/achird/gemini?event=PreToolUse"), token: "secret"), .gemini(event: "PreToolUse"))
        XCTAssertEqual(ClaudeRoute.route(request("/achird/gemini?event=Stop"), token: "secret"), .gemini(event: "Stop"))
        XCTAssertEqual(ClaudeRoute.route(request("/achird/gemini"), token: "secret"), .notFound)
        XCTAssertEqual(ClaudeRoute.route(request("/achird/gemini?event="), token: "secret"), .notFound)
        XCTAssertEqual(ClaudeRoute.route(request("/achird/gpt?event=PermissionRequest"), token: "secret"), .gpt(event: "PermissionRequest"))
        XCTAssertEqual(ClaudeRoute.route(request("/achird/gpt"), token: "secret"), .notFound)
    }

    func testModRoute() {
        XCTAssertEqual(ClaudeRoute.route(request("/achird/mod/session.measure"), token: "secret"), .mod(event: "session.measure"))
        XCTAssertEqual(ClaudeRoute.route(request("/achird/mod/"), token: "secret"), .notFound)
        XCTAssertEqual(ClaudeRoute.route(request("/achird/mod/a/b"), token: "secret"), .notFound)
    }

    func testUnknownPathNotFound() {
        XCTAssertEqual(ClaudeRoute.route(request("/"), token: "secret"), .notFound)
        XCTAssertEqual(ClaudeRoute.route(request("/achird/other"), token: "secret"), .notFound)
        XCTAssertEqual(ClaudeRoute.route(request("/achird/hook?event=Stop", method: "GET"), token: "secret"), .notFound)
    }

    func testRouteRejectsOversizedBodyAfterAuth() {
        let big = Data(repeating: 0x61, count: 17)
        XCTAssertEqual(ClaudeRoute.route(request("/achird/hook?event=Stop", body: big), token: "secret", maxBody: 16), .tooLarge)
        XCTAssertEqual(ClaudeRoute.route(request("/achird/hook?event=Stop", token: "x", body: big), token: "secret", maxBody: 16), .unauthorized)
    }

    func testConstantTimeEqual() {
        XCTAssertTrue(ClaudeRoute.constantTimeEqual("abc", "abc"))
        XCTAssertFalse(ClaudeRoute.constantTimeEqual("abc", "abd"))
        XCTAssertFalse(ClaudeRoute.constantTimeEqual("abc", "abcd"))
        XCTAssertTrue(ClaudeRoute.constantTimeEqual("", ""))
    }

    func testEndpointConstants() {
        XCTAssertEqual(ClaudeEndpoint.port, 52733)
        XCTAssertEqual(ClaudeEndpoint.tokenHeader, "X-Achird-Token")
        XCTAssertEqual(ClaudeEndpoint.tokenURL.lastPathComponent, "hook-token")
        XCTAssertEqual(ClaudeEndpoint.tokenURL.deletingLastPathComponent().lastPathComponent, "achird notch")
    }

    // MARK: token file

    private func mode(_ url: URL) throws -> Int {
        try XCTUnwrap(FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber).intValue
    }

    func testTokenCreatedWith0600() throws {
        let dir = root.appendingPathComponent("achird notch")
        let file = dir.appendingPathComponent("hook-token")
        let token = try HookToken.loadOrCreate(at: file)
        XCTAssertEqual(token.count, 64)
        XCTAssertNotNil(token.range(of: "^[0-9a-f]{64}$", options: .regularExpression))
        XCTAssertEqual(try mode(file), 0o600)
        XCTAssertEqual(try mode(dir), 0o700)
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), token)
        // 임시 파일이 남지 않는다.
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path), ["hook-token"])
    }

    func testTokenReusedOnSecondLoad() throws {
        let file = root.appendingPathComponent("hook-token")
        let first = try HookToken.loadOrCreate(at: file)
        XCTAssertEqual(try HookToken.loadOrCreate(at: file), first)
        try Data("  spaced-token \n".utf8).write(to: file)
        XCTAssertEqual(try HookToken.loadOrCreate(at: file), "spaced-token")
    }

    func testTokenPermissionsRepaired() throws {
        let file = root.appendingPathComponent("hook-token")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data("keep-me".utf8).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)
        XCTAssertEqual(try HookToken.loadOrCreate(at: file), "keep-me")
        XCTAssertEqual(try mode(file), 0o600)
    }

    func testEmptyTokenFileIsReplaced() throws {
        let file = root.appendingPathComponent("hook-token")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data(" \n".utf8).write(to: file)
        let token = try HookToken.loadOrCreate(at: file)
        XCTAssertEqual(token.count, 64)
        XCTAssertEqual(try mode(file), 0o600)
    }

    /// UTF-8 이 아닌 깨진 파일도 새 토큰으로 바꾼다(던지면 서버가 뜨지 않는다).
    func testNonUTF8TokenFileIsReplaced() throws {
        let file = root.appendingPathComponent("hook-token")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data([0xFF, 0xFE]).write(to: file)
        let token = try HookToken.loadOrCreate(at: file)
        XCTAssertNotNil(token.range(of: "^[0-9a-f]{64}$", options: .regularExpression))
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), token)
        XCTAssertEqual(try mode(file), 0o600)
    }

    func testExistingFolderIsTightenedTo0700() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root.path)
        _ = try HookToken.loadOrCreate(at: root.appendingPathComponent("hook-token"))
        XCTAssertEqual(try mode(root), 0o700)
        // 토큰 파일이 이미 있는 재실행에서도 폴더를 고친다.
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root.path)
        _ = try HookToken.loadOrCreate(at: root.appendingPathComponent("hook-token"))
        XCTAssertEqual(try mode(root), 0o700)
    }

    func testTokenFileOrDirectorySymlinkIsRejected() throws {
        let fm = FileManager.default
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        let target = root.appendingPathComponent("real-secret")
        try Data("do-not-touch".utf8).write(to: target)
        let link = root.appendingPathComponent("hook-token")
        try fm.createSymbolicLink(at: link, withDestinationURL: target)
        XCTAssertThrowsError(try HookToken.loadOrCreate(at: link)) { error in
            guard case HookTokenError.symlink = error else { return XCTFail("unexpected error: \(error)") }
        }
    }
}
