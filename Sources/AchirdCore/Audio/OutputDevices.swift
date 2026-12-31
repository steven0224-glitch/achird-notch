import Foundation

/// 장치 연결 방식(`kAudioDevicePropertyTransportType`).
public enum AudioTransport: String, Sendable, Codable, CaseIterable {
    case builtIn, bluetooth, usb, hdmi, displayPort, airPlay, thunderbolt, aggregate, virtual, other

    /// SDK `AudioHardwareBase.h` 의 FourCC 값.
    public init(transportType: UInt32) {
        switch transportType {
        case 0x626C_746E: self = .builtIn                  // 'bltn'
        case 0x626C_7565, 0x626C_6561: self = .bluetooth   // 'blue', 'blea'
        case 0x7573_6220: self = .usb                      // 'usb '
        case 0x6864_6D69: self = .hdmi                     // 'hdmi'
        case 0x6470_7274: self = .displayPort              // 'dprt'
        case 0x6169_7270: self = .airPlay                  // 'airp'
        case 0x7468_756E: self = .thunderbolt              // 'thun'
        case 0x6772_7570: self = .aggregate                // 'grup'
        case 0x7669_7274: self = .virtual                  // 'virt'
        default: self = .other
        }
    }
}

/// HAL 장치 하나(`kAudioHardwarePropertyDevices` 의 원소)에서 읽은 값.
public struct AudioDeviceRecord: Sendable, Equatable {
    public var id: UInt32
    public var uid: String
    public var name: String
    public var transport: AudioTransport
    public var outputChannels: Int
    public var isHidden: Bool
    public var nominalSampleRate: Double

    public init(id: UInt32, uid: String, name: String, transport: AudioTransport, outputChannels: Int,
                isHidden: Bool, nominalSampleRate: Double) {
        self.id = id
        self.uid = uid
        self.name = name
        self.transport = transport
        self.outputChannels = outputChannels
        self.isHidden = isHidden
        self.nominalSampleRate = nominalSampleRate
    }
}

/// 화면에 보이는 출력 장치 하나.
public struct OutputDevice: Sendable, Equatable, Identifiable {
    /// 장치 UID.
    public var id: String
    public var deviceID: UInt32
    public var name: String
    public var transport: AudioTransport
    public var isDefault: Bool
    public var sampleRate: Double

    public init(id: String, deviceID: UInt32, name: String, transport: AudioTransport, isDefault: Bool,
                sampleRate: Double) {
        self.id = id
        self.deviceID = deviceID
        self.name = name
        self.transport = transport
        self.isDefault = isDefault
        self.sampleRate = sampleRate
    }

    /// 집합·가상 장치에는 tap 을 걸지 않는다(설계 §5.8). 전환은 된다.
    public var supportsEffects: Bool { transport != .aggregate && transport != .virtual }
}

/// 출력 장치 목록과 정렬(설계 §5.8).
public enum OutputDevices {
    /// 우리가 만드는 집합 장치 UID 의 접두어.
    public static let ownAggregatePrefix = "local.achird.notch.audio."

    /// 출력 채널이 있고 숨기지 않았으며 우리 집합 장치가 아닌 것. 기본 출력 → 내장 → 이름순.
    public static func list(_ devices: [AudioDeviceRecord], defaultUID: String?) -> [OutputDevice] {
        devices
            .filter { $0.outputChannels > 0 && !$0.isHidden && !$0.uid.hasPrefix(ownAggregatePrefix) }
            .map { OutputDevice(id: $0.uid, deviceID: $0.id, name: $0.name, transport: $0.transport,
                                isDefault: $0.uid == defaultUID, sampleRate: $0.nominalSampleRate) }
            .sorted { a, b in
                if a.isDefault != b.isDefault { return a.isDefault }
                if (a.transport == .builtIn) != (b.transport == .builtIn) { return a.transport == .builtIn }
                let order = a.name.localizedStandardCompare(b.name)
                return order == .orderedSame ? a.id < b.id : order == .orderedAscending
            }
    }

    public static func defaultDevice(in list: [OutputDevice]) -> OutputDevice? {
        list.first(where: \.isDefault)
    }
}
