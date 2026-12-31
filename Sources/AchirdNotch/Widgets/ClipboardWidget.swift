import AchirdCore
import AppKit
import ImageIO
import SwiftUI

// Adapted from cshariq/Sapphire @45341a6 Sapphire/Widgets/Clipboard/ClipboardWidgetView.swift (AGPL-3.0):
//   미니 목록 위젯의 구성(종류별 아이콘 · 한 줄 말줄임 미리보기 · 이미지는 작은 썸네일 · 항목을 누르면 다시 복사 · 기록 지우기 단추)만 참고.
//   코드는 새로 썼다(Sapphire 의 스타일·내비게이션 의존 없음).

/// 클립보드 기록 위젯(폭 260). 기록은 앱이 도는 동안 `ClipboardMonitor` 가 계속 모으므로(펼침과 무관) 시작·종료에 할 일이 없다.
@MainActor
final class ClipboardWidget: NotchWidget {
    let id = WidgetID.clipboard
    let preferredWidth: CGFloat = 260
    /// 보이는 항목 줄 수(최대 6)에 맞춘 높이(`WidgetHeights.clipboard`).
    var preferredHeight: CGFloat { WidgetHeights.clipboard(itemCount: monitor.history.count) }

    private let monitor: ClipboardMonitor

    init(monitor: ClipboardMonitor) {
        self.monitor = monitor
    }

    /// 클립보드 설정 열기(AppDelegate 가 연결).
    var openSettings: (@MainActor () -> Void)?
    /// 우클릭 메뉴 "선반에 담기"(AppDelegate 가 연결).
    var sendToShelf: (@MainActor (ClipboardShelfPayload) -> Void)?
    var ignoredBundleIDs: (@MainActor () -> Set<String>)?
    var canSendToShelf: (@MainActor () -> Bool)?
    var cardAction: NotchCardAction? {
        NotchCardAction(title: String(localized: "클립보드 설정 열기")) { [weak self] in self?.openSettings?() }
    }

    func makeExpandedView() -> AnyView { AnyView(ClipboardWidgetView(widget: self, monitor: monitor)) }
    func start() {}
    func stop() {}

    /// 메뉴를 그릴 때는 디스크를 보지 않는다.
    func canSend(_ item: ClipboardItem) -> Bool {
        canSendToShelf?() == true
            && ClipboardShelfPayload.make(from: item, ignoredBundleIDs: ignoredBundleIDs?() ?? [], fileExists: { _ in true }) != nil
    }

    func send(_ item: ClipboardItem) {
        // 복사한 뒤 파일이 지워졌으면 담을 것이 없다.
        guard let payload = ClipboardShelfPayload.make(from: item, ignoredBundleIDs: ignoredBundleIDs?() ?? []) else { return NSSound.beep() }
        sendToShelf?(payload)
    }
}

