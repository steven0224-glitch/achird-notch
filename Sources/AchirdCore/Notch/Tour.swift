import Foundation

/// 처음 켠 사람이 노치에서 직접 해 보는 단계. 순서가 곧 진행 순서다.
public enum TourStep: Int, CaseIterable, Sendable {
    /// 포인터를 올려 펼치기.
    case open
    /// 페이지 넘기기.
    case turn
    /// 파일을 놓아 선반에 담기.
    case drop
    /// 띄울 AI 고르기.
    case agents
    /// 띄울 카드 고르기.
    case cards

    /// 페이지를 가리고 안내만 보이는 단계. 고르는 동안 페이지가 바뀌어도 단추 자리가 움직이지 않는다.
    public var coversPages: Bool { self != .turn && self != .drop }
    /// 해내면 저절로 넘어가는 단계. 고르는 단계는 "다음"을 눌러야 넘어간다.
    public var advancesWhenDone: Bool { self == .open || self == .turn || self == .drop }
}

public struct Tour: Equatable, Sendable {
    public let steps: [TourStep]
    public private(set) var index = 0
    /// 지금 단계를 해냈다(체크를 보이는 짧은 동안).
    public private(set) var isDone = false
    /// 가장 멀리 간 단계.
    private var furthest = 0

    /// 넘길 페이지가 없거나 파일을 받지 않게 해 두었으면 그 단계를 뺀다.
    public init(canTurn: Bool = true, canDrop: Bool = true) {
        steps = TourStep.allCases.filter { ($0 != .turn || canTurn) && ($0 != .drop || canDrop) }
    }

    public var step: TourStep { steps[index] }
    public var isFirst: Bool { index == 0 }
    public var isLast: Bool { index == steps.count - 1 }
    /// 지난 단계를 다시 보는 중. 다시 해도 저절로 넘어가지 않는다.
    public var isReviewing: Bool { index < furthest }

    /// 사용자가 무언가를 해냈다. 지금 단계의 일이고 처음일 때만 참.
    public mutating func did(_ action: TourStep) -> Bool {
        guard action == step, !isDone, step.advancesWhenDone else { return false }
        isDone = true
        return true
    }

    /// 다음 단계로 간다. 마지막 단계였으면 거짓.
    public mutating func advance() -> Bool {
        guard !isLast else { return false }
        index += 1
        furthest = max(furthest, index)
        isDone = false
        return true
    }

    public mutating func goBack() {
        guard !isFirst else { return }
        index -= 1
        isDone = false
    }
}

/// 둘러보기를 저절로 띄울지. 설정이 저장된 적 없는 맥에서만 띄우고, 끝내거나 건너뛸 때까지 다음 실행에도 다시 띄운다.
public struct TourMemory {
    private let defaults: UserDefaults
    private static let key = "TourPending"

    /// 설정을 읽거나 쓰기 전에 만들어야 처음 켠 맥을 알아본다.
    public init(defaults: UserDefaults = .standard, settingsKey: String = "AppSettings.v1") {
        self.defaults = defaults
        if defaults.object(forKey: Self.key) == nil {
            defaults.set(defaults.data(forKey: settingsKey) == nil, forKey: Self.key)
        }
    }

    public var isPending: Bool { defaults.bool(forKey: Self.key) }
    public func finish() { defaults.set(false, forKey: Self.key) }
}
