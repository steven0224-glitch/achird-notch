import XCTest
@testable import AchirdCore

final class ChatSiteTests: XCTestCase {
    func testChatAndSignInPagesOpenInside() {
        for (ai, url) in [(WidgetID.gpt, "https://chatgpt.com/c/1"), (.gpt, "https://auth.openai.com/log-in"), (.claude, "https://claude.ai/login"),
                          (.gemini, "https://gemini.google.com/app/1"), (.gemini, "https://accounts.google.com/signin"), (.claude, "https://appleid.apple.com/auth")] {
            XCTAssertEqual(ChatSite(ai).route(URL(string: url)!), .inside, url)
        }
        for ai in WidgetID.agents { XCTAssertEqual(ChatSite(ai).route(ChatSite(ai).home), .inside) }
    }

    func testOtherPagesGoToTheBrowserAndAppLinksAreBlocked() {
        let site = ChatSite(.gpt)
        for url in ["https://example.com/", "http://chatgpt.com/", "https://chatgpt.com.example.com/", "https://notchatgpt.com/",
                    "https://accounts.google.com.example.com/", "https://claude.ai/new"] {
            XCTAssertEqual(site.route(URL(string: url)!), .browser, url)
        }
        for url in ["codex://threads/1", "file:///etc/hosts", "javascript:alert(1)", "data:text/html,a"] {
            XCTAssertEqual(site.route(URL(string: url)!), .block, url)
        }
        XCTAssertTrue(ChatSite.isSignIn(URL(string: "https://accounts.google.com/o/oauth2")!))
        XCTAssertFalse(ChatSite.isSignIn(URL(string: "https://google.com/")!))
    }

    func testChatIsOffByDefaultAndSurvivesSave() throws {
        XCTAssertEqual(AppSettings.decodeMerged(Data("{}".utf8)).chatAgents, [])
        var s = AppSettings()
        s.chatAgents = [.gpt, .claude]
        XCTAssertEqual(AppSettings.decodeMerged(try JSONEncoder().encode(s)).chatAgents, [.gpt, .claude])
        XCTAssertEqual(AppSettings.decodeMerged(Data(#"{"chatAgents":"all","menuBarIconVisible":false}"#.utf8)).menuBarIconVisible, false)
    }

    func testTypingInChatKeepsTheNotchOpenAndComesBackAfterADrop() {
        var m = NotchMachine(state: .expanded(page: 2))
        _ = m.handle(.holdBegan(.chat))
        XCTAssertEqual(m.handle(.pointerExited), [])
        _ = m.handle(.collapseDelayElapsed)
        XCTAssertEqual(m.state, .expanded(page: 2))
        _ = m.handle(.fileDragEntered)
        _ = m.handle(.fileDropped)
        XCTAssertEqual(m.state, .expanded(page: 2))
        _ = m.handle(.escapePressed)
        XCTAssertFalse(m.state.isExpanded)
    }
}
