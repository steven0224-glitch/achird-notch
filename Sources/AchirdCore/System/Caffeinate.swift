// Adapted from Ebullioscopic/Atoll @b685d25 DynamicIsland/models/Constants.swift (GPL-3.0) — 기간 목록(`CaffeinateDuration`: 15·30분, 1·2·4시간, 무기한)
// Adapted from cshariq/Sapphire @45341a6 Sapphire/Notch/NotchExpandedChrome.swift (AGPL-3.0) — 메뉴 구성(기간들 + 무기한, 켜져 있을 때만 끄기). 코드는 새로 썼다.
import Foundation
import IOKit.pwr_mgt
import Observation

/// 잠자기 방지 상태. `until` 의 시각이 지나면 꺼진 것으로 본다.
public enum KeepAwake: Equatable, Sendable {
    case off
    case until(Date)
    case indefinitely

    /// 메뉴·설정에서 고르는 기간(초). nil = 무기한.
    public static let choices: [TimeInterval?] = [15 * 60, 30 * 60, 3600, 2 * 3600, 4 * 3600, nil]

    public func isOn(at now: Date) -> Bool {
        switch self {
        case .off: false
        case .until(let end): end > now
        case .indefinitely: true
        }
    }

    /// 시한이 도는 동안의 남은 초. 꺼졌거나 지났거나 무기한이면 nil.
    public func remaining(at now: Date) -> TimeInterval? {
        guard case .until(let end) = self, end > now else { return nil }
        return end.timeIntervalSince(now)
    }

    /// 기간(nil = 무기한)을 고른 뒤 상태: 시한이 남아 있으면 그 끝에 더하고(연장), 꺼졌거나 지났거나 무기한이면 지금부터.
    public func choosing(_ duration: TimeInterval?, now: Date) -> KeepAwake {
        guard let duration else { return .indefinitely }
        if remaining(at: now) != nil, let end = endsAt { return .until(end.addingTimeInterval(duration)) }
        return .until(now.addingTimeInterval(duration))
    }

    public var endsAt: Date? {
        if case .until(let end) = self { end } else { nil }
    }

    /// 켜져 있는 동안의 라이브 액티비티. 시한이면 끝나는 시각에 만료된다(꺼지기 전에도 날개에서 내려간다).
    public var activity: LiveActivity? {
        self == .off ? nil : LiveActivity(kind: .caffeine, id: "caffeine", expiresAt: endsAt)
    }

    /// 메뉴 제목 뒤에 붙는 상태: "42분 남음"·"무기한". 꺼져 있으면 nil.
    public func statusText(at now: Date) -> String? {
        if self == .indefinitely { return String(localized: "무기한") }
        return remaining(at: now).map { Self.durationText($0) + String(localized: " 남음") }
    }

    /// 기간 항목 이름. 시한이 도는 동안은 연장이라 "+15분".
    public func choiceTitle(_ duration: TimeInterval?, now: Date) -> String {
        guard let duration else { return String(localized: "무기한") }
        return (remaining(at: now) == nil ? "" : "+") + Self.durationText(duration)
    }

    /// 기간·남은 시간 글자. 분은 올림이라 끝나기 직전까지 "1분"이다. 경계의 부동소수 오차로 한 칸 뛰지 않게 초를 먼저 반올림한다.
    public static func durationText(_ seconds: TimeInterval) -> String {
        let minutes = Int((max(0, seconds).rounded() / 60).rounded(.up))
        let (h, m) = minutes.quotientAndRemainder(dividingBy: 60)
        switch (h, m) {
        case (0, _): return String(localized: "\(m)분")
        case (_, 0): return String(localized: "\(h)시간")
        default: return String(localized: "\(h)시간 \(m)분")
        }
    }
}

/// 잠자기를 막는 assertion. 실제는 IOKit, 시험은 가짜.
public protocol SleepAssertion: Sendable {
    /// 잡으면 id, 못 잡으면 nil.
    func create() -> UInt32?
    func release(_ id: UInt32)
}

/// `PreventUserIdleDisplaySleep`: 화면이 저절로 꺼지지 않고, 그동안 맥도 유휴 잠자기에 들지 않는다.
/// 이 프로세스가 잡으므로 앱이 어떻게 끝나든 시스템이 푼다. 덮개를 닫은 잠자기(클램셸)는 막지 않는다.
public struct HostSleepAssertion: SleepAssertion {
    /// `pmset -g assertions` 에 보이는 진단 식별자. ASCII 가 아니면 `named: ""` 로 찍혀 ASCII 로 둔다(한국어는 설명에).
    public static let name = "achird notch keep-awake"
    static let details = String(localized: "achird notch 잠자기 방지")

    public init() {}

    public func create() -> UInt32? {
        var id = IOPMAssertionID(0)
        let result = IOPMAssertionCreateWithDescription(kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString,
                                                        Self.name as CFString, Self.details as CFString,
                                                        nil, nil, 0, nil, &id)
        return result == kIOReturnSuccess ? id : nil
    }

    public func release(_ id: UInt32) { IOPMAssertionRelease(id) }
}

/// 메뉴·설정에서 고른 기간 동안 맥을 깨워 둔다. 시한이 지나면 스스로 끈다. 노치 숨기기와는 무관하다.
@MainActor @Observable
public final class Caffeinate {
    public private(set) var state: KeepAwake = .off

    @ObservationIgnored private let assertion: any SleepAssertion
    @ObservationIgnored private let now: @Sendable () -> Date
    @ObservationIgnored private let log: (String, [String: String]) -> Void
    @ObservationIgnored private var assertionID: UInt32?
    @ObservationIgnored private var expiry: Task<Void, Never>?

    public init(assertion: any SleepAssertion = HostSleepAssertion(), now: @escaping @Sendable () -> Date = Date.init,
                log: @escaping (String, [String: String]) -> Void = { _, _ in }) {
        self.assertion = assertion
        self.now = now
        self.log = log
    }

    /// 기간(초, nil = 무기한)을 골라 켜거나 늘린다(`KeepAwake.choosing`). assertion 을 못 잡으면 꺼진 채 false.
    @discardableResult
    public func choose(_ duration: TimeInterval?) -> Bool {
        if assertionID == nil {
            guard let id = assertion.create() else {
                log("fail", [:])
                return false
            }
            assertionID = id
        }
        state = state.choosing(duration, now: now())
        log("on", ["minutes": duration.map { String(Int($0 / 60)) } ?? "indefinite"])
        scheduleExpiry()
        return true
    }

    /// assertion 을 놓고 끈다. 꺼져 있으면 아무 일도 없다.
    public func stop() {
        expiry?.cancel()
        expiry = nil
        guard let id = assertionID else { return }
        assertion.release(id)
        assertionID = nil
        state = .off
        log("off", [:])
    }

    /// 시한이 지났으면 끈다. 아직이면 끝나는 시각에 다시 본다(시계가 바뀌어 타이머가 일찍 깨도 맞게).
    public func expireIfNeeded() {
        guard case .until(let end) = state else { return }
        if end <= now() { stop() } else { scheduleExpiry() }
    }

    private func scheduleExpiry() {
        expiry?.cancel()
        guard let end = state.endsAt else {
            expiry = nil
            return
        }
        // Task.sleep 은 연속 시계라 맥이 잠든 동안에도 흐른다. 깬 뒤 지난 시한은 바로 끈다.
        let delay = max(0, end.timeIntervalSince(now()))
        expiry = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            self?.expireIfNeeded()
        }
    }
}
