import AchirdCore
import SwiftUI

/// 오래 걸리는 작업(글자 추출·용량 줄이기·설치 등, Task 14–16)의 진행 라이브 액티비티.
/// `begin` 으로 시작하고 `update` 로 진행률(모르면 nil)을 바꾸며 `end` 로 끝낸다. 같은 id 의 `begin` 은 제목을 바꾼다.
/// `finish` 는 진행 표시를 결과(성공·실패) 표시로 바꿔 몇 초 보여 준 뒤 스스로 `end` 한다.
@MainActor
final class TaskProgressCenter: ActivitySource {
    static let faceScanID = "face-test"
    private struct Entry {
        var title: String
        var fraction: Double?
        /// 끝난 작업의 결과 표시. nil 이면 아직 진행 중.
        var outcome: Outcome?
        /// 한도처럼 퍼센트를 알리는 결과면 고리로 보인다.
        var percent: Double?
    }

    /// `notice` = 작업 결과가 아닌 알림. SF Symbol 이름을 그대로 보인다.
    enum Outcome { case success, failure, notice(symbol: String) }

    /// 시작 순서. 날개에는 가장 먼저 시작해 아직 안 끝난 작업이 보인다.
    private var order: [String] = []
    private var entries: [String: Entry] = [:]
    /// 결과 표시의 차례. 동시에 온 결과(두 세션이 함께 끝남·한도 두 개)가 하나씩 보인다.
    private var results = ResultQueue()
    private var resultTimer: Task<Void, Never>?

    func begin(_ id: String, title: String) {
        if entries[id] == nil { order.append(id) }
        entries[id] = Entry(title: title, fraction: nil)
        results.remove(id, now: .now)
        scheduleResultEnd()
        changed()
    }

    /// 진행 표시를 결과 표시로 바꾸고 `seconds` 뒤에 내린다. 앞에 다른 결과가 있으면 그 뒤에 보인다. 그 사이 같은 id 로 `begin` 하면 새 작업이 이긴다.
    func finish(_ id: String, title: String, outcome: Outcome = .success, percent: Double? = nil, seconds: TimeInterval = 2.5) {
        if entries[id] == nil { order.append(id) }
        entries[id] = Entry(title: title, fraction: nil, outcome: outcome, percent: percent)
        results.add(id, seconds: seconds, now: .now)
        scheduleResultEnd()
        changed()
    }

    private func scheduleResultEnd() {
        resultTimer?.cancel()
        guard let id = results.ids.first, let deadline = results.deadline else { return }
        resultTimer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(max(0, deadline.timeIntervalSinceNow)))
            guard !Task.isCancelled else { return }
            self?.end(id)
        }
    }

    func update(_ id: String, fraction: Double?) {
        // 이미 끝난(결과 표시 중인) 작업의 늦은 진행률은 무시한다.
        guard let entry = entries[id], entry.outcome == nil else { return }
        entries[id]?.fraction = fraction.map { min(max($0, 0), 1) }
        changed()
    }

    func end(_ id: String) {
        guard entries.removeValue(forKey: id) != nil else { return }
        order.removeAll { $0 == id }
        results.remove(id, now: .now)
        scheduleResultEnd()
        changed()
    }

    var activities: [LiveActivity] {
        // 몇 초만 보이는 결과가 먼저다. 진행 중인 작업에 가리면 못 보고 사라진다.
        let shown = results.ids
        return (shown + order.filter { entries[$0]?.outcome == nil }).map {
            LiveActivity(kind: .taskProgress, id: $0, expiresAt: $0 == shown.first ? results.deadline : nil)
        }
    }

    /// 왼쪽 진행·결과 아이콘, 오른쪽 제목. 오른쪽 날개는 제목 길이에 맞춰지고 상한을 넘으면 말줄임된다.
    func makeWingsView(for activity: LiveActivity) -> NotchWings {
        let entry = entries[activity.id] ?? Entry(title: "", fraction: nil)
        let label = entry.fraction.map { "\(entry.title) \(Int(($0 * 100).rounded()))%" } ?? entry.title
        return NotchWings(
            leading: TaskProgressIcon(fraction: entry.fraction, outcome: entry.outcome, percent: entry.percent),
            trailing: Text(entry.title)
                .lineLimit(1)
                .truncationMode(.tail)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.white)
                .accessibilityLabel(label))
    }

    private func changed() { NotificationCenter.default.post(name: .achirdActivitiesChanged, object: nil) }
}

private struct TaskProgressIcon: View {
    let fraction: Double?
    let outcome: TaskProgressCenter.Outcome?
    let percent: Double?

    var body: some View {
        Group { if let percent { GaugeRing(percent: percent, color: percent >= 95 ? .red : .orange, size: 18, symbol: "exclamationmark") } else { icon } }
            .font(.system(size: 11, weight: .semibold))
            .accessibilityHidden(true)
    }

    @ViewBuilder private var icon: some View {
        switch outcome {
        case .success: SuccessCheck(size: 13)
        case .failure: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.yellow)
        case .notice(let symbol): Image(systemName: symbol).symbolRenderingMode(.multicolor)
        case nil:
            Group {
                if let fraction {
                    ProgressView(value: fraction).progressViewStyle(.circular)
                } else {
                    ProgressView().progressViewStyle(.circular)
                }
            }
            .controlSize(.mini)
            .tint(.white)
        }
    }
}
