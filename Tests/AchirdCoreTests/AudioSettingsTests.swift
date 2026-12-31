import XCTest
@testable import AchirdCore

final class AudioSettingsTests: XCTestCase {
    private func roundTrip(_ s: AppSettings) throws -> AppSettings {
        AppSettings.decodeMerged(try JSONEncoder().encode(s))
    }

    func testAudioDefaults() {
        let s = AppSettings()
        XCTAssertFalse(s.audioEnabled)
        XCTAssertEqual(s.appVolumes, [:])
        XCTAssertEqual(s.mutedApps, [])
        XCTAssertEqual(s.eqByDevice, [:])
        XCTAssertEqual(s.spatialMode, .off)

        let e = s.eightD
        XCTAssertEqual(e.rotationSpeed, 0.10)
        XCTAssertEqual(e.depth, 0.88)
        XCTAssertEqual(e.distance, 0.18)
        XCTAssertEqual(e.elevationMotion, 0.85)
        XCTAssertEqual(e.frontBackMotion, 0.92)
        XCTAssertEqual(e.roomSize, 0.78)
        XCTAssertEqual(e.roomSpread, 0.85)
        XCTAssertEqual(e.bassBoost, 0.0)
        XCTAssertEqual(e.intensity, 0.9)
        XCTAssertEqual(e.centerFocus, 0.35)

        let r = s.surround
        XCTAssertEqual(r.width, 1.7)
        XCTAssertEqual(r.crossfeed, 0.12)
        XCTAssertEqual(r.ambience, 0.4)
        XCTAssertEqual(r.depth, 0.55)
        XCTAssertEqual(r.centerFocus, 0.45)

        XCTAssertEqual(SpatialMode.allCases.map(\.title), ["끔", "가상 서라운드", "8D"])
    }

    func testVolumeSnapsNear100AndClamps() {
        XCTAssertEqual(AudioVolume.snapped(1.004), 1)
        XCTAssertEqual(AudioVolume.snapped(0.994), 0.994)
        XCTAssertEqual(AudioVolume.snapped(2.5), 2)
        XCTAssertEqual(AudioVolume.snapped(-1), 0)
    }

    func testSettingsRowsKeepTheHeldApp() {
        XCTAssertEqual(AudioVolume.settingsRows(adjusted: ["a", "c"], holding: nil), ["a", "c"])
        XCTAssertEqual(AudioVolume.settingsRows(adjusted: ["a", "c"], holding: "c"), ["a", "c"])
        XCTAssertEqual(AudioVolume.settingsRows(adjusted: ["a", "c"], holding: "b"), ["a", "b", "c"])
        XCTAssertEqual(AudioVolume.settingsRows(adjusted: [], holding: "b"), ["b"])
    }

    func testSetAppVolumeOneRemovesEntry() {
        var s = AppSettings()
        s.setAppVolume(0.5, for: "a")
        XCTAssertEqual(s.appVolumes["a"], 0.5)
        XCTAssertEqual(s.appVolume("a"), 0.5)
        s.setAppVolume(1.003, for: "a")
        XCTAssertNil(s.appVolumes["a"])
        XCTAssertEqual(s.appVolume("a"), 1)
    }

    func testDecodeClampsOutOfRange() throws {
        var s = AppSettings()
        s.appVolumes = ["a": 5, "b": 1.0]
        var eq = DeviceEQ()
        eq.gains = [40, 0, 0, 0, 0, 0, 0, 0, 0, 0]
        s.eqByDevice = ["d": eq]
        s.eightD.rotationSpeed = 3
        s.eightD.bassBoost = 0.5
        s.eightD.depth = 4
        s.surround.width = 0
        s.surround.ambience = -2

        let d = try roundTrip(s)
        XCTAssertEqual(d.appVolumes, ["a": 2.0])
        let gains = try XCTUnwrap(d.eqByDevice["d"]).gains
        XCTAssertEqual(gains.count, 31)
        XCTAssertEqual(gains.first, 15)
        XCTAssertEqual(d.eightD.rotationSpeed, 0.5)
        XCTAssertEqual(d.eightD.bassBoost, 0)
        XCTAssertEqual(d.eightD.depth, 1)
        XCTAssertEqual(d.surround.width, 1.0)
        XCTAssertEqual(d.surround.ambience, 0)
    }