private struct ClipboardWidgetView: View {
    let widget: ClipboardWidget
    let monitor: ClipboardMonitor
    @State private var copiedID: UUID?
    @State private var clearing = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private static let visibleCount = 6

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            if monitor.history.isEmpty {
                Spacer(minLength: 0)
                Text("복사한 항목이 없습니다")
                    .foregroundStyle(.notchTertiary)
                    .frame(maxWidth: .infinity)
                Spacer(minLength: 0)
            } else {
                TimelineView(.periodic(from: .now, by: 60)) { context in VStack(spacing: 0) { ForEach(monitor.history.prefix(Self.visibleCount)) { item in
                    ClipboardRow(item: item, now: context.date, isCopied: copiedID == item.id) { copy(item) }
                        .contextMenu { actions(item) }
                        .accessibilityActions { actions(item) }
                        .appears(.dissolve())
                } } }
                Spacer(minLength: 0)
            }
        }
        .animation(reduceMotion ? nil : Ease.out(0.35), value: monitor.history.prefix(Self.visibleCount).map(\.id))
        .font(.system(size: 11))
        // 줄 안쪽 여백(가로 4, 아래 2)을 더하면 글자가 카드 여백에 선다.
        .padding(.horizontal, NotchLayout.cardPadding - 4)
        .padding(.top, NotchLayout.cardPadding - 1.5) // 18 높이 단추 줄의 글자가 옆 카드 제목과 나란히 선다.
        .padding(.bottom, NotchLayout.cardPadding - 2)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var header: some View {
        HStack(spacing: 4) {
            Text("클립보드").foregroundStyle(.notchTertiary)
            if let message = monitor.persistenceError {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 9))
                    .foregroundStyle(.yellow)
                    .help(message)
                    .accessibilityLabel(message)
            }
            Spacer(minLength: 4)
            // 지우기는 가끔 쓰므로 휴지통 하나로 접어 둔다.
            if let token = monitor.removalUndoID {
                Button("지움 · 되돌리기") { monitor.undoRemoval(token) }
                    .buttonStyle(.notchChip)
                    .focusable(false)
                    .fixedSize()
                    .accessibilityHint("방금 지운 항목을 원래 위치로 복원합니다")
                    .appears(.iconSwap)
            } else if clearing {
                ClipboardHistoryActions(monitor: monitor, done: { clearing = false }).appears(.iconSwap)
            }
            if !monitor.history.isEmpty {
                Button { clearing.toggle() } label: {
                    SwapIcon(symbol: clearing ? "xmark" : "trash").font(.system(size: 10, weight: .medium))
                        .frame(width: 18, height: 18, alignment: .trailing) // 아래 줄의 시각 끝에 맞춘다.
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.notchTertiary)
                .focusable(false)
                .help(clearing ? "닫기" : "기록 지우기…")
                .accessibilityLabel(clearing ? "지우기 닫기" : "기록 지우기")
                .accessibilityIdentifier("clipboard-clear")
            }
        }
        .frame(height: 18)
        .font(.system(size: 10, weight: .medium))
        .padding(.horizontal, 4)
        .padding(.bottom, 3.5)
    }

    @ViewBuilder private func actions(_ item: ClipboardItem) -> some View {
        if widget.canSend(item) { Button("선반에 담기") { widget.send(item) } }
        Button(item.isPinned ? "고정 해제" : "고정") { monitor.setPinned(!item.isPinned, for: item.id) }
        Button("이 항목만 지우기", role: .destructive) { monitor.removeItem(id: item.id) }
    }

    private func copy(_ item: ClipboardItem) {
        monitor.copyToPasteboard(item)
        copiedID = item.id
        Task {
            try? await Task.sleep(for: .seconds(1.2))
            if copiedID == item.id { copiedID = nil }
        }
    }
}

struct ClipboardHistoryActions: View {
    let monitor: ClipboardMonitor
    var done: () -> Void = {}

    /// 둘 다 되돌릴 수 없어 누르고 있어야 지운다.
    var body: some View {
        HStack(spacing: 6) {
            HoldToConfirm(title: String(localized: "최근 기록 지우기")) { monitor.clearRecentHistory(); done() }
                .disabled(!monitor.history.contains { !$0.isPinned })
                .help("누르고 있으면 고정하지 않은 항목을 모두 지웁니다")
                .accessibilityIdentifier("clipboard-clear-recent")
            HoldToConfirm(title: String(localized: "모두 지우기")) { monitor.clearHistory(); done() }
                .disabled(monitor.history.isEmpty)
                .help("누르고 있으면 고정한 항목까지 모두 지웁니다")
                .accessibilityIdentifier("clipboard-clear-all")
        }
        .fixedSize()
    }
}

