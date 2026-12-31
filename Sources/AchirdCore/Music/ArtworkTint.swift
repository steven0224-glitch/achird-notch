// Adapted from TheBoredTeam/boring.notch @b7611bb boringNotch/extensions/NSImage+Extensions.swift (GPL-3.0)
//   — `averageColor`: 픽셀 평균, 세 채널 모두 0.03 미만이면 회색 0.5, HSB 밝기 0.5 미만이면 색상을 두고 0.5 로 올림.
//   `ensureMinimumBrightness`: 휘도(0.2126/0.7152/0.0722) 기준 최소 밝기 0.6(글자)·0.8(진행 막대, NotchHomeView.swift).
//   바꾼 점: 전체 픽셀 대신 32×32 로 줄여 평균, 투명 픽셀 제외, 이미 밝은 색은 어둡게 하지 않음, 곱해도 모자라면 흰색을 섞음.

import CoreGraphics

/// sRGB 0…1 색. AchirdCore 는 SwiftUI 를 모르므로 뷰가 `Color` 로 옮긴다.
public struct TintColor: Equatable, Sendable {
    public var red: Double
    public var green: Double
    public var blue: Double

    public init(red: Double, green: Double, blue: Double) {
        self.red = red
        self.green = green
        self.blue = blue
    }

    /// 상대 휘도(Rec. 709 계수, sRGB 값 그대로).
    public var luminance: Double { 0.2126 * red + 0.7152 * green + 0.0722 * blue }
    /// HSB 밝기 = 가장 밝은 채널.
    public var brightness: Double { max(red, green, blue) }
}

/// 앨범아트 평균색으로 음악 카드의 진행 막대·아티스트·시간 글자 색을 정한다.
public enum ArtworkTint {
    /// 평균을 내기 전에 줄이는 한 변 크기.
    public static let sampleSide = 32
    /// 아티스트·시간 글자의 최소 휘도.
    public static let textLuminance = 0.6
    /// 진행 막대·날개 막대의 최소 휘도.
    public static let barLuminance = 0.8

    /// 이미지를 `sampleSide` 정사각형으로 줄여 그린 뒤 평균색. 그릴 수 없거나 전부 투명이면 nil.
    public static func average(of image: CGImage) -> TintColor? {
        let side = sampleSide
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                                  space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .medium
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
        guard let data = ctx.data else { return nil }
        let bytes = data.bindMemory(to: UInt8.self, capacity: side * side * 4)
        return average(rgba: Array(UnsafeBufferPointer(start: bytes, count: side * side * 4)))
    }

    /// 미리 곱한(premultiplied) RGBA8 버퍼의 평균색. 알파로 가중해 투명 픽셀은 세지 않는다. 비었거나 전부 투명이면 nil.
    public static func average(rgba: [UInt8]) -> TintColor? {
        guard rgba.count >= 4, rgba.count % 4 == 0 else { return nil }
        var r = 0, g = 0, b = 0, a = 0
        for i in stride(from: 0, to: rgba.count, by: 4) {
            r += Int(rgba[i]); g += Int(rgba[i + 1]); b += Int(rgba[i + 2]); a += Int(rgba[i + 3])
        }
        guard a > 0 else { return nil }
        // 미리 곱한 값의 합 ÷ 알파 합 = 알파 가중 평균(0…1).
        let total = Double(a)
        return TintColor(red: Double(r) / total, green: Double(g) / total, blue: Double(b) / total)
    }

    /// 검은 노치 위에 쓸 강조색. 거의 검정이면 회색 0.5, HSB 밝기 0.5 미만이면 0.5 로 올린다.
    public static func accent(_ average: TintColor) -> TintColor {
        let floor = 0.5
        if average.red < 0.03 && average.green < 0.03 && average.blue < 0.03 {
            return TintColor(red: floor, green: floor, blue: floor)
        }
        // boringNotch 의 "밝기 → 0.5, 채도 × 밝기/0.5" 는 HSV 에서 세 채널에 같은 값(0.5 − 최대)을 더하는 것과 같다.
        let lift = floor - average.brightness
        guard lift > 0 else { return average }
        return TintColor(red: average.red + lift, green: average.green + lift, blue: average.blue + lift)
    }

    /// 휘도가 `target` 보다 낮으면 올린다(이미 밝으면 그대로). 먼저 채널을 같은 비율로 곱하고, 1 에 막혀 모자라면 흰색을 섞는다.
    public static func ensuringLuminance(_ color: TintColor, atLeast target: Double) -> TintColor {
        let current = color.luminance
        guard current < target else { return color }
        var c = color
        if current > 0 {
            let scale = target / current
            c = TintColor(red: min(c.red * scale, 1), green: min(c.green * scale, 1), blue: min(c.blue * scale, 1))
        }
        let l = c.luminance
        guard l < target, l < 1 else { return c }
        // 흰색으로 t 만큼 섞으면 휘도는 l + (1 − l)·t.
        let t = (target - l) / (1 - l)
        return TintColor(red: c.red + (1 - c.red) * t, green: c.green + (1 - c.green) * t, blue: c.blue + (1 - c.blue) * t)
    }
}
