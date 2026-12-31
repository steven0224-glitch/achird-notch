/// 다른 앱 창을 끌어 화면 위쪽(창 타일링·전체 화면·Loop 같은 창 관리 앱)으로 가져갈 때 노치가 hover 로 펼쳐지지 않게 하는 판정.
/// 왼쪽 단추를 누른 채 들어왔고, 그 누름이 노치 패널 밖에서 시작됐고, 누른 뒤 드래그 대지가 바뀌지 않았으면(파일 끌기 세션이 아님)
/// 창 끌기로 보고 그 진입을 상태 기계에 보내지 않는다. 컨트롤러는 안팎이 바뀔 때만 묻으므로, 단추를 놓은 뒤에도 노치 안에 있는 동안은
/// 새 진입이 없어 펼치지 않는다. 밖으로 나갔다가 단추 없이 다시 들어오면 보통 hover 진입이다.
public struct WindowDragGate: Sendable {
    private var pressStartedInPanel = false
    /// 마지막 누름 때의 드래그 대지 changeCount. 누름을 보지 못했으면 nil(드래그 세션 아님으로 친다).
    private var dragCountAtPress: Int?

    public init() {}

    /// 왼쪽 단추를 눌렀다. `dragCount` 는 그때의 드래그 대지 changeCount.
    /// `onNotch` = 누른 자리가 노치(지금 모양·거품) 위. 패널이 아직 클릭 통과 상태라(커서 이동보다 누름이 먼저 처리됨)
    /// 다른 앱으로 간 누름이어도 노치를 누른 것이라 창 끌기가 아니다. 막으면 단추를 뗄 때 다시 묻지 않아 hover 펼침이 사라진다.
    public mutating func pressed(inPanel: Bool, onNotch: Bool = false, dragCount: Int) {
        pressStartedInPanel = inPanel || onNotch
        dragCountAtPress = dragCount
    }

    /// 포인터가 노치에 들어왔다. 상태 기계에 `pointerEntered` 를 보내도 되는가.
    public func allowsHoverEntry(buttonDown: Bool, dragCount: Int) -> Bool {
        let dragSession = dragCountAtPress.map { $0 != dragCount } ?? false
        return !buttonDown || pressStartedInPanel || dragSession
    }
}
