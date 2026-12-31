import Foundation

/// 헤더 값(`x-achird-token` 포함)과 본문은 어떤 `description` 에도 넣지 않는다. 엣지가 객체를 그대로 로그에 찍어도 토큰이 새지 않게 하려는 것.
private func redacted(_ type: String, method: String, path: String, headerCount: Int, bodyBytes: Int) -> String {
    "\(type)(\(method) \(path), headers: \(headerCount), body: \(bodyBytes) bytes)"
}

/// 루프백 서버가 받은 HTTP 요청 하나. 소켓 없이 시험할 수 있도록 바이트 → 값 변환만 한다.
public struct HTTPRequest: Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible {
    public var method: String
    public var path: String
    public var query: [String: String]
    /// 키는 소문자.
    public var headers: [String: String]
    public var body: Data

    public init(method: String, path: String, query: [String: String] = [:], headers: [String: String] = [:], body: Data = Data()) {
        self.method = method
        self.path = path
        self.query = query
        self.headers = headers
        self.body = body
    }

    public var description: String { redacted("HTTPRequest", method: method, path: path, headerCount: headers.count, bodyBytes: body.count) }
    public var debugDescription: String { description }
}

/// 본문이 오기 전에 헤더만으로 만든 요청 머리. 인증·경로·크기 판정은 이것만으로 한다.
public struct HTTPHead: Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible {
    public var method: String
    public var path: String
    public var query: [String: String]
    /// 키는 소문자.
    public var headers: [String: String]
    /// 선언된 본문 길이. `Content-Length` 가 없으면 0.
    public var contentLength: Int

    public init(method: String, path: String, query: [String: String] = [:], headers: [String: String] = [:], contentLength: Int = 0) {
        self.method = method
        self.path = path
        self.query = query
        self.headers = headers
        self.contentLength = contentLength
    }

    public var description: String { redacted("HTTPHead", method: method, path: path, headerCount: headers.count, bodyBytes: contentLength) }
    public var debugDescription: String { description }
}

public enum HTTPHeadParse: Equatable, Sendable {
    /// 헤더 끝(`\r\n\r\n`)이 아직 안 왔다.
    case incomplete
    /// `bodyOffset` 은 버퍼 맨 앞에서 본문이 시작하는 곳까지의 바이트 수.
    case head(HTTPHead, bodyOffset: Int)
    /// 형식 오류, `Transfer-Encoding`, 잘못된 `Content-Length`, 헤더 블록 상한 초과.
    case invalid
}

public enum HTTPParse: Equatable, Sendable {
    /// 헤더 끝이나 본문이 아직 다 안 왔다. 더 읽는다.
    case incomplete
    case request(HTTPRequest)
    /// 형식 오류, chunked. 연결을 닫는다(400).
    case invalid
    /// 헤더가 끝났고 `Content-Length` 가 상한을 넘는다. 본문을 기다리지 않고 거절한다(413).
    case tooLarge
}

extension HTTPRequest {
    /// 헤더 블록 상한. 넘으면 악의적 입력으로 본다.
    static let maxHeaderBytes = 16 * 1024

    /// 헤더만 읽는다. 엣지는 `.head` 가 나오면 `ClaudeRoute.route(head:token:)` 로 판정하고, 통과한 뒤에만 본문을 더 읽는다.
    public static func parseHead(_ buffer: Data) -> HTTPHeadParse {
        guard let end = buffer.range(of: Data("\r\n\r\n".utf8)) else {
            return buffer.count > maxHeaderBytes ? .invalid : .incomplete
        }
        guard end.lowerBound - buffer.startIndex <= maxHeaderBytes,
              let text = String(data: buffer[buffer.startIndex..<end.lowerBound], encoding: .utf8) else { return .invalid }

        var lines = text.components(separatedBy: "\r\n")
        let requestLine = lines.removeFirst().split(separator: " ", omittingEmptySubsequences: false)
        guard requestLine.count == 3, requestLine[2].hasPrefix("HTTP/1."),
              !requestLine[0].isEmpty, requestLine[1].hasPrefix("/"),
              let target = URLComponents(string: String(requestLine[1])) else { return .invalid }

        var headers: [String: String] = [:]
        for line in lines {
            guard let colon = line.firstIndex(of: ":"), colon != line.startIndex else { return .invalid }
            let name = line[..<colon].lowercased()
            guard !name.contains(where: \.isWhitespace) else { return .invalid }
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            // Content-Length 나 인증·호스트 헤더가 두 번 오면 요청 밀수·우회 단서이므로 거절한다.
            if (name == "content-length" || name == "host" || name == "authorization" || name == ClaudeEndpoint.tokenHeader.lowercased()),
               headers[name] != nil { return .invalid }
            headers[name] = value
        }
        if headers["transfer-encoding"] != nil { return .invalid }

        var length = 0
        if let raw = headers["content-length"] {
            guard !raw.isEmpty, raw.allSatisfy({ $0.isASCII && $0.isNumber }) else { return .invalid }
            length = Int(raw) ?? .max // 자릿수가 Int 를 넘으면 상한 초과로 취급
        }

        let query = (target.queryItems ?? []).reduce(into: [String: String]()) { $0[$1.name] = $1.value ?? "" }
        let head = HTTPHead(method: String(requestLine[0]), path: target.path, query: query, headers: headers, contentLength: length)
        return .head(head, bodyOffset: end.upperBound - buffer.startIndex)
    }

