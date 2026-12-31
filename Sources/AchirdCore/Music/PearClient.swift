import Foundation

// Adapted from TheBoredTeam/boring.notch @b7611bb boringNotch/MediaControllers/YouTube Music Controller/
//   YouTubeMusicNetworking.swift, YouTubeMusicAuthentication.swift, YouTubeMusicModels.swift (GPL-3.0):
//   `POST /auth/<client>` → `accessToken`, `Authorization: Bearer` 헤더, `/api/v1` 명령 경로(play·pause·toggle-play·
//   next·previous·seek-to `{"seconds"}`), 상태 코드 검사, 캐시 끈 짧은 타임아웃, 진행 중인 인증을 한 번만 돌리는 구조.
//   WebSocket·좋아요·볼륨·셔플은 가져오지 않았다(1초 폴링, 스펙 §6).

public enum PearError: Error, Equatable, Sendable {
    /// 연결 거부·타임아웃 등(Pear 꺼짐·api-server 꺼짐).
    case unavailable
    /// 토큰 없음 또는 401(토큰은 지웠다).
    case unauthorized
    /// 인증 요청을 Pear 에서 거절(403).
    case forbidden
    /// 인증 요청에 답이 없어 시간 초과(사용자가 승인 창을 두고 떠남). 거절처럼 다룬다.
    case approvalTimedOut
    case badResponse(Int)
}

public enum PearCommand: Equatable, Sendable {
    case play, pause, togglePlay, next, previous
    case seek(seconds: Double)

    var path: String {
        switch self {
        case .play: "play"
        case .pause: "pause"
        case .togglePlay: "toggle-play"
        case .next: "next"
        case .previous: "previous"
        case .seek: "seek-to"
        }
    }
}

/// 토큰 저장소(영속용). 값은 로그에 남기지 않는다.
public protocol TokenStore: Sendable {
    func read() -> String?
    /// nil 이면 지운다. 저장 실패는 던진다(`KeychainStore.Failure` 의 OSStatus).
    func write(_ s: String?) throws
}

public struct KeychainTokenStore: TokenStore {
    public let service = "local.achird.notch"
    public let account: String

    public init(account: String) { self.account = account }

    public func read() -> String? {
        KeychainStore.read(service: service, account: account).map { String(decoding: $0, as: UTF8.self) }
    }

    public func write(_ s: String?) throws {
        if let s {
            try KeychainStore.write(Data(s.utf8), service: service, account: account)
        } else {
            KeychainStore.delete(service: service, account: account)
        }
    }
}

