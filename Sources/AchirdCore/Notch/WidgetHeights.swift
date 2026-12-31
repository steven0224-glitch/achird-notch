import CoreGraphics

/// 위젯 카드가 지금 보이는 내용에 맞는 높이. 값은 각 카드와 같은 글꼴·간격의 뷰를 NSHostingView.fittingSize 로
/// 잰 것(2026-11-06, 창·화면 캡처 없이). 컨트롤러가 펼칠 때 골라 페이지 크기를 맞추고, 펼친 동안에는 커지기만 한다.
public enum WidgetHeights {
    /// 왼쪽 표지와 오른쪽 재생 정보에 필요한 높이.
    public static func music(hasSong: Bool, hasDuration: Bool, showsLyrics: Bool = false) -> CGFloat {
        guard hasSong else { return 80 }
        if hasDuration && showsLyrics { return 194 }
        return hasDuration || showsLyrics ? 178 : 162
    }

    public static let musicLyricsHeight: CGFloat = 54

    /// 정보 없음(한 줄) · 큰 % + 상태 + 세 줄 · 연결 중이면 어댑터 줄 하나 더.
    /// `detailed` 는 그래프 옆에 자세한 값 목록이 있는 넓은 카드.
    public static func battery(hasInfo: Bool, pluggedIn: Bool, detailed: Bool = false) -> CGFloat {
        guard hasInfo else { return 37 }
        if detailed { return 168 }
        return pluggedIn ? 143 : 127
    }

    /// 머리 줄 + 4열 격자(폭 268 − 여백 12 = 256 에 60 pt 칸 4개). 비면 안내, 두 줄을 넘으면 두 줄 높이에서 안쪽 스크롤.
    public static func shelf(itemCount: Int) -> CGFloat {
        guard itemCount > 0 else { return 80 }
        let rows = min((itemCount + shelfColumns - 1) / shelfColumns, 2)
        return 87 + CGFloat(rows - 1) * 56
    }

    /// 머리 줄 + 항목 줄(18) 최대 6개. 비면 안내 한 줄.
    public static func clipboard(itemCount: Int) -> CGFloat {
        guard itemCount > 0 else { return 47 }
        return 33 + 18 * CGFloat(min(itemCount, 6))
    }

    /// 예보가 있으면 머리 + 현재 + 시간별. 없으면 불러오는 중(한 줄) 또는 오류(두 줄까지).
    /// 닷새 예보는 구분선(위아래 9)과 `weatherDayHeight` 줄을 더한다.
    public static func weather(hasForecast: Bool, hasError: Bool, days: Int = 0) -> CGFloat {
        hasForecast ? 147 + (days > 0 ? 17 + CGFloat(days) * weatherDayHeight : 0) : (hasError ? 75 : 61)
    }

    public static let weatherDayHeight: CGFloat = 17

    /// 위아래 여백 10·10 + 줄 14 + 줄 간격 2. 그래프가 있으면 줄 위에 62, 줄과의 간격 8.
    public static func system(visibleRows: Int, graphs: Bool = false) -> CGFloat {
        let rows = max(CGFloat(visibleRows) * 16 - 2, 0)
        return 20 + rows + (graphs ? systemGraphHeight + (rows > 0 ? systemGraphSpacing : 0) : 0)
    }
    public static let systemGraphHeight: CGFloat = 62
    public static let systemGraphSpacing: CGFloat = 8

    /// 이름은 페이지 제목이 이미 말한다. 용량을 읽으면 막대·설명까지, 못 읽으면 안내 한 줄. 종류별로 나누면 많이 쓰는 셋이 두 줄 들어간다.
    public static func storage(hasCapacity: Bool, hasKinds: Bool = false) -> CGFloat { hasCapacity ? (hasKinds ? 130 : 99) : 82 }

