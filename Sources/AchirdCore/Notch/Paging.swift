import CoreGraphics

/// 기본 배치는 같은 작업의 위젯끼리, 사용자 배치는 지정한 순서대로 한 페이지를 채운다.
public func paginate(_ widgets: [WidgetID], widths: [WidgetID: CGFloat],
                     available: CGFloat, spacing: CGFloat, groupByTask: Bool = false) -> [[WidgetID]] {
    if groupByTask {
        let place = Dictionary(widgets.enumerated().map { ($1, $0) }, uniquingKeysWith: min)
        let groups = WidgetID.defaultPages.map { $0.filter { place[$0] != nil } }.filter { !$0.isEmpty }
        return groups.sorted { place[$0[0]]! < place[$1[0]]! }.flatMap { group in
            paginate(group, widths: widths, available: available, spacing: spacing)
        }
    }
    var pages: [[WidgetID]] = []
    var used: CGFloat = 0
    for w in widgets {
        let width = widths[w] ?? 0
        if !pages.isEmpty, used + spacing + width <= available {
            pages[pages.count - 1].append(w)
            used += spacing + width
        } else {
            pages.append([w])
            used = width
        }
    }
    return pages
}

public func initialPage(for activity: ActivityKind?, pages: [[WidgetID]]) -> Int {
    let target: WidgetID
    switch activity {
    case .music, .musicPeek, .earphone: target = .music
    case .power, .batteryLow: target = .battery
    case .fileDrag, .taskProgress: target = .shelf
    case .tempAlert: target = .system
    case .claude: target = .claude
    case .gemini: target = .gemini
    case .gpt: target = .gpt
    case nil, .camera, .microphone, .caffeine, .timer: return 0 // 맞는 위젯이 없다.
    }
    return pages.firstIndex { $0.contains(target) } ?? 0
}

/// 노치를 다시 펼칠 때 돌아갈, 마지막으로 보던 위젯의 페이지. 알림이 떠 있으면 그 알림의 페이지가 먼저라 nil 이다.
public func reopeningPage(last: WidgetID?, activity: ActivityKind?, pages: [[WidgetID]]) -> Int? {
    switch activity {
    case .taskProgress, .batteryLow, .tempAlert, .fileDrag: nil
    default: last.flatMap { id in pages.firstIndex { $0.contains(id) } }
    }
}

/// 한 번 넘기면 이웃 한 곳으로 간다. 첫 페이지의 이전은 마지막, 마지막의 다음은 첫 페이지다.
public func adjacentPage(to page: Int, step: Int, count: Int) -> Int {
    guard count > 1 else { return 0 }
    let next = min(max(page, 0), count - 1) + step.signum()
    return next < 0 ? count - 1 : next % count
}

/// 펼친 동안 돌릴(`start`) 위젯: 보이는 페이지의 위젯. 페이지를 끄는 동안(`drag`, 음수 = 다음 쪽)은 끌려 들어오는 이웃 페이지도.
/// 접혀 있으면 없다.
public func visibleWidgets(pages: [[WidgetID]], page: Int, drag: CGFloat?, expanded: Bool) -> [WidgetID] {
    guard expanded, pages.indices.contains(page) else { return [] }
    guard let drag, drag != 0, pages.count > 1 else { return pages[page] }
    let neighbour = adjacentPage(to: page, step: drag < 0 ? 1 : -1, count: pages.count)
    return pages[page] + pages[neighbour]
}

/// 펼친 노치의 지금 페이지(끌기 중이면 끌기 전 페이지)에 그 위젯이 있다. Claude 승인 카드가 "보인다"는 기준(§5.5.1 붙잡기, R19 무장).
public func currentPageShows(_ id: WidgetID, pages: [[WidgetID]], page: Int, expanded: Bool) -> Bool {
    expanded && pages.indices.contains(page) && pages[page].contains(id)
}