/// 누르고 있는 동안 붉은색이 차오르고, 다 차면 실행하는 단추. 일찍 떼면 되감기고 누르고 있으라고 알린다.
// uiarc 의 hold-to-confirm 에서 옮겼다(MIT, Elia Kuratli, github.com/kuratlielia/uiarc): 곧게 차고 스프링으로 되감기, 24 벗어나면 취소.
struct HoldToConfirm: View {
    let title: String
    let action: () -> Void
    private static let duration = 0.9
    @State private var progress: CGFloat = 0
    @State private var hold: Task<Void, Never>?
    @State private var hinting = false
    @State private var hovering = false
    @State private var size = CGSize.zero
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: NotchTheme.chipCornerRadius, style: .continuous)
        ZStack {
            Text(verbatim: title).opacity(hinting ? 0 : 1)
            Text("누르고 있기").opacity(hinting ? 1 : 0)
        }
        .animation(.easeOut(duration: 0.15), value: hinting)
        .font(.system(size: 10.5, weight: .medium))
        .foregroundStyle(.white.opacity(isEnabled ? (hovering || hold != nil ? 1 : 0.88) : 0.5))
        .padding(.horizontal, 8)
        .frame(height: 18)
        .background {
            shape.fill(.white.opacity(!isEnabled ? 0.05 : hovering ? 0.18 : 0.11))
            Rectangle().fill(.red.opacity(0.85)).scaleEffect(x: progress, anchor: .leading).clipShape(shape)
        }
        .contentShape(shape)
        .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
        .scaleEffect(hold != nil && !reduceMotion ? 0.97 : 1)
        .animation(reduceMotion ? nil : .spring(duration: 0.2, bounce: 0), value: hold != nil)
        .onHover { hovering = $0 }
        .gesture(DragGesture(minimumDistance: 0)
            .onChanged { g in
                if g.translation == .zero { begin() }
                if !CGRect(origin: .zero, size: size).insetBy(dx: -24, dy: -24).contains(g.location) { release() }
            }
            .onEnded { _ in
                hinting = hold != nil
                release()
            })
        .task(id: hinting) {
            guard hinting else { return }
            // VoiceOver 는 바뀐 이름을 다 읽은 뒤 다시 누를 때까지 기다린다.
            do { try await Task.sleep(for: .seconds(voiceOver ? 10 : 1.6)) } catch { return }
            hinting = false
        }
        .onDisappear { release() }
        .accessibilityElement()
        .accessibilityLabel(hinting ? String(localized: "정말 \(title)") : title)
        .accessibilityAddTraits(.isButton)
        // 누르고 있을 수 없는 VoiceOver 에서는 한 번 더 눌러야 지운다.
        .accessibilityAction { if hinting { action() } else { hinting = true } }
    }

    private func begin() {
        guard isEnabled, hold == nil else { return }
        hinting = false
        withAnimation(.linear(duration: Self.duration)) { progress = 1 }
        hold = Task {
            do { try await Task.sleep(for: .seconds(Self.duration)) } catch { return }
            hold = nil
            progress = 0
            action()
        }
    }

    private func release() {
        guard let hold else { return }
        hold.cancel()
        self.hold = nil
        withAnimation(.spring(duration: 0.3, bounce: 0)) { progress = 0 }
    }
}

private struct ClipboardRow: View {
    let item: ClipboardItem
    let now: Date
    let isCopied: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                ClipboardItemIcon(item: item).frame(width: 14, height: 14)
                Text(item.rowLabel).lineLimit(1).truncationMode(item.isFiles ? .middle : .tail).foregroundStyle(.white)
                Spacer(minLength: 2)
                if isCopied {
                    Image(systemName: "checkmark").font(.system(size: 9, weight: .bold)).foregroundStyle(.green)
                        .appears(.iconSwap)
                } else {
                    // "2분 전" 에서 뜻이 같은 "전" 은 뺀다.
                    Text(age.replacingOccurrences(of: String(localized: " 전"), with: "")).font(.system(size: 9.5)).monospacedDigit().foregroundStyle(.notchTertiary).fixedSize()
                }
            }
            .padding(.horizontal, 4)
            .frame(height: 18)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(.white.opacity(hovering ? 0.12 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle(scale: 0.985))
        .onHover { hovering = $0 }
        .accessibilityLabel(item.rowLabel)
        .accessibilityValue(isCopied ? String(localized: "복사됨") : age)
        .accessibilityHint("누르면 다시 복사합니다")
    }

    private var age: String { ageText(since: item.date, now: now) }
}

