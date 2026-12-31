import Foundation

/// 공간 효과 종류. 한 번에 하나만 켠다.
public enum SpatialMode: String, Codable, CaseIterable, Sendable {
    case off, surround, eightD

    public var title: String {
        switch self {
        case .off: String(localized: "끔")
        case .surround: String(localized: "가상 서라운드")
        case .eightD: "8D"
        }
    }
}

/// 출력 장치 하나의 31밴드 EQ 설정.
public struct DeviceEQ: Codable, Equatable, Sendable {
    public var enabled = false
    public var preset: EQPreset = .flat
    public var gains: [Double] = AudioEQ.flat

    public init() {}

    /// 켜져 있고 0 이 아닌 게인이 하나라도 있을 때만 소리를 바꾼다.
    public var isEffective: Bool { enabled && gains.contains { $0 != 0 } }

    /// `custom` 은 지금 게인을 그대로 둔다.
    public mutating func choose(_ p: EQPreset) {
        preset = p
        if let g = p.gains { gains = g }
    }

    public mutating func setGain(_ db: Double, band: Int) {
        guard gains.indices.contains(band) else { return }
        gains[band] = db.clamped(to: AudioEQ.gainRange)
        preset = .custom
    }

    /// 31밴드로 맞추고 ±15 dB 로 자른다.
    public func sanitized() -> DeviceEQ {
        var s = self
        s.gains = AudioEQ.normalize(gains).map { $0.clamped(to: AudioEQ.gainRange) }
        return s
    }

    private enum CodingKeys: String, CodingKey { case enabled, preset, gains }

    /// 칸마다 따로 읽어 하나가 깨져도 항목을 버리지 않는다. 모르는 프리셋(새 버전이 쓴 것)은 `custom` 으로 읽어 게인을 지킨다.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = (try? c.decodeIfPresent(Bool.self, forKey: .enabled)) ?? false
        do { preset = try c.decodeIfPresent(EQPreset.self, forKey: .preset) ?? .flat } catch { preset = .custom }
        gains = (try? c.decodeIfPresent([Double].self, forKey: .gains)) ?? AudioEQ.flat
    }
}

/// 8D 회전 효과 매개변수.
public struct EightDSettings: Codable, Equatable, Sendable {
    public var rotationSpeed = 0.10
    public var depth = 0.88
    public var distance = 0.18
    public var elevationMotion = 0.85
    public var frontBackMotion = 0.92
    public var roomSize = 0.78
    public var roomSpread = 0.85
    public var bassBoost = 0.0
    public var intensity = 0.9
    public var centerFocus = 0.35

    public static let speedRange = 0.02...0.5

    public init() {}

    /// 속도는 `speedRange`, 저음 강조는 0 고정, 나머지는 0...1.
    public func clamped() -> EightDSettings {
        var s = self
        s.rotationSpeed = rotationSpeed.clamped(to: Self.speedRange)
        s.bassBoost = 0
        for path in [\EightDSettings.depth, \.distance, \.elevationMotion, \.frontBackMotion,
                     \.roomSize, \.roomSpread, \.intensity, \.centerFocus] {
            s[keyPath: path] = s[keyPath: path].clamped(to: 0...1)
        }
        return s
    }
}

/// 가상 서라운드 매개변수.
public struct SurroundSettings: Codable, Equatable, Sendable {
    public var width = 1.7
    public var crossfeed = 0.12
    public var ambience = 0.4
    public var depth = 0.55
    public var centerFocus = 0.45

    public static let widthRange = 1.0...2.5

    public init() {}

    /// 넓이는 `widthRange`, 나머지는 0...1.
    public func clamped() -> SurroundSettings {
        var s = self
        s.width = width.clamped(to: Self.widthRange)
        for path in [\SurroundSettings.crossfeed, \.ambience, \.depth, \.centerFocus] {
            s[keyPath: path] = s[keyPath: path].clamped(to: 0...1)
        }
        return s
    }
}

/// 앱별 볼륨 배율(1 = 100%).
public enum AudioVolume {
    public static let range = 0.0...2.0
    public static let snapTolerance = 0.005

    /// 범위로 자르고 100% 가까이는 정확히 1 로 붙인다.
    public static func snapped(_ v: Double) -> Double {
        let c = v.clamped(to: range)
        return abs(c - 1) <= snapTolerance ? 1 : c
    }

    /// 설정 창 앱 볼륨 줄. 끄는 중인 앱은 100%로 저장돼 `adjusted` 에서 빠져도 놓을 때까지 남긴다.
    public static func settingsRows(adjusted: [String], holding: String?) -> [String] {
        guard let holding, !adjusted.contains(holding) else { return adjusted }
        return (adjusted + [holding]).sorted()
    }
}

private extension Double {
    func clamped(to r: ClosedRange<Double>) -> Double { Swift.min(Swift.max(self, r.lowerBound), r.upperBound) }
}
