// Adapted from cshariq/Sapphire @45341a6 Sapphire/Models/AudioModels.swift (AGPL-3.0) — AudioEQ·EQPreset 만, 표시 밴드 배치는 빼고 프리셋 이름은 한국어
import Foundation

/// 31밴드 그래픽 EQ 의 주파수 표·게인 범위·라벨.
public enum AudioEQ {
    public static let bandCount = 31

    public static let frequencies: [Double] = [
        20, 25, 31.5, 40, 50, 63, 80, 100, 125, 160, 200,
        250, 315, 400, 500, 630, 800, 1000, 1250, 1600, 2000,
        2500, 3150, 4000, 5000, 6300, 8000, 10000, 12500, 16000, 20000
    ]

    public static let gainRange: ClosedRange<Double> = -15...15

    static let bassShelfFrequency: Double = 105

    public static var flat: [Double] { Array(repeating: 0.0, count: bandCount) }

    public static func label(for frequency: Double) -> String {
        if frequency >= 1000 {
            let k = frequency / 1000
            return k == k.rounded() ? "\(Int(k))k" : String(format: "%.1fk", k)
        }
        return frequency == frequency.rounded() ? "\(Int(frequency))" : String(format: "%.0f", frequency)
    }

    /// 밴드 수가 다른 게인 배열을 31밴드로 선형 보간한다(1개 이하면 평탄).
    public static func normalize(_ gains: [Double]) -> [Double] {
        if gains.count == bandCount { return gains }
        guard gains.count > 1 else { return flat }
        return (0..<bandCount).map { index in
            let position = Double(index) / Double(bandCount - 1) * Double(gains.count - 1)
            let lower = Int(position.rounded(.down))
            let upper = Swift.min(lower + 1, gains.count - 1)
            let fraction = position - Double(lower)
            return gains[lower] * (1 - fraction) + gains[upper] * fraction
        }
    }
}

public enum EQPreset: String, Codable, CaseIterable, Sendable {
    case flat, bassBoost, trebleBoost, vocalBoost, acoustic, rock, electronic, hipHop, podcast, loudness, custom

    public var title: String {
        switch self {
        case .flat: String(localized: "평탄")
        case .bassBoost: String(localized: "저음 강조")
        case .trebleBoost: String(localized: "고음 강조")
        case .vocalBoost: String(localized: "보컬 강조")
        case .acoustic: String(localized: "어쿠스틱")
        case .rock: String(localized: "록")
        case .electronic: String(localized: "일렉트로닉")
        case .hipHop: String(localized: "힙합")
        case .podcast: String(localized: "팟캐스트")
        case .loudness: String(localized: "라우드니스")
        case .custom: String(localized: "사용자 지정")
        }
    }

    /// 31밴드 게인(dB). `custom` 은 사용자가 그린 값을 따로 들고 있으므로 nil.
    public var gains: [Double]? {
        switch self {
        case .flat:
            return AudioEQ.flat
        case .bassBoost:
            return [7, 7, 6.5, 6, 5.5, 5, 4.5, 4, 3.25, 2.5, 1.75, 1, 0.5, 0, 0,
                    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]
        case .trebleBoost:
            return [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
                    0, 0, 0, 0.5, 1, 1.75, 2.5, 3.25, 4, 4.5, 5, 5.5, 6, 6.5, 7, 7]
        case .vocalBoost:
            return [-2, -2, -2, -1.75, -1.5, -1.25, -1, -0.5, 0, 0, 0.5, 1, 1.5, 2, 2.5,
                    3, 3.5, 3.75, 3.75, 3.5, 3, 2.5, 2, 1.25, 0.5, 0, -0.5, -1, -1.5, -1.5, -1.5]
        case .acoustic:
            return [3.5, 3.5, 3.25, 3, 2.5, 2, 1.5, 1.25, 1, 1, 1.25, 1.5, 1.75, 2, 2,
                    2.25, 2.5, 2.75, 2.75, 2.5, 2.25, 2.25, 2.5, 2.75, 3, 3, 2.75, 2.5, 2.75, 3.25, 3.5]
        case .rock:
            return [5, 5, 4.75, 4.25, 3.5, 2.5, 1.5, 0.5, -0.5, -1.25, -2, -2.25, -2, -1.5, -0.75,
                    0, 0.75, 1.5, 2, 2.5, 3, 3.25, 3.5, 3.75, 4, 4.25, 4.25, 4, 3.5, 3.25, 3.25]
        case .electronic:
            return [6, 6, 5.5, 5, 4.25, 3.25, 2, 1, 0, -0.5, -1, -1, -0.5, 0, 0.5,
                    1, 1.5, 2, 2.25, 2.5, 2.75, 3, 3.25, 3.5, 3.75, 4, 4.25, 4.5, 4.75, 5, 5]
        case .hipHop:
            return [7, 6.75, 6.25, 5.5, 4.5, 3.5, 2.5, 1.5, 0.75, 0.25, 0, -0.25, -0.25, 0, 0.25,
                    0.75, 1.25, 1.75, 2, 2, 1.75, 1.5, 1.25, 1.25, 1.5, 1.75, 2, 2.25, 2.5, 2.75, 3]
        case .podcast:
            return [-6, -6, -5.5, -5, -4, -3, -2, -1, 0, 0.5, 1, 1.75, 2.5, 3, 3.25,
                    3.5, 3.5, 3.25, 3, 2.5, 2, 1.5, 1, 0.5, 0, -0.5, -1.5, -2.5, -3.5, -4, -4]
        case .loudness:
            return [6.5, 6.5, 6, 5.25, 4.25, 3, 1.75, 0.75, 0, -0.5, -0.75, -1, -1, -0.75, -0.5,
                    -0.25, 0, 0.25, 0.5, 1, 1.75, 2.5, 3.25, 4, 4.75, 5.25, 5.75, 6, 6.25, 6.5, 6.5]
        case .custom:
            return nil
        }
    }
}