/// 항목 종류를 알리는 줄 앞 표시. 위젯과 빠른 선택 창이 함께 쓴다.
struct ClipboardItemIcon: View {
    let item: ClipboardItem

    var body: some View {
        switch item.content {
        case .image(let png): ThumbnailView(id: item.id, png: png)
        case .text(let text):
            switch ClipboardLook(text) {
            case .plain: icon("text.alignleft")
            case .link: icon("link")
            case .color(let red, let green, let blue):
                RoundedRectangle(cornerRadius: 3, style: .continuous).fill(Color(red: red, green: green, blue: blue))
                    .overlay(RoundedRectangle(cornerRadius: 3, style: .continuous).strokeBorder(.white.opacity(0.35), lineWidth: 0.5))
                    .padding(1)
            }
        case .files(let urls): icon(urls.count == 1 && urls[0].hasDirectoryPath ? "folder" : "doc")
        }
    }

    private func icon(_ name: String) -> some View {
        Image(systemName: name).font(.system(size: 10)).foregroundStyle(.notchSecondary)
    }
}

extension ClipboardItem {
    /// 파일 이름은 끝(판 번호·확장자·"외 N개")이 다르므로 가운데를 줄인다.
    var isFiles: Bool { if case .files = content { true } else { false } }

    /// 주소는 고리 아이콘이 말해 주므로 앞의 `https://` 를 뺀다.
    var rowLabel: String {
        if case .text(let text) = content, case .link(let address) = ClipboardLook(text) { return address }
        return previewLabel
    }

    /// 텍스트는 공백·줄바꿈을 한 칸으로 줄인 앞부분, 파일은 첫 파일 이름(여러 개면 "외 N개"). 위젯과 빠른 선택 창이 함께 쓴다.
    var previewLabel: String {
        switch content {
        case .text(let text):
            let line = CompactText.singleLine(String(text.prefix(160)))
            return line.isEmpty ? String(localized: "공백만 있는 글") : line
        case .image(let png):
            return ClipboardLook.pngSize(png).map { String(localized: "이미지 \($0.width)×\($0.height)") } ?? String(localized: "이미지")
        case .files(let urls):
            let first = urls.first.map { $0.lastPathComponent } ?? ""
            return urls.count > 1 ? String(localized: "\(first) 외 \(urls.count - 1)개") : first
        }
    }
}

/// 이미지 항목의 작은 썸네일. 큰 PNG 를 펼칠 때 메인 스레드에서 풀지 않도록 백그라운드에서 만든다.
struct ThumbnailView: View {
    let id: UUID
    let png: Data
    @State private var image: NSImage?

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image).resizable().scaledToFill()
            } else {
                Image(systemName: "photo").font(.system(size: 10)).foregroundStyle(.notchSecondary)
            }
        }
        .frame(width: 14, height: 14)
        .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
        .task(id: id) { image = await ThumbnailCache.shared.thumbnail(id: id, png: png) }
    }
}

private final class ThumbnailBox: NSObject, @unchecked Sendable {
    let image: NSImage
    init(_ image: NSImage) { self.image = image }
}

private final class ThumbnailCache: @unchecked Sendable {
    static let shared = ThumbnailCache()
    private let cache = NSCache<NSUUID, ThumbnailBox>()

    init() { cache.countLimit = 24 }

    func thumbnail(id: UUID, png: Data) async -> NSImage? {
        if let hit = cache.object(forKey: id as NSUUID) { return hit.image }
        let made = await Task.detached(priority: .utility) { () -> ThumbnailBox? in
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 48,
            ]
            guard let source = CGImageSourceCreateWithData(png as CFData, nil),
                  let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
            return ThumbnailBox(NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height)))
        }.value
        if let made { cache.setObject(made, forKey: id as NSUUID) }
        return made?.image
    }
}
