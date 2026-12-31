import AchirdCore
import SwiftUI

/// 컨트롤러가 쓰고 뷰가 읽는 노치 화면 상태. 애니메이션은 뷰가 값 변화를 보고 고른다.
@MainActor @Observable
final class NotchViewModel {
    var state: NotchState = .idle
    /// 펼치기 직전부터 접힐 때까지 큰 내용을 뷰에 둔다. 스프링 첫 프레임에 페이지를 만들면 수십 ms 가 걸려 열기가 끊긴다.
    var warm = false
    var notchSize: CGSize = NotchGeometry.fallbackSize
    var pages: [[WidgetID]] = []
    /// 페이지별 펼친 몸통 크기(`NotchLayout.pageSize`). 위젯이 없으면 안내 한 장.
    var pageSizes: [CGSize] = []
    /// 카드 높이(펼칠 때 고른 값, 펼친 동안은 커지기만). 카드는 이 높이로 그리고 늘리지 않는다.
    var cardHeights: [WidgetID: CGFloat] = [:]
    var dropZoneSize: CGSize = .zero
    /// 처음 켠 사람의 둘러보기. 펼친 몸통 아래쪽에 안내 카드가 붙고, 그 높이가 `pageSizes` 에 들어 있다.
    var guide: TourGuide?
    var tourHeight: CGFloat { guide?.height ?? 0 }
    /// 펼침에서 보이는 페이지.
    var page = 0
    /// 첫·끝을 넘길 때 애니메이션이 진행한 방향을 유지하도록 회전 수를 센다.
    private(set) var pageLap = 0
    func turnPage(to target: Int, forward: Bool) {
        if forward && target < page { pageLap += 1 }
        if !forward && target > page { pageLap -= 1 }
        page = target
    }
    /// 탭을 눌러 가까운 쪽으로 돌아 넘긴다.
    func selectTab(_ index: Int) {
        guard pages.indices.contains(index) else { return }
        turnPage(to: index, forward: (index - page + pages.count) % pages.count <= pages.count / 2)
    }
    /// 페이지를 끄는 중인 포인터 가로 이동(pt, 음수 = 다음 쪽). 끌지 않으면 nil.
    var pageDrag: CGFloat?
    var widgets: [WidgetID: any NotchWidget] = [:]
    var wings: NotchWings?
    /// `wings` 를 만든 활동(곡 변경 띠인지, 날개 교체 전환의 기준).
    var wingsActivity: LiveActivity?
    /// 노치 왼쪽 위성 거품(카메라·마이크·잠자기 방지), 노치에 가까운 쪽부터.
    var allSatellites: [SatelliteBubble] = []
    /// 노치 가운데에서 앞 앱 메뉴의 오른쪽 끝까지. 모르면(권한 없음) nil.
    var menuRoom: CGFloat?
    /// 앞 앱의 메뉴를 덮지 않는 거품만.
    var satellites: [SatelliteBubble] {
        SatelliteLayout.fitting(widths: allSatellites.map(\.width), gaps: Self.gaps(allSatellites), keeps: allSatellites.map(\.needsAnswer),
                                shapeLeft: notchSize.width / 2 + (state.isCollapsed ? wingWidths.left : 0), room: menuRoom)
            .map { allSatellites[$0] }
    }
    static func gaps(_ bubbles: [SatelliteBubble]) -> [CGFloat] {
        SatelliteLayout.gaps(kinds: bubbles.map(\.kind), widths: bubbles.map(\.width))
    }
    /// 도움말을 보이는 거품(포인터가 그 위에 머문 동안, 컨트롤러가 `SatelliteTooltip` 으로 잰다).
    var satelliteTooltip: ActivityKind?
    /// 다른 거품을 보다가 옮겨 왔거나 방금 뗐다 돌아왔다. 상태 카드를 다시 펼치지 않고 바로 보인다.
    @ObservationIgnored var tooltipFollows = false
    /// 접힌 날개 내용 너비(뷰가 잰 값). 날개 몸통은 `wingWidths`.
    var leftWingContent: CGFloat = 0
    var rightWingContent: CGFloat = 0
    var showOutline = false
    /// 설정에서 유리 바탕을 골랐고 이 macOS 가 그릴 수 있다. 손쉬운 사용 설정은 뷰가 따로 본다.
    var glass = false
    /// 펼친 노치 테두리에 흐르는 빛 색(일하는 Claude·Gemini, 재생 중인 음악). 비어 있으면 흐르지 않는다.
    var flowColors: [Color] = []
    /// 테두리를 한 번 지나가는 빛(펼침·답함). 페이지를 넘길 때는 켜지 않는다(2026-12-22 사용자 지시).
    var pulse = EdgePulse()
    /// 큰 내용 중 드롭 존을 보이는가. 큰 상태를 벗어나도 마지막 값을 유지해 닫히는 동안 내용이 바뀌지 않는다.
    var showsDropZone = false
    /// `showsDropZone` 전환을 크로스페이드할지. 큰 상태끼리 바뀔 때만 켠다(작은 상태에서 들어오면 즉시 바꾼다).
    var animatesDropZoneSwitch = false
    /// 핀 단추 모습(컨트롤러가 상태 기계 값을 옮긴다).
    var pinned = false
    var waitingSessionCount = 0
    var memoryBankWorking = false
    /// 도는 타이머. 펼친 머리 줄에 남은 분을 보인다.
    var timer: NotchTimer.Run?
    @ObservationIgnored var openTimerMenu: (@MainActor () -> Void)?
    @ObservationIgnored var openWaitingSessions: (@MainActor () -> Void)?
    /// VoiceOver 로 거품(nil = 접힌 노치)을 눌렀다. 포인터 클릭은 컨트롤러가 이벤트로 직접 받는다.
    @ObservationIgnored var openFromAccessibility: (@MainActor (SatelliteBubble?) -> Void)?
    /// 손쉬운 사용으로 거품을 숨긴다(오른쪽 클릭 메뉴의 숨기기와 같다).
    @ObservationIgnored var hideFromAccessibility: (@MainActor (ActivityKind) -> Void)?
    /// 손쉬운 사용으로 이름이 보이는 세션을 위성에서 지운다(✕ 와 같다).
    @ObservationIgnored var closeFromAccessibility: (@MainActor () -> Void)?
    /// 핀 단추를 눌렀다(컨트롤러가 연결).
    @ObservationIgnored var togglePin: (@MainActor () -> Void)?
    /// 포인터가 노치 안이다(상태 기계 값, 창 끌기 게이트가 막은 진입은 빠진다). 펼친 노치 그림자를 진하게 한다.
    var hovering = false
    /// 클릭 모드 hover: 작은 몸통을 조금 넓힌다. 동작 줄이기에서는 컨트롤러가 끈다.
    var prehover = false

