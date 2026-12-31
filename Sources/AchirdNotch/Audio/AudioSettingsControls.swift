import AchirdCore
import AppKit
import SwiftUI

extension AudioTransport {
    /// 장치 줄·메뉴의 연결 방식 아이콘.
    var symbol: String {
        switch self {
        case .builtIn: "laptopcomputer"
        case .bluetooth: "headphones"
        case .usb: "cable.connector"
        case .hdmi, .displayPort: "tv"
        case .airPlay: "airplayaudio"
        case .thunderbolt: "bolt"
        case .aggregate: "square.stack.3d.up"
        case .virtual: "waveform"
        case .other: "hifispeaker"
        }
    }
}

/// 앱 아이콘. 웹 콘텐츠 묶음은 `safari` 기호, 번들을 못 찾으면 일반 앱 기호.
struct AudioAppIcon: View {
    let ownerID: String

    var body: some View {
        if ownerID == AudioApps.webContentID {
            Image(systemName: "safari").font(.system(size: 12)).foregroundStyle(.secondary)
        } else if let image = AudioAppIcons.icon(for: ownerID) {
            Image(nsImage: image).resizable().scaledToFit()
        } else {
            Image(systemName: "app").font(.system(size: 12)).foregroundStyle(.secondary)
        }
    }
}

@MainActor
private enum AudioAppIcons {
    /// 못 찾은 번들도 nil 로 기억해 다시 그릴 때마다 찾지 않는다.
    private static var cache: [String: NSImage?] = [:]

    static func icon(for bundleID: String) -> NSImage? {
        if let hit = cache[bundleID] { return hit }
        let image = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID).map {
            NSWorkspace.shared.icon(forFile: $0.path)
        }
        cache[bundleID] = image
        return image
    }
}

/// 31밴드 게인 꺾은선(±15 dB 를 높이 전체로). 바뀌면 옛 곡선과 겹쳐 사라지고, 동작 줄이기면 바로 바꾼다.
struct AudioEQCurve: View {
    let gains: [Double]
    let enabled: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            ZStack {
                Path { p in
                    p.move(to: CGPoint(x: 2, y: size.height / 2))
                    p.addLine(to: CGPoint(x: size.width - 2, y: size.height / 2))
                }
                .stroke(.secondary.opacity(contrast == .increased ? 0.65 : 0.35), lineWidth: 0.5)
                curve(in: size)
                    .stroke(Color.primary.opacity(enabled ? (contrast == .increased ? 1 : 0.88) : (contrast == .increased ? 0.55 : 0.38)),
                            style: StrokeStyle(lineWidth: contrast == .increased ? 1.6 : 1.2, lineJoin: .round))
                    .id(gains)
                    .transition(.opacity)
            }
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: gains)
        }
    }

    private func curve(in size: CGSize) -> Path {
        Path { p in
            guard gains.count > 1 else { return }
            let span = AudioEQ.gainRange.upperBound
            let inset: CGFloat = 2
            let w = size.width - inset * 2
            let h = size.height - inset * 2
            for (i, g) in gains.enumerated() {
                let point = CGPoint(x: inset + w * CGFloat(i) / CGFloat(gains.count - 1),
                                    y: inset + h / 2 - CGFloat(min(max(g / span, -1), 1)) * h / 2)
                if i == 0 { p.move(to: point) } else { p.addLine(to: point) }
            }
        }
    }
}