/// Pear Desktop `api-server` 플러그인 클라이언트(`127.0.0.1:26538`, AUTH_AT_FIRST).
public actor PearClient {
    public static let bundleID = "com.github.th-ch.youtube-music"

    private let baseURL: URL
    private let clientID: String
    private let tokens: any TokenStore
    private let session: URLSession
    private let log: (@Sendable (_ event: String, _ fields: [String: String]) -> Void)?
    private var authorizing: Task<Void, any Error>?
    /// 이번 실행에서 쓰는 토큰. 저장소는 처음 한 번만 읽고, 저장 실패해도 이 값으로 계속 간다(승인 창 반복 방지).
    private var token: String?
    private var tokenLoaded = false

    /// `log` 에는 종류와 OSStatus 만 넘긴다(토큰 값은 넘기지 않음).
    public init(baseURL: URL = URL(string: "http://127.0.0.1:26538")!, clientID: String = "achirdNotch",
                tokens: any TokenStore, session: URLSession = .shared,
                log: (@Sendable (_ event: String, _ fields: [String: String]) -> Void)? = nil) {
        self.baseURL = baseURL
        self.clientID = clientID
        self.tokens = tokens
        self.session = session
        self.log = log
    }

    public var hasToken: Bool { currentToken() != nil }

    private func currentToken() -> String? {
        if !tokenLoaded {
            token = tokens.read()
            tokenLoaded = true
        }
        return token
    }

    private func setToken(_ new: String?) {
        token = new
        tokenLoaded = true
        do {
            try tokens.write(new)
        } catch {
            let status = (error as? KeychainStore.Failure).map { String($0.status) } ?? "unknown"
            log?("tokenStore", ["op": new == nil ? "delete" : "write", "status": status])
        }
    }

    /// 토큰을 받아 저장한다. Pear 가 승인 창을 띄우고 사용자가 누를 때까지 응답을 미루므로 타임아웃이 길다.
    /// 이미 진행 중이면 그 결과를 같이 기다린다.
    public func authorize() async throws {
        if let authorizing {
            try await authorizing.value
            return
        }
        var request = URLRequest(url: baseURL.appending(path: "auth/\(clientID)"), timeoutInterval: 120)
        request.httpMethod = "POST"
        // 토큰 저장까지 같은 태스크 안에서 끝내 동시 대기자가 저장 전에 돌아가지 않게 한다.
        let task = Task<Void, any Error> { [session] in
            let (data, status) = try await Self.load(request, session: session, onTimeout: .approvalTimedOut)
            if status == 403 { throw PearError.forbidden }
            guard status == 200 else { throw PearError.badResponse(status) }
            struct Auth: Decodable { let accessToken: String }
            guard let auth = try? JSONDecoder().decode(Auth.self, from: data) else { throw PearError.badResponse(status) }
            self.setToken(auth.accessToken)
        }
        authorizing = task
        defer { authorizing = nil }
        try await task.value
    }

    /// 지금 곡. 204(곡 없음)는 nil.
    public func song() async throws -> NowPlaying? {
        let (data, status) = try await authorized("song", method: "GET")
        if status == 204 { return nil }
        guard let song = try? JSONDecoder().decode(Song.self, from: data) else { throw PearError.badResponse(status) }
        return song.nowPlaying
    }

    public func send(_ c: PearCommand) async throws {
        var body: Data?
        if case .seek(let seconds) = c { body = try? JSONEncoder().encode(["seconds": seconds]) }
        _ = try await authorized(c.path, method: "POST", body: body)
    }

    // MARK: - 내부

    private func authorized(_ path: String, method: String, body: Data? = nil) async throws -> (Data, Int) {
        guard let token = currentToken() else { throw PearError.unauthorized }
        var request = URLRequest(url: baseURL.appending(path: "api/v1/\(path)"),
                                 cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 3)
        request.httpMethod = method
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let (data, status) = try await Self.load(request, session: session)
        switch status {
        case 200..<300: return (data, status)
        case 401:
            setToken(nil)
            throw PearError.unauthorized
        case 403: throw PearError.forbidden
        default: throw PearError.badResponse(status)
        }
    }

    /// 리디렉션은 따라가지 않는다(Authorization 헤더가 다른 호스트로 가지 않게). 3xx 는 badResponse 가 된다.
    private static func load(_ request: URLRequest, session: URLSession,
                             onTimeout: PearError = .unavailable) async throws -> (Data, Int) {
        let data: Data, response: URLResponse
        do {
            (data, response) = try await session.data(for: request, delegate: RefuseRedirects())
        } catch let error as URLError where error.code == .timedOut {
            throw onTimeout
        } catch {
            throw PearError.unavailable
        }
        guard let http = response as? HTTPURLResponse else { throw PearError.badResponse(0) }
        return (data, http.statusCode)
    }

    /// `GET /api/v1/song` 응답(필수: title, artist, songDuration, videoId).
    private struct Song: Decodable {
        let title: String
        let artist: String
        let album: String?
        let imageSrc: String?
        let isPaused: Bool?
        let songDuration: Double
        let elapsedSeconds: Double?
        let videoId: String

        var nowPlaying: NowPlaying {
            NowPlaying(source: .pear, title: title, artist: artist, album: album, isPlaying: isPaused == false,
                       elapsed: elapsedSeconds ?? 0, duration: songDuration > 0 ? songDuration : nil,
                       artworkURL: imageSrc.flatMap(URL.init(string:)), appBundleID: PearClient.bundleID, youtubeVideoID: videoId)
        }
    }
}

private final class RefuseRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? { nil }
}