    /// 위아래 여백 10·10, 줄 간격 6, 장치 줄 18. 꺼짐은 + 단추 22, 권한은 + 안내 14 + 단추 22, 막힌 장치는 + 안내 두 줄 28,
    /// 준비는 + 앱 목록(줄 22·간격 2, 4줄까지 키우고 넘치면 안쪽 스크롤, 없으면 안내 14) + EQ 줄 22 + 공간 효과 줄 22.
    /// Sapphire 경고는 어느 상태든 장치 줄 아래 한 줄(14) 더.
    /// 오디오 뷰는 아래 `audio…` 값으로 칸 높이를 고정해 그리므로 이 계산과 화면이 같다.
    public static func audio(state: AudioPageState, rows: Int, sapphireWarning: Bool = false) -> CGFloat {
        let s = audioSpacing
        let body: CGFloat
        switch state {
        case .off: body = s + audioControlHeight
        case .needsPermission: body = s + audioNoticeHeight + s + audioControlHeight
        case .unsupportedDevice: body = s + audioBlockedNoticeHeight
        case .ready: body = s + audioListHeight(rows: rows) + s + audioControlHeight + s + audioControlHeight
        }
        return 2 * audioPadding + audioDeviceRowHeight + (sapphireWarning ? s + audioNoticeHeight : 0) + body
    }

    /// 앱 목록 칸: 줄 `audioVisibleRows` 개까지(줄 사이 간격 포함), 줄이 없으면 안내 한 줄.
    public static func audioListHeight(rows: Int) -> CGFloat {
        let n = CGFloat(min(max(rows, 0), audioVisibleRows))
        return n > 0 ? audioRowHeight * n + audioRowSpacing * (n - 1) : audioNoticeHeight
    }

    public static let audioPadding: CGFloat = 10
    public static let audioSpacing: CGFloat = 6
    public static let audioDeviceRowHeight: CGFloat = 18
    /// 안내 한 줄(Sapphire 경고 · 권한 안내 · 앱 없음).
    public static let audioNoticeHeight: CGFloat = 14
    /// 막힌 장치 안내 두 줄.
    public static let audioBlockedNoticeHeight: CGFloat = 28
    public static let audioRowHeight: CGFloat = 22
    public static let audioRowSpacing: CGFloat = 2
    /// 넓은 단추 · EQ 줄 · 공간 효과 줄.
    public static let audioControlHeight: CGFloat = 22

    /// 오디오 카드 앱 목록이 키우는 최대 줄 수. 넘치면 안쪽 스크롤.
    public static let audioVisibleRows = 4
    /// 오디오 카드의 가장 높은 상태(준비 · 앱 4줄 · Sapphire 경고).
    public static let audioMax: CGFloat = audio(state: .ready, rows: audioVisibleRows, sapphireWarning: true)

    /// 카드가 없으면 한도 칸 + 세션 줄(`claudeMaxRows` 줄까지, 넘으면 안쪽 스크롤, 비면 안내 한 줄).
    /// 승인·요약 카드 = 머리 · 제목 · 본문 · 단추, 질문 카드 = 머리 · 본문 · 단추. 본문 칸은 내용만큼(`body`)만 자라고
    /// 상한을 넘으면 안쪽 스크롤. `body` 를 모르면 상한으로 본다.
    /// Claude 뷰는 아래 `claude…` 값으로 칸 높이를 고정해 그리므로 이 계산과 화면이 같다.
    public static func claude(rows: Int, card: CardKind?, body: CGFloat? = nil) -> CGFloat {
        let p = 2 * claudePadding
        switch card {
        case .approval:
            return p + claudeHeaderHeight + claudeLineHeight + min(body ?? claudeBodyHeight, claudeBodyHeight)
                + claudeButtonsHeight + 3 * claudeSpacing
        case .question:
            return p + claudeHeaderHeight + min(body ?? claudeQuestionBodyHeight, claudeQuestionBodyHeight)
                + claudeButtonsHeight + 2 * claudeSpacing
        case .summary:
            return p + claudeHeaderHeight + claudeLineHeight + min(body ?? claudeSummaryBodyHeight, claudeSummaryBodyHeight)
                + claudeButtonsHeight + 3 * claudeSpacing
        case nil:
            return p + claudeLimitsHeight + claudeSpacing + claudeRowHeight * CGFloat(min(max(rows, 1), claudeMaxRows))
        }
    }

