import XCTest
@testable import AchirdCore

final class AudioPlannerTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_000_000)
    private let builtIn = OutputDevice(id: "builtin", deviceID: 10, name: "MacBook 스피커", transport: .builtIn,
                                       isDefault: true, sampleRate: 48_000)

    private func app(_ id: String, objects: [UInt32] = [1], sounding: Bool = true,
                     devices: [String] = []) -> AudioApp {
        AudioApp(id: id, name: id, processes: objects.map {
            AudioProcessRecord(objectID: $0, pid: Int32($0), bundleID: id, isRunningOutput: sounding, deviceUIDs: devices)
        })
    }

    private func enabled(_ edit: (inout AppSettings) -> Void = { _ in }) -> AppSettings {
        var s = AppSettings()
        s.audioEnabled = true
        edit(&s)
        return s
    }

    private func plan(_ apps: [AudioApp], _ settings: AppSettings, output: OutputDevice?? = nil,
                      permission: PermissionState = .granted, lastOutputAt: [String: Date] = [:],
                      held: Set<String> = []) -> AudioPlan {
        AudioPlanner.plan(apps: apps, settings: settings, defaultOutput: output ?? builtIn, permission: permission,
                          lastOutputAt: lastOutputAt, held: held, now: now)
    }

    private func spec(_ owner: String, _ objects: [UInt32], device: String = "builtin", gain: Float = 0.5) -> TapSpec {
        var r = RenderParams()
        r.gain = gain
        return TapSpec(ownerID: owner, processObjects: objects, deviceUID: device, render: r, eqGains: nil)
    }

    // MARK: - Blocks

    func testNothingWhenDisabled() {
        var s = AppSettings()
        s.setAppVolume(0.5, for: "com.x")
        let p = plan([app("com.x")], s)
        XCTAssertEqual(p.block, .disabled)
        XCTAssertEqual(p.taps, [])
    }

    func testNothingWithoutPermission() {
        let s = enabled { $0.setAppVolume(0.5, for: "com.x") }
        for state in [PermissionState.notDetermined, .denied] {
            let p = plan([app("com.x")], s, permission: state)
            XCTAssertEqual(p.block, .permission(state))
            XCTAssertEqual(p.taps, [])
        }
    }

    func testNoDefaultOutputBlocks() {
        let s = enabled { $0.setAppVolume(0.5, for: "com.x") }
        let p = plan([app("com.x")], s, output: .some(nil))
        XCTAssertEqual(p.block, .noOutput)
        XCTAssertEqual(p.taps, [])
    }

    func testUnsupportedDefaultBlocks() {
        let s = enabled { $0.setAppVolume(0.5, for: "com.x") }
        let agg = OutputDevice(id: "agg", deviceID: 20, name: "Multi", transport: .aggregate, isDefault: true,
                               sampleRate: 48_000)
        let p = plan([app("com.x")], s, output: agg)
        XCTAssertEqual(p.block, .unsupportedDevice(.aggregate))
        XCTAssertEqual(p.taps, [])
    }

    func testBlockOrderDisabledBeforePermissionBeforeOutput() {
        XCTAssertEqual(plan([], AppSettings(), output: .some(nil), permission: .denied).block, .disabled)
        XCTAssertEqual(plan([], enabled(), output: .some(nil), permission: .denied).block, .permission(.denied))
        XCTAssertNil(plan([], enabled()).block)
    }

    // MARK: - Which apps

    func testUntouchedAppGetsNoTap() {
        let p = plan([app("com.x")], enabled())
        XCTAssertNil(p.block)
        XCTAssertEqual(p.taps, [])
    }

    func testVolumeChangedAppGetsTap() {
        let p = plan([app("com.x"), app("com.y", objects: [2])], enabled { $0.setAppVolume(0.5, for: "com.x") })
        XCTAssertEqual(p.taps.map(\.ownerID), ["com.x"])
        XCTAssertEqual(p.taps.first?.render.gain, 0.5)
        XCTAssertEqual(p.taps.first?.deviceUID, "builtin")
        XCTAssertNil(p.taps.first?.eqGains)
    }

    func testMutedAppGetsZeroGain() {
        let p = plan([app("com.x")], enabled {
            $0.setAppVolume(1.5, for: "com.x")
            $0.mutedApps = ["com.x"]
        })
        XCTAssertEqual(p.taps.map(\.ownerID), ["com.x"])
        XCTAssertEqual(p.taps.first?.render.gain, 0)
    }

    func testEQOnTapsEverySoundingApp() {
        var eq = DeviceEQ()
        eq.enabled = true
        eq.setGain(3, band: 10)
        let p = plan([app("com.x"), app("com.y", objects: [2])], enabled { $0.eqByDevice["builtin"] = eq })
        XCTAssertEqual(p.taps.map(\.ownerID), ["com.x", "com.y"])
        XCTAssertEqual(p.taps.first?.eqGains, eq.gains)
        XCTAssertEqual(p.taps.first?.render.gain, 1)
    }

    func testFlatEQDoesNotCount() {
        var eq = DeviceEQ()
        eq.enabled = true
        let otherDevice = { (s: inout AppSettings) in
            var on = DeviceEQ()
            on.enabled = true
            on.setGain(6, band: 0)
            s.eqByDevice["usb-dac"] = on
        }
        let p = plan([app("com.x")], enabled {
            $0.eqByDevice["builtin"] = eq
            otherDevice(&$0)
        })
        XCTAssertEqual(p.taps, [])
    }

    func testSpatialOnTapsEverySoundingApp() {
        let p = plan([app("com.x"), app("com.y", objects: [2])], enabled {
            $0.spatialMode = .eightD
            $0.eightD.rotationSpeed = 9
            $0.surround.width = 0.1
        })
        XCTAssertEqual(p.taps.map(\.ownerID), ["com.x", "com.y"])
        XCTAssertEqual(p.taps.first?.render.spatial, .eightD)
        XCTAssertEqual(p.taps.first?.render.eightD.rotationSpeed, EightDSettings.speedRange.upperBound)
        XCTAssertEqual(p.taps.first?.render.surround.width, SurroundSettings.widthRange.lowerBound)
    }

    func testGraceKeepsTapFor30Seconds() {
        let s = enabled { $0.setAppVolume(0.5, for: "com.x") }
        let quiet = [app("com.x", sounding: false)]
        XCTAssertEqual(plan(quiet, s, lastOutputAt: ["com.x": now.addingTimeInterval(-29)]).taps.map(\.ownerID),
                       ["com.x"])
        XCTAssertEqual(plan(quiet, s, lastOutputAt: ["com.x": now.addingTimeInterval(-31)]).taps, [])
        XCTAssertEqual(plan(quiet, s).taps, [], "never sounded")
    }

    func testAppOnOtherDeviceIsLeftAlone() {
        let s = enabled { $0.setAppVolume(0.5, for: "com.x") }
        XCTAssertEqual(plan([app("com.x", devices: ["usb-dac"])], s).taps, [])
        XCTAssertEqual(plan([app("com.x", devices: [])], s).taps.map(\.ownerID), ["com.x"])
        XCTAssertEqual(plan([app("com.x", devices: ["usb-dac", "builtin"])], s).taps.map(\.ownerID), ["com.x"])
    }

    func testOnlyProcessesOnDefaultOutputJoinTheTap() {
        let mixed = AudioApp(id: "com.x", name: "X", processes: [
            AudioProcessRecord(objectID: 1, pid: 1, bundleID: "com.x", isRunningOutput: true, deviceUIDs: ["usb-dac"]),
            AudioProcessRecord(objectID: 2, pid: 2, bundleID: "com.x", isRunningOutput: true, deviceUIDs: []),
            AudioProcessRecord(objectID: 3, pid: 3, bundleID: "com.x", isRunningOutput: false, deviceUIDs: ["builtin"]),
        ])
        let p = plan([mixed], enabled { $0.setAppVolume(0.5, for: "com.x") })
        XCTAssertEqual(p.taps.first?.processObjects, [2, 3])
    }

    func testHeldAppIsSkipped() {
        let s = enabled { $0.spatialMode = .surround }
        let p = plan([app("com.x"), app("com.y", objects: [2])], s, held: ["com.x"])
        XCTAssertEqual(p.taps.map(\.ownerID), ["com.y"])
    }

    func testCapAt16KeepsSoundingFirst() {
        let s = enabled { $0.spatialMode = .surround }
        let apps = (0..<20).map { i in
            app(String(format: "com.app%02d", i), objects: [UInt32(i + 1)], sounding: i >= 15)
        }
        let recent = Dictionary(uniqueKeysWithValues: (0..<15).map {
            (String(format: "com.app%02d", $0), now.addingTimeInterval(-Double($0)))
        })
        let p = plan(apps, s, lastOutputAt: recent)
        XCTAssertEqual(p.taps.count, AudioPlanner.maxTaps)
        XCTAssertEqual(p.truncated.count, 4)
        let kept = Set(p.taps.map(\.ownerID))
        for i in 15..<20 { XCTAssertTrue(kept.contains(String(format: "com.app%02d", i))) }
        // 조용한 앱 중에는 최근에 소리 낸 앱(작은 번호)이 남는다.
        XCTAssertEqual(Set(p.truncated), ["com.app11", "com.app12", "com.app13", "com.app14"])
    }

    func testEachProcessObjectInOneTap() {
        let s = enabled { $0.spatialMode = .surround }
        let p = plan([app("com.a", objects: [1, 2]), app("com.b", objects: [2, 3]), app("com.c", objects: [4, 1])], s)
        let all = p.taps.flatMap(\.processObjects)
        XCTAssertEqual(all.count, Set(all).count)
        XCTAssertEqual(Set(all), [1, 2, 3, 4])
        for t in p.taps { XCTAssertEqual(t.processObjects, t.processObjects.sorted()) }
    }

    // MARK: - Diff

    func testDiffDeviceChangeRecreates() {
        let d = AudioPlanner.diff(current: [spec("com.x", [1], device: "A")], desired: [spec("com.x", [1], device: "B")])
        XCTAssertEqual(d.destroy, [TapKey(ownerID: "com.x", deviceUID: "A")])
        XCTAssertEqual(d.create, [spec("com.x", [1], device: "B")])
        XCTAssertEqual(d.retarget, [])
        XCTAssertEqual(d.retune, [])
    }

    func testDiffProcessSetChangeRetargets() {
        let d = AudioPlanner.diff(current: [spec("com.x", [1])], desired: [spec("com.x", [1, 2])])
        XCTAssertEqual(d, AudioPlanDiff(retarget: [spec("com.x", [1, 2])]))
    }

    /// 프로세스와 매개변수가 함께 바뀌면 retarget 에만 넣는다. 엔진은 retarget 뒤에 매개변수를 다시 넘긴다.
    func testDiffProcessAndParamsChangeIsRetargetOnly() {
        let new = spec("com.x", [1, 2], gain: 0.5)
        let d = AudioPlanner.diff(current: [spec("com.x", [1], gain: 1)], desired: [new])
        XCTAssertEqual(d.retarget, [new])
        XCTAssertEqual(d.retune, [])
        XCTAssertEqual(d, AudioPlanDiff(retarget: [new]))
    }

    func testDiffParamsOnlyRetunes() {
        var eqOn = spec("com.x", [1])
        eqOn.eqGains = AudioEQ.flat.map { _ in 2 }
        let d = AudioPlanner.diff(current: [spec("com.x", [1])], desired: [eqOn])
        XCTAssertEqual(d, AudioPlanDiff(retune: [eqOn]))
        let g = AudioPlanner.diff(current: [spec("com.x", [1])], desired: [spec("com.x", [1], gain: 0.2)])
        XCTAssertEqual(g, AudioPlanDiff(retune: [spec("com.x", [1], gain: 0.2)]))
    }

    func testDiffUnchangedIsEmpty() {
        let taps = [spec("com.x", [1]), spec("com.y", [2, 3])]
        XCTAssertEqual(AudioPlanner.diff(current: taps, desired: taps), AudioPlanDiff())
        XCTAssertEqual(AudioPlanner.diff(current: [], desired: []), AudioPlanDiff())
    }

    func testDiffAddsAndRemovesOwners() {
        let d = AudioPlanner.diff(current: [spec("com.x", [1])], desired: [spec("com.y", [2])])
        XCTAssertEqual(d, AudioPlanDiff(destroy: [TapKey(ownerID: "com.x", deviceUID: "builtin")],
                                        create: [spec("com.y", [2])]))
    }
}
