import XCTest
@testable import AchirdCore

private final class Locked<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: T
    init(_ value: T) { stored = value }
    var value: T {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}

final class EarphonesTests: XCTestCase {
    private func device(_ uid: String, _ name: String = "이어폰", transport: AudioTransport = .bluetooth, channels: Int = 2) -> AudioDeviceRecord {
        AudioDeviceRecord(id: 1, uid: uid, name: name, transport: transport, outputChannels: channels, isHidden: false, nominalSampleRate: 48000)
    }

    func testParsesBatteryOfTheMatchingConnectedDevice() {
        let report = Data(#"""
        {"SPBluetoothDataType":[{"device_connected":[
          {"키보드":{"device_address":"11:22:33:44:55:66","device_batteryLevelMain":"70%"}},
          {"내 이어폰":{"device_address":"AA:BB:CC:DD:EE:FF","device_batteryLevelLeft":"82%","device_batteryLevelRight":"79%","device_batteryLevelCase":"40%"}},
          {"헤드셋":{"device_address":"AA:AA:AA:AA:AA:AA"}}],
          "device_not_connected":[{"옛 이어폰":{"device_address":"BB:BB:BB:BB:BB:BB","device_batteryLevelMain":"10%"}}]}]}
        """#.utf8)
        let found = EarphoneBattery.parse(report, deviceUID: "aa-bb-cc-dd-ee-ff:output")
        XCTAssertEqual(found, EarphoneBattery(main: nil, left: 82, right: 79, charger: 40))
        XCTAssertEqual(found?.level, 79)
        XCTAssertNil(EarphoneBattery.parse(report, deviceUID: "AA-AA-AA-AA-AA-AA:output"), "배터리를 알려 주지 않는 기종")
        XCTAssertNil(EarphoneBattery.parse(report, deviceUID: "BB-BB-BB-BB-BB-BB:output"), "연결되지 않은 장치")
        XCTAssertNil(EarphoneBattery.parse(report, deviceUID: "BuiltInSpeakerDevice"))
        XCTAssertNil(EarphoneBattery.parse(Data("x".utf8), deviceUID: "AA-BB-CC-DD-EE-FF:output"))
    }

    @MainActor func testAnnouncesOnlyNewBluetoothOutputs() async {
        let list = Locked<[AudioDeviceRecord]?>([device("old")])
        let clock = Locked(Date(timeIntervalSince1970: 0))
        let monitor = EarphoneMonitor(devices: { list.value }, battery: { _ in EarphoneBattery(main: 55) },
                                      sleep: { _ in try await Task.sleep(for: .seconds(60)) }, now: { clock.value })
        await monitor.refresh()
        XCTAssertNil(monitor.connection, "앱을 켤 때 이미 연결된 것은 알리지 않는다")

        list.value = [device("old"), device("usb", transport: .usb), device("mic", channels: 0)]
        await monitor.refresh()
        XCTAssertNil(monitor.connection)

        list.value = nil // 읽기에 실패하면 아는 목록을 그대로 둔다.
        await monitor.refresh()
        list.value = [device("old"), device("new", "내 이어폰")]
        await monitor.refresh()
        XCTAssertEqual(monitor.connection?.name, "내 이어폰")

        list.value = [device("old")]
        await monitor.refresh()
        XCTAssertNil(monitor.connection, "끊기면 바로 내린다")

        clock.value += 10
        list.value = [device("old"), device("new")]
        await monitor.refresh()
        XCTAssertNil(monitor.connection, "잠깐 끊겼다 돌아온 것은 다시 알리지 않는다")

        list.value = [device("old")]
        await monitor.refresh()
        clock.value += 61
        list.value = [device("old"), device("new")]
        await monitor.refresh()
        XCTAssertNotNil(monitor.connection)
    }

    @MainActor func testKeepsAskingForBatteryThenHides() async {
        let list = Locked<[AudioDeviceRecord]?>([])
        let clock = Locked(Date(timeIntervalSince1970: 0))
        let asked = Locked(0)
        let monitor = EarphoneMonitor(devices: { list.value },
                                      battery: { _ in asked.value += 1; return asked.value < 3 ? nil : EarphoneBattery(main: 55) },
                                      sleep: { clock.value += $0; await Task.yield() }, now: { clock.value })
        await monitor.refresh()
        list.value = [device("new")]
        await monitor.refresh()
        XCTAssertNotNil(monitor.connection)
        for _ in 0..<200 where monitor.connection != nil { await Task.yield() }
        XCTAssertEqual(asked.value, 3)
        XCTAssertNil(monitor.connection)
        // 배터리는 3.5초에 알았으니 6.5초까지 보인다.
        XCTAssertEqual(clock.value.timeIntervalSince1970, 6.5, accuracy: 0.01)
    }
}