    public static let claudePadding: CGFloat = 10
    public static let claudeSpacing: CGFloat = 6
    public static let claudeHeaderHeight: CGFloat = 18
    public static let claudeLineHeight: CGFloat = 16
    public static let claudeBodyHeight: CGFloat = 64
    public static let claudeSummaryBodyHeight: CGFloat = 48
    /// 질문 글(두 줄까지) · 선택지 한 칸(이름 한 줄 + 설명 한 줄 + 위아래 여백 2·2) · 선택지 사이 간격.
    public static let claudeQuestionTextHeight: CGFloat = 30
    public static let claudeOptionHeight: CGFloat = 32
    public static let claudePlainOptionHeight: CGFloat = 18
    public static let claudeOptionSpacing: CGFloat = 2
    public static let claudeQuestionVisibleOptions = 3
    /// 질문 글 + 선택지 3줄(줄마다 앞 간격 하나) = 132.
    public static let claudeQuestionBodyHeight: CGFloat =
        claudeQuestionTextHeight + CGFloat(claudeQuestionVisibleOptions) * (claudeOptionHeight + claudeOptionSpacing)
    public static let claudeButtonsHeight: CGFloat = 26

    /// 명령·파일 본문 칸: 위아래 여백 5·5 + 줄 13. 한 줄짜리 명령에 빈 상자를 남기지 않는다.
    public static func claudeCode(lines: Int, max limit: CGFloat = claudeBodyHeight) -> CGFloat {
        min(10 + 13 * CGFloat(max(lines, 1)), limit)
    }

    /// 질문 본문 칸: 질문 한두 줄 + 앞의 선택지 3개(설명이 없으면 낮다).
    public static func claudeQuestionBody(textLines: Int, described: [Bool]) -> CGFloat {
        let text = claudeQuestionTextHeight * (textLines > 1 ? 1 : 0.5)
        return described.prefix(claudeQuestionVisibleOptions).reduce(text) {
            $0 + claudeOptionSpacing + ($1 ? claudeOptionHeight : claudePlainOptionHeight)
        }
    }

    // 승인·질문·요약 카드: 머리(제목 · 세션) · 본문 상자 · 아래 줄. 페이지 상한(`claudeReadingHeight`)을 넘지 않는다.
    public static let cardPadding: CGFloat = 10
    public static let cardSpacing: CGFloat = 10
    /// 글자 단추만 있는 아래 줄. 채운 단추가 있으면 `claudeButtonsHeight`.
    public static let cardLinksHeight: CGFloat = 14
    /// 한 줄 선택지 · 설명을 이름 아래에 둔 선택지.
    public static let cardOptionHeight: CGFloat = 28
    public static let cardTallOptionHeight: CGFloat = 32
    public static let cardOptionSpacing: CGFloat = 3
    public static func cardOptions(_ count: Int, tall: Bool) -> CGFloat {
        CGFloat(count) * ((tall ? cardTallOptionHeight : cardOptionHeight) + cardOptionSpacing) - cardOptionSpacing
    }
    /// 넘치는 명령 칸 아래의 "N줄 더 보기" 자리.
    public static let cardMoreHeight: CGFloat = 18
    public static let cardCodeLines = 4

    /// 제목 세 줄까지(세 줄이면 글자가 한 단계 작다) + 간격 3 + 세션 줄.
    public static func cardHeader(titleLines: Int) -> CGFloat {
        titleLines > 2 ? 3 * 15 + 16 : 16 * CGFloat(max(titleLines, 1)) + 16
    }

    /// 명령 칸: 위아래 여백 7·7 + 줄 13, 넘치면 `visible` 줄과 더 보기 자리.
    public static func cardCode(lines: Int, visible: Int = cardCodeLines) -> CGFloat {
        14 + 13 * CGFloat(min(max(lines, 1), visible)) + (lines > visible ? cardMoreHeight : 0)
    }

    /// 승인할 명령은 카드 상한까지 보인다. 뒷부분의 위험한 명령이 접힌 채 허용되지 않게 한다.
    public static func cardCommandLines(titleLines: Int) -> Int {
        max(cardCodeLines, Int((cardBodyLimit(header: cardHeader(titleLines: titleLines), footer: claudeButtonsHeight) - 14 - cardMoreHeight) / 13))
    }

    public static func cardBodyLimit(header: CGFloat, footer: CGFloat) -> CGFloat {
        claudeReadingHeight - 2 * cardPadding - 2 * cardSpacing - header - footer
    }

    public static func card(header: CGFloat, body: CGFloat, footer: CGFloat) -> CGFloat {
        2 * cardPadding + 2 * cardSpacing + header + min(body, cardBodyLimit(header: header, footer: footer)) + footer
    }

