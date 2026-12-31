import Foundation

/// 위성 거품 도움말. AppKit 도움말(`.help`)은 앱이 비활성이면 뜨지 않아(실기 2026-11-06, 거품 경계를 6 pt 넓혀도 마찬가지) 앱이 직접 그린다.
/// 컨트롤러가 포인터를 옮길 때마다 포인터 아래 거품(`SatelliteLayout.index`)을 알리면, 같은 거품 위에 `dwell` 초 머문 뒤 그 거품 도움말을 보인다.
/// 거품을 떠나면 바로 숨는다. 시각은 단조 증가하는 초(`systemUptime`).
public struct SatelliteTooltip: Sendable {
    private var hovered: ActivityKind?
    private var since: TimeInterval = 0

    public init() {}

    /// 포인터가 `kind` 거품 위에 있다(nil = 거품 밖). 다른 거품으로 옮기면 머문 시간을 새로 잰다. 바뀌었으면 true.
    @discardableResult
    public mutating func pointer(over kind: ActivityKind?, at now: TimeInterval) -> Bool {
        guard kind != hovered else { return false }
        hovered = kind
        since = now
        return true
    }

    /// `now` 에 도움말을 보일 거품.
    public func shown(at now: TimeInterval) -> ActivityKind? {
        guard let hovered, now - since >= Self.dwell else { return nil }
        return hovered
    }

    /// 거품 위에서 아직 머무는 중이면 도움말이 뜰 때까지 남은 초. 거품 밖이거나 이미 떴으면 nil.
    public func untilShown(at now: TimeInterval) -> TimeInterval? {
        guard hovered != nil else { return nil }
        let left = since + Self.dwell - now
        return left > 0 ? left : nil
    }

    /// 거품 도움말 글자(손쉬운 사용 이름도 같다). 잠자기 방지는 `now` 기준 남은 시간(분 올림) 또는 무기한.
    /// Claude 는 활동이 실어 온 요약(`detail`). 위성 종류가 아니면 nil.
    public static func text(for activity: LiveActivity, now: Date) -> String? {
        switch activity.kind {
        case .camera: String(localized: "카메라 사용 중")
        case .microphone: String(localized: "마이크 사용 중") + (activity.detail.map { " · " + $0 } ?? "")
        case .caffeine:
            String(localized: "잠자기 방지 · ") + (activity.expiresAt.map { KeepAwake.durationText($0.timeIntervalSince(now)) + String(localized: " 남음") } ?? String(localized: "무기한"))
        case .timer:
            activity.expiresAt.map { String(localized: "타이머 · ") + KeepAwake.durationText($0.timeIntervalSince(now)) + String(localized: " 남음") }
        case .claude, .gemini, .gpt: activity.detail
        default: nil
        }
    }
}

// MARK: - 값

extension SatelliteTooltip {
    /// 거품 위에 이만큼 머물면 뜬다(초).
    public static let dwell: TimeInterval = 0.5
    /// 노치 높이 줄 아래 끝과 도움말 위 끝 사이(pt).
    public static let gap: CGFloat = 4
    /// 글자 크기와 캡슐 안 여백(pt).
    public static let fontSize: CGFloat = 11
    public static let horizontalPadding: CGFloat = 8
    public static let verticalPadding: CGFloat = 3
    /// 나타날 때 페이드(초). 사라질 때는 바로, 동작 줄이기에서는 둘 다 바로.
    public static let fadeIn: TimeInterval = 0.12
}
