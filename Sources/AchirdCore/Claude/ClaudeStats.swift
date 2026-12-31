import Foundation
import Observation

/// 개발자 화면에 보일 Claude 연동 숫자. 횟수와 지연만 담는다(명령·질문·경로 같은 내용은 없다).
@MainActor @Observable
public final class ClaudeStats {
    /// 출처별로 받은 것. `fileEvents` 는 세션 파일을 다시 읽은 횟수(파일 감시·2초 폴링마다 하나, 바뀐 것이 없어도 센다).
    public internal(set) var hookEvents = 0
    public internal(set) var modEvents = 0
    public internal(set) var fileEvents = 0
    /// 요청 결과. `elsewhere` = 다른 곳에서 답함·세션 끝남·훅 연결 끊김·노치 페이지를 숨겨 닫힘, `timeout` = 노치가 먼저 포기함.
    public internal(set) var notchAllow = 0
    public internal(set) var notchDeny = 0
    public internal(set) var answered = 0
    public internal(set) var elsewhere = 0
    public internal(set) var timeout = 0
    /// 요청을 받고 카드가 처음 보일 때까지(ms). 최근 `latencyWindow` 개만.
    public private(set) var cardLatenciesMs: [Int] = []

    public init() {}

    /// 짝수 개면 가운데 둘의 평균. 잰 것이 없으면 nil.
    public var medianCardLatencyMs: Int? {
        guard !cardLatenciesMs.isEmpty else { return nil }
        let sorted = cardLatenciesMs.sorted()
        let mid = sorted.count / 2
        return sorted.count.isMultiple(of: 2) ? (sorted[mid - 1] + sorted[mid]) / 2 : sorted[mid]
    }

    func recordCardLatency(ms: Int) {
        cardLatenciesMs.append(ms)
        if cardLatenciesMs.count > Self.latencyWindow { cardLatenciesMs.removeFirst() }
    }

    static let latencyWindow = 100
}