    /// 끝난 답·앞 대화를 읽는 화면.
    public static let claudeReadingHeight: CGFloat = 2 * claudePadding + claudeHeaderHeight + 150 + claudeButtonsHeight
        + 2 * claudeSpacing
    /// 답 읽기 화면은 답 길이에 맞춘다. 상한은 `claudeReadingHeight`, 하한은 세 줄(입력칸 오류 글이 떠도 답이 한 줄은 남는다).
    public static func claudeReading(body: CGFloat, followUp: Bool) -> CGFloat {
        min(claudeReadingHeight, 2 * claudePadding + claudeHeaderHeight + claudeSpacing + max(body, 54)
            + (followUp ? claudeSpacing + claudeButtonsHeight : 0))
    }
    /// 기록: 머리 줄 + 두 칸의 머리 + 그래프.
    public static let claudeDayHeight: CGFloat = 200
    /// 5시간·주간 두 칸을 나란히(막대 줄 + 초기화 줄).
    public static let claudeLimitsHeight: CGFloat = 30
    /// 세션 이름과 질문을 묶고 다음 세션까지 여백을 둔다.
    public static let claudeRowHeight: CGFloat = 36
    /// 세션 줄 오른쪽 대화창 칸 폭(Claude·Gemini 공용).
    public static let claudeContextWidth: CGFloat = 96
    public static let claudeMaxRows = 4
    /// 가리킨 줄의 바탕이 글자보다 양쪽으로 넓은 폭.
    public static let claudeRowOutset: CGFloat = 6
    /// 세션 제목, 두 줄 질문, 한 줄 입력 영역, 오류/오래된 질문 안내.
    public static let claudeReplyHeight = 2 * claudePadding + claudeHeaderHeight + claudeQuestionTextHeight
        + claudeButtonsHeight + claudeQuestionTextHeight + 3 * claudeSpacing

    /// 채팅을 고른 AI 페이지의 위쪽 줄(채팅·작업 전환과 단추)과 웹 화면까지 더한 높이.
    public static let chatBarHeight: CGFloat = 32
    public static let chat: CGFloat = 520
    /// 목록 위에서는 알약 아래 빈자리와 카드 여백이 겹쳐 넓으므로 카드 여백의 일부를 뺀다.
    public static let chatListBar: CGFloat = chatBarHeight - 6

    /// 앱에서 나눈 채팅 목록. 안내 줄은 Gemini 제목을 아직 모를 때만 붙는다.
    public static func chatThreads(rows: Int, hint: Bool) -> CGFloat {
        chatListBar + 2 * claudePadding + claudeRowHeight * CGFloat(min(max(rows, 1), chatMaxRows)) + (hint ? chatHintHeight : 0)
    }
    public static let chatMaxRows = 5
    public static let chatHintHeight: CGFloat = 26

    /// Gemini 페이지는 Claude 와 같은 행·카드 규격을 쓴다(승인 카드 또는 세션 목록).
    public static func gemini(rows: Int, hasApproval: Bool, body: CGFloat? = nil) -> CGFloat {
        claude(rows: rows, card: hasApproval ? .approval : nil, body: body)
    }

    /// 질문을 숨긴 직후에는 가장 높은 카드 아래에도 되돌리기 단추가 들어가야 한다.
    public static let claudeMax: CGFloat = ([claude(rows: claudeMaxRows, card: nil), claude(rows: 0, card: .approval),
                                            claude(rows: 0, card: .question), claude(rows: 0, card: .summary),
                                            claudeReplyHeight, claudeReadingHeight].max() ?? 0) + claudeButtonsHeight

    /// 위 모든 상태 중 가장 높은 카드. 패널 프레임을 이 높이로 잡아 펼칠 때 프레임이 바뀌지 않게 한다.
    public static let tallest: CGFloat = max(music(hasSong: true, hasDuration: true, showsLyrics: true), claudeMax, audioMax)

    private static let shelfColumns = 4
}

extension NotchLayout {
    /// 펼친 동안 카드 높이: 새 값이 크면 받고 작으면 이전 값을 붙잡는다(모양이 줄어 포인터가 밖으로 밀리지 않게).
    /// 없어진 위젯은 버린다.
    public static func grownHeights<K: Hashable>(_ new: [K: CGFloat], keeping old: [K: CGFloat]) -> [K: CGFloat] {
        new.reduce(into: [:]) { result, item in result[item.key] = max(item.value, old[item.key] ?? 0) }
    }
}