    /// 열고 닫을 때 이을 그림: 날개에 있고, 지금 페이지에도 있을 때만.
    var hero: NotchHero? {
        guard let hero = wings?.hero, hero.expandedRect != nil, !showsDropZone,
              pages.indices.contains(page), pages[page].contains(hero.widget) else { return nil }
        return hero
    }

    var strip: PageStrip { PageStrip(sizes: pageSizes) }

    var wingWidths: NotchWingWidths { NotchWingWidths(leftContent: leftWingContent, rightContent: rightWingContent) }

    /// 지금 보이는 펼친 몸통 크기. 끄는 중이면 이웃 페이지 크기 사이를 보간한다.
    var visiblePageSize: CGSize { strip.size(atCenter: strip.center(page: page, translation: pageDrag ?? 0)) }

    /// 상태별 목표 모양. 그리기와 컨트롤러의 클릭 통과·접기 판정이 같은 값을 쓴다.
    func metrics(for state: NotchState) -> NotchShapeMetrics {
        .target(for: state, notch: notchSize, wings: wingWidths,
                large: state == .dropZone ? dropZoneSize : visiblePageSize, prehover: prehover)
    }

    /// 동작 줄이기에서 자르는 모양: 지금 나올 수 있는 모양(idle·접힘·모든 페이지·드롭 존)을 모두 덮는 대칭 몸통.
    var envelopeMetrics: NotchShapeMetrics {
        let w = wingWidths
        let wings = CGSize(width: notchSize.width + 2 * max(w.left, w.right),
                           height: NotchLayout.collapsedHeight(notch: notchSize, activity: .musicPeek))
        let big = (pageSizes + [dropZoneSize, wings]).reduce(notchSize) {
            CGSize(width: max($0.width, $1.width), height: max($0.height, $1.height))
        }
        return NotchShapeMetrics(width: big.width, height: big.height, earRadius: NotchShapeGeometry.largeEarRadius,
                                 bottomRadius: NotchShapeGeometry.largeBottomRadius)
    }
}

/// 검은 노치 한 장이 상태·페이지·날개에 맞춘 목표 모양으로 스프링을 타고, 내용물은 제 크기로 그린 채 그 모양에 잘려 보인다.
struct NotchRootView: View {
    let model: NotchViewModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    /// 동작 줄이기는 층마다 제 검은 바탕을 그리므로 유리를 쓰지 않는다.
    private var glass: Bool { model.glass && !reduceMotion && !reduceTransparency && contrast == .standard }