    func testUndecodableEQEntryIsDropped() throws {
        let s = AppSettings.decodeMerged(Data(#"{"eqByDevice":{"x":7,"y":{"enabled":true}}}"#.utf8))
        XCTAssertEqual(Array(s.eqByDevice.keys), ["y"])
        let y = try XCTUnwrap(s.eqByDevice["y"])
        XCTAssertTrue(y.enabled)
        XCTAssertEqual(y.preset, .flat)
        XCTAssertEqual(y.gains, AudioEQ.flat)
    }

    /// 새 버전이 쓴 모르는 프리셋은 항목을 버리지 않고 `custom` 으로 읽어 게인을 지킨다. 깨진 칸 하나는 그 칸만 기본값.
    func testUnknownPresetKeepsEntryAndGains() throws {
        let gains = (0..<31).map { $0 == 3 ? "4.5" : "0" }.joined(separator: ",")
        let json = #"{"eqByDevice":{"d":{"enabled":true,"preset":"future","gains":["# + gains + #"]},"#
            + #""e":{"enabled":"yes","preset":"rock","gains":[1]}}}"#
        let s = AppSettings.decodeMerged(Data(json.utf8))
        let d = try XCTUnwrap(s.eqByDevice["d"])
        XCTAssertTrue(d.enabled)
        XCTAssertEqual(d.preset, .custom)
        XCTAssertEqual(d.gains[3], 4.5)
        XCTAssertEqual(d.gains.filter { $0 != 0 }, [4.5])
        let e = try XCTUnwrap(s.eqByDevice["e"])
        XCTAssertFalse(e.enabled)
        XCTAssertEqual(e.preset, .rock)
    }

    func testMutedAppsSkipsBadElements() {
        let s = AppSettings.decodeMerged(Data(#"{"mutedApps":["a",1,"b"]}"#.utf8))
        XCTAssertEqual(s.mutedApps, ["a", "b"])
    }

    func testAudioRoundTrip() throws {
        var s = AppSettings()
        s.enableAudio()
        s.setAppVolume(1.5, for: "com.a")
        s.mutedApps = ["com.b"]
        var eq = DeviceEQ()
        eq.enabled = true
        eq.choose(.rock)
        s.eqByDevice = ["uid": eq]
        s.spatialMode = .eightD
        s.eightD.rotationSpeed = 0.3
        s.surround.width = 2.0
        XCTAssertEqual(try roundTrip(s), s)
    }

    func testChoosingPresetSetsGains() {
        var eq = DeviceEQ()
        eq.choose(.bassBoost)
        XCTAssertEqual(eq.preset, .bassBoost)
        XCTAssertEqual(eq.gains, EQPreset.bassBoost.gains)
        eq.choose(.custom)
        XCTAssertEqual(eq.preset, .custom)
        XCTAssertEqual(eq.gains, EQPreset.bassBoost.gains)
    }

    func testMovingAGainMakesPresetCustom() {
        var eq = DeviceEQ()
        eq.choose(.rock)
        eq.setGain(20, band: 3)
        XCTAssertEqual(eq.preset, .custom)
        XCTAssertEqual(eq.gains[3], 15)
        eq.setGain(-3, band: 0)
        XCTAssertEqual(eq.gains[0], -3)
        let before = eq.gains
        eq.setGain(5, band: 31)
        XCTAssertEqual(eq.gains, before)
    }

    func testEQIsEffectiveOnlyWithNonZeroGain() {
        var eq = DeviceEQ()
        XCTAssertFalse(eq.isEffective)
        eq.enabled = true
        XCTAssertFalse(eq.isEffective)
        eq.setGain(2, band: 10)
        XCTAssertTrue(eq.isEffective)
        eq.enabled = false
        XCTAssertFalse(eq.isEffective)
    }

    func testEQForUnknownDeviceIsDefault() {
        XCTAssertEqual(AppSettings().eq(forDevice: "none"), DeviceEQ())
    }

    func testRetiredAudioWidgetMigratesWithoutChangingMixOrOtherWidgets() {
        let old = #"{"enabledWidgets":["music","audio"],"knownWidgets":["music","battery","shelf","clipboard","weather","system","storage","audio","claude"],"#
            + #""widgetOrder":["storage","audio","music"],"appVolumes":{"app":1.4},"mutedApps":["other"]}"#
        var s = AppSettings.decodeMerged(Data(old.utf8))
        XCTAssertEqual(s.enabledWidgets, [.music, .gemini, .gpt])
        XCTAssertEqual(Array(s.widgetOrder.prefix(2)), [.storage, .music])
        XCTAssertEqual(s.appVolume("app"), 1.4)
        XCTAssertEqual(s.mutedApps, ["other"])
        XCTAssertFalse(s.audioEnabled)
        s.enableAudio()
        XCTAssertTrue(s.audioEnabled)
        XCTAssertEqual(s.enabledWidgets, [.music, .gemini, .gpt])
    }

    func testAdjustedAppsUnionsVolumesAndMutes() {
        var s = AppSettings()
        s.setAppVolume(0.5, for: "c")
        s.setAppVolume(1.2, for: "a")
        s.mutedApps = ["b", "a"]
        XCTAssertEqual(s.adjustedApps, ["a", "b", "c"])
    }
}