    /// `Content-Length` 본문만 지원한다. 본문이 `maxBody` 를 넘는다고 선언하면 본문을 기다리지 않고 `.tooLarge`.
    /// 인증 전에 본문을 읽지 않으려면 이 함수 전에 `parseHead` 로 판정할 것.
    public static func parseHTTP(_ buffer: Data, maxBody: Int = 1_048_576) -> HTTPParse {
        switch parseHead(buffer) {
        case .incomplete: return .incomplete
        case .invalid: return .invalid
        case .head(let head, let offset):
            if head.contentLength > maxBody { return .tooLarge }
            let start = buffer.startIndex + offset
            guard buffer.endIndex - start >= head.contentLength else { return .incomplete }
            return .request(HTTPRequest(
                method: head.method, path: head.path, query: head.query, headers: head.headers,
                body: Data(buffer[start..<(start + head.contentLength)])
            ))
        }
    }
}

public enum ClaudeRoute: Equatable, Sendable {
    case hook(event: String)
    case gemini(event: String)
    case gpt(event: String)
    case mod(event: String)
    case unauthorized
    case tooLarge
    case notFound

    static let hookPath = "/achird/hook"
    static let geminiPath = "/achird/gemini"
    static let gptPath = "/achird/gpt"
    static let modPrefix = "/achird/mod/"

    /// 헤더만으로 토큰 → 선언된 본문 크기 → 메서드/경로 순으로 판정한다. 토큰이 틀리면 경로가 맞는지도 알려 주지 않고, 본문은 읽지 않는다.
    public static func route(head: HTTPHead, token: String, maxBody: Int = 1_048_576) -> ClaudeRoute {
        guard !token.isEmpty, let sent = head.headers[ClaudeEndpoint.tokenHeader.lowercased()],
              constantTimeEqual(sent, token) else { return .unauthorized }
        if head.contentLength > maxBody { return .tooLarge }
        guard head.method == "POST" else { return .notFound }

        if head.path == hookPath {
            guard let event = head.query["event"], !event.isEmpty else { return .notFound }
            return .hook(event: event)
        }
        if head.path == geminiPath {
            guard let event = head.query["event"], !event.isEmpty else { return .notFound }
            return .gemini(event: event)
        }
        if head.path == gptPath {
            guard let event = head.query["event"], !event.isEmpty else { return .notFound }
            return .gpt(event: event)
        }
        if head.path.hasPrefix(modPrefix) {
            let event = String(head.path.dropFirst(modPrefix.count))
            return event.isEmpty || event.contains("/") ? .notFound : .mod(event: event)
        }
        return .notFound
    }

    /// 본문까지 받은 요청의 판정. 머리 판정과 같은 규칙에 실제 본문 길이를 쓴다.
    public static func route(_ r: HTTPRequest, token: String, maxBody: Int = 1_048_576) -> ClaudeRoute {
        route(head: HTTPHead(method: r.method, path: r.path, query: r.query, headers: r.headers, contentLength: r.body.count), token: token, maxBody: maxBody)
    }

    /// 길이가 다르면 false, 같으면 모든 바이트를 XOR 로 누적해 처음 어긋난 자리에서 멈추지 않는다.
    static func constantTimeEqual(_ a: String, _ b: String) -> Bool {
        let x = Array(a.utf8), y = Array(b.utf8)
        guard x.count == y.count else { return false }
        var diff: UInt8 = 0
        for i in x.indices { diff |= x[i] ^ y[i] }
        return diff == 0
    }
}
