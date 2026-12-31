import AchirdCore
import SwiftUI

/// 펼친 화면의 위젯 하나. `start()` 는 노치가 펼쳐질 때, `stop()` 은 펼침에서 벗어날 때 불린다.
/// 카드는 `preferredWidth`×`preferredHeight` 로 그리고, 페이지 크기는 그 페이지 카드들에 맞춘다.
/// 높이는 지금 보이는 내용에 맞춘 값(`WidgetHeights`)이라 관찰 가능한 상태만 읽어야 한다. 컨트롤러가 펼칠 때 고르고,
/// 펼친 동안에는 커지기만 한다(줄어든 모양 때문에 포인터가 밖으로 밀려 접히지 않게).
@MainActor
protocol NotchWidget: AnyObject {
    var id: WidgetID { get }
    var preferredWidth: CGFloat { get }
    var preferredHeight: CGFloat { get }
    /// 카드의 빈 곳을 누르면 여는 앱이나 설정. 누르면 안 되는 화면(승인·답장 등)이면 nil.
    var cardAction: NotchCardAction? { get }
    func makeExpandedView() -> AnyView
    func start()
    func stop()
}

extension NotchWidget {
    var cardAction: NotchCardAction? { nil }
}

/// 라이브 액티비티 제공자. `activities` 가 바뀌면 `.achirdActivitiesChanged` 를 게시한다.
/// 위성 종류(`ActivityKind.isSatellite`)는 날개에 오르지 않고 `makeSatelliteView` 로 노치 왼쪽 거품에 그린다.
@MainActor
protocol ActivitySource: AnyObject {
    var activities: [LiveActivity] { get }
    func makeWingsView(for activity: LiveActivity) -> NotchWings
    /// 위성 거품 한 개(`SatelliteBubbleView`). 위성 종류를 내지 않는 출처는 기본값 nil.
    func makeSatelliteView(for activity: LiveActivity) -> SatelliteBubble?
}

extension ActivitySource {
    func makeSatelliteView(for activity: LiveActivity) -> SatelliteBubble? { nil }
}

/// 접힌 날개 내용. 노치가 왼쪽·오른쪽을 따로 재서 각 날개를 제 내용만큼만 낸다. `nil` 인 쪽은 날개가 없다.
/// 내용은 노치 쪽 가장자리에 붙고, 글자는 `NotchLayout.wingMaxContentWidth` 를 넘으면 말줄임된다(한 줄로 둘 것).
struct NotchWings {
    var leading: AnyView?
    var trailing: AnyView?
    /// 날개 아래 띠(곡 변경 띠). 인자는 띠가 지금 보이는지(마키를 그동안만 흘린다). 띠 높이는 `NotchLayout.collapsedHeight`.
    var strip: ((_ isVisible: Bool) -> AnyView)?
    /// 왼쪽 날개 그림과 펼친 카드의 큰 그림이 같은 그림이면, 열고 닫을 때 하나로 이어진다.
    var hero: NotchHero?

    init<L: View, T: View>(leading: L, trailing: T) {
        self.leading = AnyView(leading)
        self.trailing = AnyView(trailing)
    }

    /// 날개 없음(위성 거품만 내는 출처).
    init() {}
}

/// 접힌 날개의 작은 그림과 펼친 페이지의 큰 그림을 잇는 그림(앨범 표지). 움직임은 `ArtFlight` 가 그린다.
@MainActor @Observable
final class NotchHero {
    let widget: WidgetID
    /// 날개에 놓인 크기(정사각형).
    let smallSize: CGFloat
    /// 펼친 페이지에서의 자리. 원점은 페이지 위 가운데. 카드가 한 번이라도 놓여야 안다.
    var expandedRect: CGRect?
    @ObservationIgnored let makeView: (CGFloat) -> AnyView

    init(widget: WidgetID, smallSize: CGFloat, makeView: @escaping (CGFloat) -> AnyView) {
        self.widget = widget
        self.smallSize = smallSize
        self.makeView = makeView
    }
}

extension Notification.Name {
    static let achirdActivitiesChanged = Notification.Name("local.achird.notch.activitiesChanged")
}
