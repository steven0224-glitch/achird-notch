import Foundation

/// 노치 안에 띄우는 AI 회사의 채팅 웹 화면. 어떤 주소를 안에서 열고 무엇을 기본 브라우저로 보낼지 정한다.
public struct ChatSite: Equatable, Sendable {
    public enum Route: Equatable, Sendable { case inside, browser, block }

    public let home: URL
    let hosts: Set<String>

    public init(_ ai: WidgetID) {
        switch ai {
        case .gpt: (home, hosts) = (URL(string: "https://chatgpt.com/")!, ["chatgpt.com", "auth.openai.com"])
        case .gemini: (home, hosts) = (URL(string: "https://gemini.google.com/app")!, ["gemini.google.com", "consent.google.com"])
        default: (home, hosts) = (URL(string: "https://claude.ai/new")!, ["claude.ai"])
        }
    }

    /// 창 전체를 옮기는 이동의 행선지. 채팅과 로그인 주소만 안에서 열고, 웹 주소가 아니면(앱을 여는 주소 등) 막는다.
    public func route(_ url: URL) -> Route {
        guard let scheme = url.scheme?.lowercased() else { return .block }
        guard scheme == "https", let host = url.host()?.lowercased() else { return scheme == "http" ? .browser : .block }
        return hosts.contains { host == $0 || host.hasSuffix("." + $0) } || Self.signIn.contains(host) ? .inside : .browser
    }

    public static func isSignIn(_ url: URL) -> Bool { url.scheme == "https" && url.host().map { signIn.contains($0.lowercased()) } == true }

    /// 세 회사가 로그인에 쓰는 곳. 뒤를 바꾼 가짜 주소가 섞이지 않게 정확히 같은 이름만 받는다.
    private static let signIn: Set<String> = [
        "accounts.google.com", "accounts.google.co.kr", "accounts.youtube.com", "appleid.apple.com", "login.microsoftonline.com", "login.live.com",
    ]
}
