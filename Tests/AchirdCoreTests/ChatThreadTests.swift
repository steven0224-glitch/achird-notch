import XCTest
@testable import AchirdCore

final class ChatThreadTests: XCTestCase {
    func testLinksOpenOnlyKnownIDs() {
        let id = "0199a213-81c0-7800-8aa1-bbab2a035a53"
        XCTAssertEqual(ChatThread.link(.gpt, id: id)?.absoluteString, "https://chatgpt.com/c/\(id)")
        XCTAssertEqual(ChatThread.link(.gemini, id: "c_0123456789abcdef")?.absoluteString, "googlegemini://conversation/c_0123456789abcdef")
        for (ai, bad) in [(WidgetID.gpt, "../settings"), (.gpt, "c_0123456789abcdef"), (.gemini, id), (.gemini, "c_x/../y"), (.claude, id)] {
            XCTAssertNil(ChatThread.link(ai, id: bad), bad)
        }
    }

    func testBlankTitleCountsAsMissing() {
        XCTAssertNil(ChatThread(id: "1", title: " \n", updated: .now).title)
        XCTAssertEqual(ChatThread(id: "1", title: " 여행 ", updated: .now).title, "여행")
        XCTAssertEqual(ChatThread(id: "1", title: "첫 줄\n  둘째\t줄", updated: .now).title, "첫 줄 둘째 줄")
    }

    func testWhenGetsCoarserWithAge() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Seoul")!
        let now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 31, hour: 0, minute: 10))!
        func text(_ hours: Double) -> String { ChatThread.when(now - hours * 3600, now: now, calendar: calendar) }
        XCTAssertTrue(text(1).hasPrefix("어제") || text(1).hasPrefix("Yesterday"), "자정을 넘기면 한 시간 전도 어제다")
        XCTAssertTrue(text(72).hasPrefix(calendar.weekdaySymbols[calendar.component(.weekday, from: now - 72 * 3600) - 1]))
        XCTAssertFalse(text(24 * 10).contains(":"))
    }

    func testHomeTabKeepsOneChoiceAndSurvivesSave() throws {
        var s = AppSettings()
        XCTAssertEqual(s[home: .gpt], .work)
        s[home: .gpt] = .web
        s[home: .gpt] = .threads
        s[home: .claude] = .web
        XCTAssertTrue(s.chatAgents == [.claude] && s.threadAgents == [.gpt])
        s = AppSettings.decodeMerged(try JSONEncoder().encode(s))
        XCTAssertEqual([s[home: .gpt], s[home: .claude], s[home: .gemini]], [.threads, .web, .work])
        s[home: .claude] = .work
        XCTAssertEqual(s.chatAgents, [])
    }

    func testCodingToolsAndChatsHaveDifferentNames() {
        XCTAssertEqual(AgentBrand.allCases.map(\.name), ["Antigravity", "Codex"])
        XCTAssertEqual([WidgetID.claude, .gemini, .gpt].map(\.chatName), ["Claude", "Gemini", "ChatGPT"])
    }
}

final class MusicAppsTests: XCTestCase {
    func testMutedAppsAreHidden() throws {
        XCTAssertTrue(MusicApps.allows("com.spotify.client", muted: []))
        XCTAssertFalse(MusicApps.allows("com.spotify.client", muted: ["com.spotify.client"]))
        XCTAssertTrue(MusicApps.allows("com.apple.Music", muted: ["com.spotify.client", MusicApps.other]))
        // 목록에 없는 앱과 이름을 모르는 출처는 "그 밖의 앱".
        XCTAssertFalse(MusicApps.allows("com.google.Chrome", muted: [MusicApps.other]))
        XCTAssertFalse(MusicApps.allows(nil, muted: [MusicApps.other]))
        XCTAssertTrue(MusicApps.allows(PearClient.bundleID, muted: [MusicApps.other]), "Pear 는 따로 끈다")
        var s = AppSettings()
        s.mutedMusicApps = ["com.spotify.client"]
        XCTAssertEqual(AppSettings.decodeMerged(try JSONEncoder().encode(s)).mutedMusicApps, ["com.spotify.client"])
    }

    func testKnownAppsAreUnique() {
        XCTAssertEqual(Set(MusicApps.known.map(\.id)).count, MusicApps.known.count)
        XCTAssertFalse(MusicApps.musicIDs.contains("org.videolan.vlc"))
    }
}
