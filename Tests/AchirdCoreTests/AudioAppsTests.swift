import XCTest
@testable import AchirdCore

final class AudioAppsTests: XCTestCase {
    private let ownPID: Int32 = 999

    private func proc(_ id: UInt32, pid: Int32, _ bundle: String, sounding: Bool = true) -> AudioProcessRecord {
        AudioProcessRecord(objectID: id, pid: pid, bundleID: bundle, isRunningOutput: sounding, deviceUIDs: [])
    }

    private func group(_ p: [AudioProcessRecord], running: [RunningAppRecord] = [],
                       parents: [Int32: Int32] = [:]) -> [AudioApp] {
        AudioApps.group(p, running: running, parents: parents, ownPID: ownPID)
    }

    func testRegularAppOwnsItsOwnProcess() {
        let apps = group([proc(1, pid: 100, "com.x")],
                         running: [RunningAppRecord(pid: 100, bundleID: "com.x", name: "X", isRegular: true)])
        XCTAssertEqual(apps.count, 1)
        XCTAssertEqual(apps.first?.id, "com.x")
        XCTAssertEqual(apps.first?.name, "X")
        XCTAssertEqual(apps.first?.processes.count, 1)
    }

    func testHelperSuffixMapsToRunningApp() {
        let pear = RunningAppRecord(pid: 100, bundleID: "com.github.th-ch.youtube-music", name: "Pear", isRegular: true)
        for suffix in [".helper", ".helper.Renderer"] {
            let apps = group([proc(1, pid: 200, "com.github.th-ch.youtube-music" + suffix)], running: [pear])
            XCTAssertEqual(apps.count, 1, suffix)
            XCTAssertEqual(apps.first?.id, "com.github.th-ch.youtube-music", suffix)
            XCTAssertEqual(apps.first?.name, "Pear", suffix)
        }
    }

    func testParentChainFindsRegularApp() {
        let app = RunningAppRecord(pid: 100, bundleID: "com.parent", name: "Parent", isRegular: true)
        let near = group([proc(1, pid: 300, "com.child.tool")], running: [app], parents: [300: 200, 200: 100])
        XCTAssertEqual(near.map(\.id), ["com.parent"])
        XCTAssertEqual(near.first?.name, "Parent")

        // 일반 앱이 5단계 위에만 있으면 찾지 않는다.
        let far = group([proc(1, pid: 600, "com.child.tool")], running: [app],
                        parents: [600: 500, 500: 400, 400: 300, 300: 200, 200: 100])
        XCTAssertEqual(far.map(\.id), ["com.child.tool"])
        XCTAssertEqual(far.first?.name, "com.child.tool")
    }

    func testWebKitIsOneRow() {
        let launchd = RunningAppRecord(pid: 1, bundleID: "com.apple.launchd", name: "launchd", isRegular: false)
        let apps = group([proc(1, pid: 400, "com.apple.WebKit.GPU"), proc(2, pid: 401, "com.apple.WebKit.GPU")],
                         running: [launchd], parents: [400: 1, 401: 1])
        XCTAssertEqual(apps.count, 1)
        XCTAssertEqual(apps.first?.id, "com.apple.WebKit")
        XCTAssertEqual(apps.first?.name, "웹 콘텐츠 (Safari 등)")
        XCTAssertEqual(apps.first?.processes.count, 2)
    }

    func testOwnProcessIsNeverGrouped() {
        let apps = group([proc(1, pid: 50, "local.achird.notch"),
                          proc(2, pid: ownPID, ""),
                          proc(3, pid: ownPID, "AchirdNotch")])
        XCTAssertEqual(apps, [])

        // 부모 사슬이 우리 앱에 닿는 자식 프로세스도 뺀다.
        let us = RunningAppRecord(pid: ownPID, bundleID: "local.achird.notch", name: "achird", isRegular: true)
        XCTAssertEqual(group([proc(4, pid: 60, "org.child.tool")], running: [us], parents: [60: ownPID]), [])
    }

