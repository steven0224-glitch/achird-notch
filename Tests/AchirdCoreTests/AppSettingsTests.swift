import XCTest
@testable import AchirdCore

final class AppSettingsTests: XCTestCase {
    func testHiddenBubblesSurviveRestart() throws {
        var s = AppSettings()
        s.hiddenBubbles = [.claude: .distantFuture, .timer: Date(timeIntervalSinceReferenceDate: 100)]
        XCTAssertEqual(try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(s)).hiddenBubbles, s.hiddenBubbles)
        XCTAssertEqual(try JSONDecoder().decode(AppSettings.self, from: Data("{}".utf8)).hiddenBubbles, [:])
    }

    func testDefaults() {
        let s = AppSettings()
        XCTAssertEqual(s.expandTrigger, .hover)
        XCTAssertEqual(s.clipboardMaxItems, 200)
        XCTAssertEqual(s.activityPriority.first, .fileDrag)
        XCTAssertEqual(s.musicSourceOrder, [.pear, .nowPlaying])
        XCTAssertFalse(s.enabledActivities.contains(.tempAlert))
        XCTAssertEqual(s.pickerHotkey, Hotkey(keyCode: 9, modifiers: 0x1800))
        XCTAssertEqual(s.ocrHotkey, Hotkey(keyCode: 31, modifiers: 0x1800))
        XCTAssertEqual(s.clipboardIgnoredBundleIDs.count, 10)
        XCTAssertTrue(s.hapticsEnabled)
        XCTAssertFalse(s.hideFromCapture)
    }

    func testMergeAddsMissingWidgets() {
        let s = AppSettings.decodeMerged(Data(#"{"widgetOrder":["weather","music"]}"#.utf8))
        XCTAssertEqual(Array(s.widgetOrder.prefix(2)), [.weather, .music])
        XCTAssertEqual(s.widgetOrder.count, WidgetID.allCases.count)
        XCTAssertEqual(Set(s.widgetOrder), Set(WidgetID.allCases))
    }

    func testMergeDropsUnknownWidget() {
        let s = AppSettings.decodeMerged(Data(#"{"widgetOrder":["music","finance"]}"#.utf8))
        XCTAssertEqual(s.widgetOrder.first, .music)
        XCTAssertEqual(s.widgetOrder.count, WidgetID.allCases.count)
        XCTAssertEqual(Set(s.widgetOrder), Set(WidgetID.allCases))
    }

    func testMergeDropsDuplicates() {
        let s = AppSettings.decodeMerged(Data(#"{"widgetOrder":["music","music","weather"]}"#.utf8))
        XCTAssertEqual(Array(s.widgetOrder.prefix(2)), [.music, .weather])
        XCTAssertEqual(s.widgetOrder.count, WidgetID.allCases.count)
    }

    func testMigratesOnlyTheCompleteLegacyDefaultAndPreservesDisabledWidgets() throws {
        let previous = ["music", "battery", "shelf", "clipboard", "weather", "system", "storage", "audio", "claude"]
        func decode(_ order: [String]) throws -> AppSettings {
            let data = try JSONEncoder().encode(["widgetOrder": order, "knownWidgets": previous, "enabledWidgets": ["shelf"]])
            return AppSettings.decodeMerged(data)
        }
        let migrated = try decode(previous)
        XCTAssertEqual(migrated.widgetOrder, WidgetID.defaultOrder)
        XCTAssertEqual(migrated.enabledWidgets, [.shelf, .gemini, .gpt])

        var custom = previous
        custom.swapAt(0, 1)
        XCTAssertEqual(try decode(custom).widgetOrder.map(\.rawValue), custom.filter { $0 != "audio" } + ["gemini", "gpt"])
        XCTAssertEqual(try decode(Array(previous.dropLast())).widgetOrder.map(\.rawValue), previous.filter { $0 != "audio" } + ["gemini", "gpt"])
        XCTAssertEqual(try decode(previous + ["unknown"]).widgetOrder.map(\.rawValue), previous.filter { $0 != "audio" } + ["gemini", "gpt"])

        var chosen = migrated
        chosen.widgetOrder = previous.compactMap(WidgetID.init(rawValue:)) + [.gemini, .gpt]
        XCTAssertEqual(AppSettings.decodeMerged(try JSONEncoder().encode(chosen)).widgetOrder, chosen.widgetOrder)
    }

    func testMissingKeysUseDefaultsAndKnownKeysSurvive() {
        let s = AppSettings.decodeMerged(Data(#"{"clipboardMaxItems":50,"expandTrigger":"click"}"#.utf8))
        XCTAssertEqual(s.clipboardMaxItems, 50)
        XCTAssertEqual(s.expandTrigger, .click)
        XCTAssertEqual(s.hoverDelay, 0.15)
        XCTAssertEqual(s.widgetOrder, WidgetID.defaultOrder)
    }

    func testCorruptDataFallsBackToDefaults() {
        XCTAssertEqual(AppSettings.decodeMerged(Data("garbage".utf8)), AppSettings())
        XCTAssertEqual(AppSettings.decodeMerged(nil), AppSettings())
    }

    func testEncodeDecodeRoundTrip() throws {
        var s = AppSettings()
        s.weatherCity = City(name: "Seoul", latitude: 37.5, longitude: 127.0)
        s.clipboardAutoClearMinutes = 5
        s.snippets = [Snippet(id: UUID(), trigger: ";a", text: "alpha")]
        s.enabledWidgets = [.music, .clipboard]
        let data = try JSONEncoder().encode(s)
        XCTAssertEqual(AppSettings.decodeMerged(data), s)
    }

    func testSnippetsAreActiveOnlyWhenEnabledWithAtLeastOne() {
        var s = AppSettings()
        s.snippetsEnabled = true
        XCTAssertFalse(s.snippetsActive)
        s.snippets = [Snippet(trigger: ";a", text: "alpha")]
        XCTAssertTrue(s.snippetsActive)
        s.snippetsEnabled = false
        XCTAssertFalse(s.snippetsActive)
    }

    func testNotchFeedbackKeysDefaultWhenMissingAndRoundTrip() throws {
        // Task 25 이전 설정 파일(새 키 없음)은 기본값: 햅틱 켬, 캡처 숨김 끔.
        let old = AppSettings.decodeMerged(Data(#"{"expandTrigger":"click","clipboardMaxItems":50}"#.utf8))
        XCTAssertTrue(old.hapticsEnabled)
        XCTAssertFalse(old.hideFromCapture)
        XCTAssertFalse(old.presentationMode)
        XCTAssertEqual(old.expandTrigger, .click)
        // 잘못된 값은 그 키만 기본값.
        let bad = AppSettings.decodeMerged(Data(#"{"hapticsEnabled":"yes","hideFromCapture":true}"#.utf8))
        XCTAssertTrue(bad.hapticsEnabled)
        XCTAssertTrue(bad.hideFromCapture)
        var s = AppSettings()
        s.hapticsEnabled = false
        s.hideFromCapture = true
        s.presentationMode = true
        XCTAssertEqual(AppSettings.decodeMerged(try JSONEncoder().encode(s)), s)
    }

    func testMenuBarIconShowsByDefaultAndHidingSurvivesSave() throws {
        XCTAssertTrue(AppSettings.decodeMerged(Data("{}".utf8)).reopensLastPage)
        XCTAssertTrue(AppSettings.decodeMerged(Data("{}".utf8)).menuBarIconVisible)
        var s = AppSettings()
        s.menuBarIconVisible = false
        s.reopensLastPage = false
        XCTAssertFalse(AppSettings.decodeMerged(try JSONEncoder().encode(s)).reopensLastPage)
        XCTAssertFalse(AppSettings.decodeMerged(try JSONEncoder().encode(s)).menuBarIconVisible)
    }

    /// Task 30 이전 설정 파일에는 선반 보관 기간 키가 없다 → 끔(nil). 잘못된 값도 끔.
    func testShelfRetentionDefaultsOffAndRoundTrips() throws {
        XCTAssertNil(AppSettings().shelfRetentionHours)
        XCTAssertNil(AppSettings.decodeMerged(Data(#"{"shelfKeepCopies":true}"#.utf8)).shelfRetentionHours)
        XCTAssertNil(AppSettings.decodeMerged(Data(#"{"shelfRetentionHours":"day"}"#.utf8)).shelfRetentionHours)
        XCTAssertEqual(AppSettings.decodeMerged(Data(#"{"shelfRetentionHours":24}"#.utf8)).shelfRetentionHours, 24)
        var s = AppSettings()
        s.shelfRetentionHours = 168
        XCTAssertEqual(AppSettings.decodeMerged(try JSONEncoder().encode(s)), s)
    }

    /// 바탕 재질을 모르던 설정 파일과 잘못된 값은 유리.
    func testNotchMaterialDefaultsToGlassAndRoundTrips() throws {
        XCTAssertEqual(AppSettings().notchMaterial, .glass)
        XCTAssertEqual(AppSettings.decodeMerged(Data(#"{"expandTrigger":"click"}"#.utf8)).notchMaterial, .glass)
        XCTAssertEqual(AppSettings.decodeMerged(Data(#"{"notchMaterial":"wood"}"#.utf8)).notchMaterial, .glass)
        var s = AppSettings()
        s.notchMaterial = .black
        XCTAssertEqual(AppSettings.decodeMerged(try JSONEncoder().encode(s)), s)
    }

    /// Task 27 이전 설정 파일에는 글로우 키가 없다 → 켬. 잘못된 값도 켬.
    func testMusicArtworkGlowDefaultsOnAndRoundTrips() throws {
        XCTAssertTrue(AppSettings().musicArtworkGlow)
        XCTAssertTrue(AppSettings.decodeMerged(Data(#"{"expandTrigger":"click"}"#.utf8)).musicArtworkGlow)
        XCTAssertTrue(AppSettings.decodeMerged(Data(#"{"musicArtworkGlow":"no"}"#.utf8)).musicArtworkGlow)
        XCTAssertFalse(AppSettings.decodeMerged(Data(#"{"musicArtworkGlow":false}"#.utf8)).musicArtworkGlow)
        var s = AppSettings()
        s.musicArtworkGlow = false
        XCTAssertEqual(AppSettings.decodeMerged(try JSONEncoder().encode(s)), s)
    }

    func testMusicLyricsDefaultOnAndRememberOptOut() throws {
        XCTAssertTrue(AppSettings.decodeMerged(Data(#"{"musicArtworkGlow":false}"#.utf8)).musicLyricsEnabled)
        var s = AppSettings()
        s.musicLyricsEnabled = false
        XCTAssertEqual(AppSettings.decodeMerged(try JSONEncoder().encode(s)), s)
    }

    /// 저장할 때 몰랐던 종류(`knownActivities` 에 없음)는 기본 켬이면 켜지고, 순위는 기본 순위의 바로 뒤 종류 앞에 들어간다.
    func testActivityKindUnknownWhenSavedIsMergedDefaultOn() {
        let s = AppSettings.decodeMerged(Data(#"""
            {"knownActivities":["fileDrag","taskProgress","batteryLow","tempAlert","musicPeek","music"],
             "enabledActivities":["music"],"activityPriority":["music","fileDrag","batteryLow"]}
            """#.utf8))
        XCTAssertEqual(s.enabledActivities, [.music, .power, .camera, .microphone, .caffeine, .claude, .gemini, .gpt, .timer, .earphone])
        // 기본 순위에서 power 뒤는 music → music 앞. 뒤따르는 종류가 없는 Task 28 종류는 끝, Claude·Gemini 는 카메라 앞.
        XCTAssertEqual(s.activityPriority, [.power, .earphone, .music, .fileDrag, .batteryLow, .claude, .gemini, .gpt, .camera, .microphone, .caffeine, .timer])
        XCTAssertFalse(s.enabledActivities.contains(.musicPeek)) // 알던 종류라 병합하지 않는다.
        XCTAssertEqual(s.knownActivities, Set(ActivityKind.allCases))
    }

    /// Task 27 이전 설정 파일(`knownActivities` 없음)에는 곡 변경 띠가 켜진 채 음악 바로 위 순위로 들어간다.
    func testSettingsFromBeforeMusicPeekGetItOnAboveMusic() {
        let s = AppSettings.decodeMerged(Data(#"""
            {"enabledActivities":["music","power","fileDrag"],"activityPriority":["fileDrag","music","power"]}
            """#.utf8))
        XCTAssertEqual(s.enabledActivities, [.music, .power, .fileDrag, .musicPeek, .camera, .microphone, .caffeine, .claude, .gemini, .gpt, .timer, .earphone])
        XCTAssertEqual(s.activityPriority, [.fileDrag, .earphone, .musicPeek, .music, .power, .claude, .gemini, .gpt, .camera, .microphone, .caffeine, .timer])
        // 그 뒤에 끈 것은 다음 실행에서도 꺼져 있다.
        var off = s
        off.enabledActivities.remove(.musicPeek)
        XCTAssertEqual(AppSettings.decodeMerged(try? JSONEncoder().encode(off)), off)
    }

    /// 음악 위젯·음악 날개를 모두 끈 예전 설정에는 곡 변경 띠를 켜지 않는다(꺼 둔 음악 폴링이 다시 돌지 않게). 순위에는 들어간다.
    func testSettingsFromBeforeMusicPeekWithMusicOffKeepMusicPeekOff() {
        let s = AppSettings.decodeMerged(Data(#"""
            {"enabledWidgets":["battery","shelf"],"enabledActivities":["power","fileDrag"],
             "activityPriority":["fileDrag","music","power"]}
            """#.utf8))
        XCTAssertFalse(s.enabledActivities.contains(.musicPeek))
        XCTAssertEqual(s.activityPriority, [.fileDrag, .earphone, .musicPeek, .music, .power, .claude, .gemini, .gpt, .camera, .microphone, .caffeine, .timer])
        XCTAssertEqual(s.knownActivities, Set(ActivityKind.allCases))
    }

    /// 알던 종류를 사용자가 껐으면 그대로 꺼져 있고 순위도 그대로다.
    func testActivityKindKnownWhenSavedKeepsUserChoice() throws {
        var saved = AppSettings()
        saved.enabledActivities = [.music]
        saved.activityPriority = [.music, .power]
        let s = AppSettings.decodeMerged(try JSONEncoder().encode(saved))
        XCTAssertEqual(s.enabledActivities, [.music])
        XCTAssertEqual(s.activityPriority, [.music, .power])
        XCTAssertEqual(s, saved)
    }

    /// 뒤따르는 종류가 저장된 순위에 하나도 없으면 끝에 붙는다. 기본 꺼짐 종류(tempAlert)는 순위에만 들어가고 켜지지 않는다.
    func testActivityKindMergeAppendsWithoutSuccessorAndKeepsDefaultOff() {
        let s = AppSettings.decodeMerged(Data(#"""
            {"knownActivities":["fileDrag","taskProgress","batteryLow","power","musicPeek"],
             "enabledActivities":["fileDrag"],"activityPriority":["fileDrag"]}
            """#.utf8))
        XCTAssertFalse(s.enabledActivities.contains(.tempAlert))
        XCTAssertTrue(s.enabledActivities.contains(.music))
        XCTAssertEqual(s.activityPriority, [.fileDrag, .tempAlert, .earphone, .music, .claude, .gemini, .gpt, .camera, .microphone, .caffeine, .timer])
    }

    /// Task 27 설정 파일(카메라·마이크·잠자기 방지를 모름)에는 셋이 켜진 채 저장된 순위 끝에 카메라 → 마이크 → 잠자기 방지로 들어간다
    /// (2단계 Claude 거품은 그 앞).
    /// 사용자가 바꿔 둔 순위와 끈 종류는 그대로다.
    func testSettingsFromTask27GetCameraMicrophoneCaffeineOnAtTheEnd() {
        let s = AppSettings.decodeMerged(Data(#"""
            {"knownActivities":["fileDrag","taskProgress","batteryLow","tempAlert","power","musicPeek","music"],
             "enabledActivities":["music","fileDrag"],"activityPriority":["music","fileDrag","power"]}
            """#.utf8))
        XCTAssertEqual(s.enabledActivities, [.music, .fileDrag, .camera, .microphone, .caffeine, .claude, .gemini, .gpt, .timer, .earphone])
        XCTAssertEqual(s.activityPriority, [.earphone, .music, .fileDrag, .power, .claude, .gemini, .gpt, .camera, .microphone, .caffeine, .timer])
        XCTAssertEqual(s.knownActivities, Set(ActivityKind.allCases))
    }

    /// 2단계 이전 설정 파일(`knownWidgets` 없음)은 Claude 페이지를 몰랐다 → 켜진 채 순서 끝에 들어간다. 꺼 둔 다른 위젯은 그대로.
    func testOldSettingsGainClaudeWidgetEnabled() {
        let s = AppSettings.decodeMerged(Data(#"{"enabledWidgets":["music","battery"],"widgetOrder":["battery","music"]}"#.utf8))
        XCTAssertEqual(s.enabledWidgets, [.music, .battery, .claude, .gemini, .gpt])
        XCTAssertEqual(Array(s.widgetOrder.suffix(3)), [.claude, .gemini, .gpt])
        XCTAssertEqual(s.knownWidgets, Set(WidgetID.allCases))
        // `knownWidgets` 에 없으면 같은 병합.
        let listed = AppSettings.decodeMerged(Data(#"""
            {"enabledWidgets":["shelf"],"knownWidgets":["music","battery","shelf","clipboard","weather","system","storage"]}
            """#.utf8))
        XCTAssertEqual(listed.enabledWidgets, [.shelf, .claude, .gemini, .gpt])
    }

    /// 사용자가 끈 Claude 페이지(`knownWidgets` 에 있고 `enabledWidgets` 에 없음)는 다시 켜지지 않는다.
    func testUserDisabledClaudeStaysDisabled() throws {
        var saved = AppSettings()
        saved.enabledWidgets.remove(.claude)
        let s = AppSettings.decodeMerged(try JSONEncoder().encode(saved))
        XCTAssertFalse(s.enabledWidgets.contains(.claude))
        XCTAssertEqual(s, saved)
    }

    /// Claude 연동 설정은 셋 다 기본 켬. 키가 없는 예전 파일·잘못된 값도 켬, 끈 값은 남는다.
    func testNewSettingsDefaults() throws {
        let d = AppSettings()
        XCTAssertTrue(d.claudeEnabled)
        XCTAssertTrue(d.claudeAutoExpand)
        XCTAssertTrue(d.claudeDoneNotice)
        XCTAssertTrue(d.enabledWidgets.contains(.claude))
        XCTAssertTrue(d.enabledActivities.contains(.claude))
        let old = AppSettings.decodeMerged(Data(#"{"expandTrigger":"click","claudeAutoExpand":"no"}"#.utf8))
        XCTAssertTrue(old.claudeEnabled)
        XCTAssertTrue(old.claudeAutoExpand)
        XCTAssertTrue(old.claudeDoneNotice)
        var s = AppSettings()
        s.claudeEnabled = false
        s.claudeAutoExpand = false
        s.claudeDoneNotice = false
        XCTAssertEqual(AppSettings.decodeMerged(try JSONEncoder().encode(s)), s)
    }

    @MainActor
    func testStoreRoundTrip() throws {
        let defaults = try makeTestDefaults("settings")

        let store = SettingsStore(defaults: defaults)
        store.settings.clipboardMaxItems = 77
        store.settings.expandTrigger = .click

        let reloaded = SettingsStore(defaults: defaults)
        XCTAssertEqual(reloaded.settings.clipboardMaxItems, 77)
        XCTAssertEqual(reloaded.settings.expandTrigger, .click)
        XCTAssertEqual(reloaded.settings, store.settings)
    }
}
