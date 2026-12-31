import XCTest
@testable import AchirdCore

final class AudioOutputDevicesTests: XCTestCase {
    private func fourCC(_ s: String) -> UInt32 {
        s.utf8.reduce(0) { $0 << 8 | UInt32($1) }
    }

    private func device(_ id: UInt32, _ uid: String, _ name: String, _ transport: AudioTransport = .usb,
                        channels: Int = 2, hidden: Bool = false) -> AudioDeviceRecord {
        AudioDeviceRecord(id: id, uid: uid, name: name, transport: transport, outputChannels: channels,
                          isHidden: hidden, nominalSampleRate: 48_000)
    }

    func testListDropsHiddenOwnAndInputOnly() {
        let devices = [
            device(1, "usb-dac", "DAC"),
            device(2, "hidden-out", "Hidden", hidden: true),
            device(3, "local.achird.notch.audio.x", "Ours", .aggregate),
            device(4, "mic", "Mic", channels: 0),
            device(5, "BuiltInSpeakerDevice", "MacBook Pro 스피커", .builtIn),
        ]
        let list = OutputDevices.list(devices, defaultUID: nil)
        XCTAssertEqual(Set(list.map(\.id)), ["usb-dac", "BuiltInSpeakerDevice"])
    }

    func testListSortsDefaultThenBuiltInThenName() {
        let devices = [
            device(1, "builtin", "MacBook Pro 스피커", .builtIn),
            device(2, "zed", "Zed"),
            device(3, "alpha", "Alpha"),
            device(4, "pods", "Pods", .bluetooth),
        ]
        let list = OutputDevices.list(devices, defaultUID: "pods")
        XCTAssertEqual(list.map(\.name), ["Pods", "MacBook Pro 스피커", "Alpha", "Zed"])
        XCTAssertEqual(list.filter(\.isDefault).map(\.id), ["pods"])
        XCTAssertEqual(OutputDevices.defaultDevice(in: list)?.id, "pods")
        XCTAssertEqual(list.first?.deviceID, 4)
        XCTAssertEqual(list.first?.sampleRate, 48_000)
    }

    func testUserAggregateStaysListedButUnsupported() {
        let list = OutputDevices.list([device(1, "com.user.multi", "Multi", .aggregate),
                                       device(2, "virt", "Loopback", .virtual),
                                       device(3, "usb", "DAC")], defaultUID: nil)
        XCTAssertEqual(list.first { $0.id == "com.user.multi" }?.supportsEffects, false)
        XCTAssertEqual(list.first { $0.id == "virt" }?.supportsEffects, false)
        XCTAssertEqual(list.first { $0.id == "usb" }?.supportsEffects, true)
    }

    func testDefaultMissingFromListGivesNoDefault() {
        let list = OutputDevices.list([device(1, "a", "A"), device(2, "b", "B")], defaultUID: "gone")
        XCTAssertTrue(list.allSatisfy { !$0.isDefault })
        XCTAssertNil(OutputDevices.defaultDevice(in: list))
    }

    /// 이름이 같으면 UID 순, 숫자는 값 순(`스피커 2` 가 `스피커 10` 앞).
    func testListTieBreaksByUIDAndSortsNumbersByValue() {
        // 라틴·한글 사이 순서는 로캘마다 달라 두 묶음을 따로 본다.
        let same = [device(1, "uid-b", "DAC"), device(2, "uid-a", "DAC")]
        XCTAssertEqual(OutputDevices.list(same, defaultUID: nil).map(\.id), ["uid-a", "uid-b"])
        XCTAssertEqual(OutputDevices.list(same.reversed(), defaultUID: nil).map(\.id), ["uid-a", "uid-b"])
        let numbered = [device(3, "spk-10", "스피커 10"), device(4, "spk-2", "스피커 2")]
        XCTAssertEqual(OutputDevices.list(numbered, defaultUID: nil).map(\.id), ["spk-2", "spk-10"])
        XCTAssertEqual(OutputDevices.list(numbered.reversed(), defaultUID: nil).map(\.id), ["spk-2", "spk-10"])
    }

    func testTransportFourCCs() {
        let table: [(String, AudioTransport)] = [
            ("bltn", .builtIn), ("blue", .bluetooth), ("blea", .bluetooth), ("usb ", .usb),
            ("hdmi", .hdmi), ("dprt", .displayPort), ("airp", .airPlay), ("thun", .thunderbolt),
            ("grup", .aggregate), ("virt", .virtual), ("pci ", .other),
        ]
        for (code, transport) in table {
            XCTAssertEqual(AudioTransport(transportType: fourCC(code)), transport, code)
        }
        XCTAssertEqual(AudioTransport(transportType: 0), .other)
    }

    func testAppTapIsPrivateAndMutesOnlyWhileTapped() {
        let tap = TapRecipe.app(ownerID: "com.x", processObjects: [9, 3])
        XCTAssertEqual(tap.source, .processes([3, 9]))
        XCTAssertTrue(tap.mutesWhileTapped)
        XCTAssertTrue(tap.isPrivate)
        XCTAssertEqual(tap.name, "achird audio com.x")
    }

    func testProbeTapNeverMutes() {
        let tap = TapRecipe.probe(excluding: [7])
        XCTAssertEqual(tap.source, .allExcept([7]))
        XCTAssertFalse(tap.mutesWhileTapped)
        XCTAssertTrue(tap.isPrivate)
        XCTAssertEqual(tap.name, "achird audio probe")
    }

    func testAggregateDescriptionWithoutAutoStart() {
        let d = AggregateDescription.make(name: "p", uid: "u", outputUID: "out", tapUID: "tap", autoStart: false)
        XCTAssertEqual(d["tapautostart"] as? Bool, false)
    }

    func testAggregateDescriptionKeys() {
        let d = AggregateDescription.make(name: "achird audio com.x", uid: "local.achird.notch.audio.1",
                                          outputUID: "out", tapUID: "tap")
        XCTAssertEqual(d["name"] as? String, "achird audio com.x")
        XCTAssertEqual(d["uid"] as? String, "local.achird.notch.audio.1")
        XCTAssertEqual(d["master"] as? String, "out")
        XCTAssertEqual(d["clock"] as? String, "out")
        XCTAssertEqual(d["private"] as? Bool, true)
        XCTAssertEqual(d["stacked"] as? Bool, true)
        XCTAssertEqual(d["tapautostart"] as? Bool, true)
        XCTAssertEqual(d["subdevices"] as? [[String: String]], [["uid": "out"]])
        let taps = d["taps"] as? [[String: Any]]
        XCTAssertEqual(taps?.count, 1)
        XCTAssertEqual(taps?.first?["uid"] as? String, "tap")
        XCTAssertEqual(taps?.first?["drift"] as? Bool, false)
        XCTAssertEqual(d.count, 9)
        XCTAssertTrue(AggregateDescription.newUID().hasPrefix("local.achird.notch.audio."))
        XCTAssertNotEqual(AggregateDescription.newUID(), AggregateDescription.newUID())
    }
}