    /// 실제 앱은 LSUIElement 라 `NSWorkspace` 가 `.accessory`(isRegular false)로 알린다. 그 자식도 빼야 한다.
    func testChildOfAccessoryOwnAppIsNeverGrouped() {
        let us = RunningAppRecord(pid: ownPID, bundleID: "local.achird.notch", name: "achird", isRegular: false)
        XCTAssertEqual(group([proc(4, pid: 60, "org.child.tool")], running: [us], parents: [60: ownPID]), [])
        XCTAssertEqual(group([proc(5, pid: 61, "")], running: [us], parents: [61: 60, 60: ownPID]), [])
        XCTAssertEqual(group([proc(6, pid: 62, "org.other")], running: [us], parents: [62: 1]).map(\.id), ["org.other"])
    }

    func testSystemDaemonsAreExcluded() {
        let apps = group([proc(1, pid: 10, "com.apple.audiomxd"),
                          proc(2, pid: 11, "com.apple.audio.SandboxHelper"),
                          proc(3, pid: 12, "com.apple.mediaremoted"),
                          proc(4, pid: 13, "")])
        XCTAssertEqual(apps, [])
        XCTAssertTrue(AudioApps.isExcluded(bundleID: "com.apple.audiomxd"))
        XCTAssertFalse(AudioApps.isExcluded(bundleID: "com.apple.Music"))
    }

    func testUnknownBundleIsItsOwnRow() {
        let apps = group([proc(1, pid: 70, "org.unknown.tool")])
        XCTAssertEqual(apps.count, 1)
        XCTAssertEqual(apps.first?.id, "org.unknown.tool")
        XCTAssertEqual(apps.first?.name, "org.unknown.tool")
    }

    func testEachProcessObjectInExactlyOneApp() {
        let running = [RunningAppRecord(pid: 100, bundleID: "com.x", name: "X", isRegular: true),
                       RunningAppRecord(pid: 110, bundleID: "com.github.th-ch.youtube-music", name: "Pear", isRegular: true)]
        let input = [proc(10, pid: 100, "com.x"),
                     proc(9, pid: 101, "com.x.worker"),
                     proc(8, pid: 120, "com.github.th-ch.youtube-music.helper"),
                     proc(7, pid: 121, "com.github.th-ch.youtube-music.helper.GPU"),
                     proc(6, pid: 400, "com.apple.WebKit.GPU"),
                     proc(5, pid: 401, "com.apple.WebKit.WebContent"),
                     proc(4, pid: 70, "org.unknown.tool"),
                     proc(3, pid: 10, "com.apple.audiomxd"),
                     proc(2, pid: ownPID, ""),
                     proc(1, pid: 50, "local.achird.notch")]
        let apps = group(input, running: running, parents: [101: 100, 400: 1, 401: 1])
        let ids = apps.flatMap { $0.processes.map(\.objectID) }
        XCTAssertEqual(ids.count, Set(ids).count, "중복 없음")
        XCTAssertEqual(Set(ids), [4, 5, 6, 7, 8, 9, 10])
        for app in apps {
            XCTAssertEqual(app.processes.map(\.objectID), app.processes.map(\.objectID).sorted())
        }
        XCTAssertEqual(apps.first { $0.id == "com.x" }?.processes.map(\.objectID), [9, 10])
    }

    func testVisibleSortsSoundingFirstThenName() {
        func app(_ name: String, sounding: Bool, _ id: UInt32) -> AudioApp {
            AudioApp(id: "id.\(id)", name: name, processes: [proc(id, pid: Int32(id), "b.\(id)", sounding: sounding)])
        }
        let apps = [app("나", sounding: true, 1), app("가", sounding: true, 2),
                    app("다", sounding: false, 3), app("라", sounding: false, 4)]
        XCTAssertEqual(AudioApps.visible(apps, adjusted: ["id.3"]).map(\.name), ["가", "나", "다"])
    }