    var body: some View {
        let state = model.state
        let glass = glass
        // 동작 줄이기: 모양은 움직이지 않고, 층마다 제 검은 바탕째 나타나고 사라진다.
        let base = model.metrics(for: reduceMotion ? .idle : state)
        let clip = reduceMotion ? model.envelopeMetrics : model.metrics(for: state)
        let shapeCurve = NotchMotion.shape(to: state, reduceMotion: reduceMotion)
        ZStack(alignment: .top) {
            if glass {
                NotchVeil(notchHeight: model.notchSize.height, clear: state.isLarge ? 1 : 0)
            } else {
                NotchMorphShape(metrics: base).fill(.black)
            }
            Group {
                CollapsedWingsView(model: model)
                    .background(alignment: .top) {
                        backing(model.metrics(for: .collapsed(model.wingsActivity?.kind ?? .music)))
                    }
                    .modifier(NotchRevealModifier(progress: state.isCollapsed ? 1 : 0, reduceMotion: reduceMotion))
                    .animation(NotchMotion.wings(to: state, reduceMotion: reduceMotion), value: state)
                largeContent
                    .modifier(NotchRevealModifier(progress: state.isLarge ? 1 : 0, reduceMotion: reduceMotion, keeps: model.warm))
            }
            .animation(NotchMotion.content(to: state, reduceMotion: reduceMotion), value: state)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        // 곡선은 아래 모양 곡선을 그대로 탄다. 몸통과 같은 비율로 움직여 그림이 몸통 밖으로 나가지 않는다.
        .modifier(ArtFlight(progress: state.isLarge ? 1 : 0, hero: reduceMotion ? nil : model.hero, notch: model.notchSize))
        .overlay(alignment: .top) {
            if !reduceMotion && state.isLarge {
                edge(clip)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .clipShape(NotchMorphShape(metrics: clip))
        .background(alignment: .top) {
            if glass { NotchGlass(progress: state.isLarge ? 1 : 0, shape: NotchMorphShape(metrics: clip)) }
        }
        .background(alignment: .top) { shadow(clip) }
        .overlay(alignment: .top) {
            if !reduceMotion {
                if state.isExpanded, !model.flowColors.isEmpty, model.pageDrag == nil {
                    // 모양이 제 크기에 자리 잡은 뒤 켠다(크기가 바뀌면 새로 켠다).
                    NotchEdgeFlow(metrics: clip, colors: model.flowColors)
                        .id(clip)
                        .transition(.asymmetric(insertion: .opacity.animation(.easeIn(duration: 0.6).delay(0.45)),
                                                removal: .identity))
                        .allowsHitTesting(false).accessibilityHidden(true)
                }
                NotchEdgePulseView(shape: NotchMorphShape(metrics: clip), pulse: model.pulse)
            }
        }
        .overlay(alignment: .top) {
            if let activity = model.wingsActivity, activity.kind == .taskProgress,
               activity.id == TaskProgressCenter.faceScanID, activity.expiresAt == nil {
                // 하드웨어 노치에도 보이도록 아래 변 바깥으로 한 포인트 내보낸다.
                Capsule().fill(LinearGradient(colors: [.clear, .mint, .clear], startPoint: .leading, endPoint: .trailing))
                    .frame(width: 64, height: 1.5)
                    .offset(y: model.metrics(for: state).height - 0.5)
                    .allowsHitTesting(false).accessibilityHidden(true)
            }
        }
        // 거품은 모양 밖이라 자르는 층 바깥에 단다. 아래 곡선들 안쪽이라 날개 폭·prehover 변화를 모양과 같은 곡선으로 따라간다.
        // 몸통 뒤에 둔다: 떨어져 나오는 물방울이 노치 끝을 덧그리므로, 위에 두면 동작이 끝날 때까지(약 0.9초) 왼쪽 날개를 가린다.
        .background(alignment: .top) { SatelliteBubblesView(model: model) }
        // 상태 곡선을 가장 안쪽에 둔다: 같은 변화에서 페이지·날개 값이 함께 바뀌면 상태 곡선(열기·닫기)이 이긴다.
        // 페이지만 바뀌면 페이지 스프링, 날개 내용 폭만 바뀌면(활동 전환·글자 변화) 지금 상태의 모양 스프링으로 이어진다.
        // 포인터만 드나들면(그림자 진하기·prehover) 짧은 easeOut.
        .animation(shapeCurve, value: state)
        .animation(reduceMotion ? nil : NotchMotion.page, value: model.page)
        // 펼친 동안 카드가 커지면(넘긴 페이지의 위젯이 막 켜졌을 때 등) 몸통이 한 번에 튀지 않게 한다.
        .animation(reduceMotion ? nil : NotchMotion.page, value: model.pageSizes)
        .animation(shapeCurve, value: model.wingWidths)
        .animation(reduceMotion ? nil : NotchMotion.hover, value: model.hovering)
        .animation(reduceMotion ? nil : NotchMotion.hover, value: model.prehover)
        .overlay {
            if model.showOutline { Rectangle().strokeBorder(.red, lineWidth: 1) }
        }
        // 거품 도움말은 위 곡선들 바깥에 단다: 펼침·포인터 이탈로 숨을 때 모양 스프링을 타지 않고 바로 사라진다.
        // 날개 폭만 바뀌면 거품과 같은 모양 곡선으로 자리를 옮긴다(같은 `metrics.left` 라 함께 움직인다). 같은 변화에서 도움말이
        // 숨거나 나타나면 안쪽의 도움말 곡선(숨김 = 바로)이 이긴다. 동작 줄이기에서는 곡선이 nil 이라 바로 옮긴다.
        .overlay(alignment: .top) { SatelliteTooltipView(model: model).animation(shapeCurve, value: model.wingWidths) }
        .overlay(alignment: .top) {
            if !state.isLarge {
                Color.clear.frame(width: model.notchSize.width, height: model.notchSize.height)
                    .allowsHitTesting(false)
                    .accessibilityElement()
                    .accessibilityLabel("노치 펼치기")
                    .accessibilityAddTraits(.isButton)
                    .accessibilityAction { model.openFromAccessibility?(nil) }
            }
        }
        .environment(\.colorScheme, .dark)
        .environment(\.notchGlass, glass)
    }

    /// 그림자는 잘리는 층 밖에 같은 모양을 한 번 더 그려 단다. 잘리는 층 안에 달면 clipShape 가 그림자까지 자른다.
    /// 모양 안은 위 층의 검은 바탕이 덮어 그림자만 보인다. 그리기 전용이라 클릭을 받지 않는다(클릭 통과는 컨트롤러가 모양으로 정한다).
    /// 동작 줄이기는 바탕 모양(idle)과 자르는 모양(덮개)이 달라 이 층이 드러나므로 그리지 않는다.
    @ViewBuilder private func shadow(_ metrics: NotchShapeMetrics) -> some View {
        if !reduceMotion {
            let shape = NotchMorphShape(metrics: metrics)
            let cast = shape.fill(.black)
                .shadow(color: .black.opacity(NotchShapeGeometry.shadowOpacity(for: model.state, hovering: model.hovering)),
                        radius: NotchShapeGeometry.shadowRadius)
            if glass {
                // 유리는 같은 창에 그린 것도 비추므로 모양 안쪽을 뚫어 둘레 그림자만 남긴다.
                cast.overlay { shape.fill(.black).blendMode(.destinationOut) }
                    .compositingGroup()
                    .allowsHitTesting(false)
            } else {
                cast.allowsHitTesting(false)
            }
        }
    }

    /// 유리는 아래로 갈수록 밝은 테두리로 가장자리를 세운다. 노치 높이까지는 검정에 묻힌다.
    @ViewBuilder private func edge(_ metrics: NotchShapeMetrics) -> some View {
        let line = NotchMorphShape(metrics: metrics, closed: false).stroke(lineWidth: 1)
        if glass {
            LinearGradient(stops: [.init(color: .clear, location: 0),
                                   .init(color: NotchTheme.glassEdge.opacity(0.2), location: 0.4),
                                   .init(color: NotchTheme.glassEdge, location: 1)],
                           startPoint: .top, endPoint: .bottom)
                .frame(height: metrics.height)
                .frame(maxHeight: .infinity, alignment: .top)
                .mask { line }
        } else {
            // 대비 증가에서는 노치 바깥 테두리를 또렷하게 세운다.
            line.foregroundStyle(contrast == .increased ? .white.opacity(0.35) : NotchTheme.notchEdgeStroke)
        }
    }

    @ViewBuilder private func backing(_ metrics: NotchShapeMetrics) -> some View {
        if reduceMotion { NotchMorphShape(metrics: metrics).fill(.black) }
    }

    /// 펼침과 드롭 존은 크기가 달라 모양이 서로의 크기로 스프링을 타고, 내용은 크로스페이드한다.
    /// 동작 줄이기에서는 페이지(ExpandedPagerView)와 드롭 존이 각자 제 검은 바탕을 그린다.
    private var largeContent: some View {
        let drop = model.showsDropZone
        return ZStack(alignment: .top) {
            ExpandedPagerView(model: model)
                .opacity(drop ? 0 : 1)
                .allowsHitTesting(!drop)
                .accessibilityHidden(drop)
            DropZoneView(size: model.dropZoneSize, notchHeight: model.notchSize.height, shown: model.state == .dropZone)
                .background(alignment: .top) { backing(model.metrics(for: .dropZone)) }
                .opacity(drop ? 1 : 0)
                .allowsHitTesting(drop)
                .accessibilityHidden(!drop)
        }
        .animation(model.animatesDropZoneSwitch ? (reduceMotion ? NotchMotion.reducedFade : NotchMotion.crossfade) : nil,
                   value: drop)
    }
}