    /// 같은 이름·같은 소리 상태면 id 순. 입력 순서가 바뀌어도 줄 순서는 같다.
    func testVisibleTieBreaksByID() {
        let a = AudioApp(id: "com.b", name: "Helper", processes: [proc(1, pid: 1, "com.b")])
        let b = AudioApp(id: "com.a", name: "Helper", processes: [proc(2, pid: 2, "com.a")])
        XCTAssertEqual(AudioApps.visible([a, b], adjusted: []).map(\.id), ["com.a", "com.b"])
        XCTAssertEqual(AudioApps.visible([b, a], adjusted: []).map(\.id), ["com.a", "com.b"])
    }

    /// 소리 내면서 볼륨도 바꿔 둔 앱은 한 줄, 소리 내는 쪽에.
    func testAdjustedAndSoundingAppIsOneSoundingRow() {
        let loud = AudioApp(id: "com.z", name: "Z", processes: [proc(1, pid: 1, "com.z")])
        let quiet = AudioApp(id: "com.a", name: "A", processes: [proc(2, pid: 2, "com.a", sounding: false)])
        XCTAssertEqual(AudioApps.visible([quiet, loud], adjusted: ["com.z", "com.a"]).map(\.id), ["com.z", "com.a"])
    }

    /// 번들 ID 로 대신 쓴 이름은 같은 앱의 진짜 이름으로 바꾼다. HAL 이 어느 프로세스를 먼저 주든 같다.
    func testRealNameWinsOverBundleIDFallback() {
        let x = RunningAppRecord(pid: 100, bundleID: "com.x", name: "X", isRegular: true)
        let named = proc(1, pid: 100, "com.x")
        let bare = proc(2, pid: 300, "com.x")
        XCTAssertEqual(group([bare, named], running: [x]).map(\.name), ["X"])
        XCTAssertEqual(group([named, bare], running: [x]).map(\.name), ["X"])
        XCTAssertEqual(group([bare, named], running: [x]).first?.processes.map(\.objectID), [1, 2])
    }

    /// pid 가 일반 앱이면 접미어로 다른 앱을 찾지 않는다.
    func testRegularPIDWinsOverHelperSuffix() {
        let x = RunningAppRecord(pid: 100, bundleID: "com.x", name: "X", isRegular: true)
        let y = RunningAppRecord(pid: 200, bundleID: "com.y", name: "Y", isRegular: true)
        XCTAssertEqual(group([proc(1, pid: 100, "com.y.helper")], running: [x, y]).map(\.id), ["com.x"])
    }

    func testGPUAndPluginHelpersMapToRunningApp() {
        let pear = RunningAppRecord(pid: 100, bundleID: "com.github.th-ch.youtube-music", name: "Pear", isRegular: true)
        for suffix in [".helper.GPU", ".helper.Plugin"] {
            let apps = group([proc(1, pid: 200, "com.github.th-ch.youtube-music" + suffix)], running: [pear])
            XCTAssertEqual(apps.map(\.id), ["com.github.th-ch.youtube-music"], suffix)
            XCTAssertEqual(apps.first?.name, "Pear", suffix)
        }
    }

    /// 부모 사슬은 정확히 `maxParentHops`(4)단계까지 본다.
    func testParentChainStopsAtMaxHops() {
        XCTAssertEqual(AudioApps.maxParentHops, 4)
        let app = RunningAppRecord(pid: 100, bundleID: "com.parent", name: "Parent", isRegular: true)
        let four = group([proc(1, pid: 500, "com.child.tool")], running: [app],
                         parents: [500: 400, 400: 300, 300: 200, 200: 100])
        XCTAssertEqual(four.map(\.id), ["com.parent"])

        // 우리 앱 자식 판정도 같은 한도: 4단계 위는 빼고 5단계 위는 남긴다.
        XCTAssertEqual(group([proc(2, pid: 500, "org.tool")], parents: [500: 400, 400: 300, 300: 200, 200: ownPID]), [])
        XCTAssertEqual(group([proc(3, pid: 600, "org.tool")],
                             parents: [600: 500, 500: 400, 400: 300, 300: 200, 200: ownPID]).map(\.id), ["org.tool"])
    }
}
