import XCTest
@testable import AchirdCore

@MainActor
final class ClipboardPickerModelTests: XCTestCase {
    private func items(_ n: Int) -> [ClipboardItem] {
        (0..<n).map { ClipboardItem(content: .text("item-\($0)"), date: Date(timeIntervalSince1970: Double($0))) }
    }

    func testKeepsOnlyTwentyItems() {
        XCTAssertEqual(ClipboardPickerModel(items: items(50), autoPaste: false).items.count, 20)
    }

    func testDragUsesFullPinOrderWhileSearchingAndKeepsKeyboardSelection() async throws {
        let names = ["보고서 A", "숨김 B", "보고서 C", "숨김 D", "보고서 E"]
        let pins = names.enumerated().map { rank, name in
            var pin = ClipboardItem(content: .text(name), date: .now, isPinned: true)
            pin.pinOrder = rank
            return pin
        }
        let recent = ClipboardItem(content: .text("보고서 F"), date: .now)
        var history = [recent] + pins.reversed()
        let model = ClipboardPickerModel(items: history, autoPaste: false)
        XCTAssertEqual(model.items.map(\.id), (pins + [recent]).map(\.id))
        model.query = "보고서"
        try await waitForSearch(model)
        XCTAssertEqual(model.items.map(\.id), [pins[0], pins[2], pins[4], recent].map(\.id))
        model.onMovePinned = { [weak model] source, next in
            XCTAssertTrue(ClipboardItem.movePinned(source, before: next, in: &history))
            model?.updateHistory(history)
        }
        XCTAssertFalse(model.movePinned(recent.id, onto: pins[2].id))
        XCTAssertFalse(model.movePinned(pins[0].id, onto: pins[1].id))
        XCTAssertFalse(model.movePinned(pins[0].id, onto: pins[0].id))
        XCTAssertTrue(model.movePinned(pins[0].id, onto: pins[2].id))
        try await waitForSearch(model)
        XCTAssertEqual(model.items[model.selected].id, pins[0].id)
        model.query = ""
        XCTAssertEqual(model.items.map(\.id), [pins[1], pins[2], pins[0], pins[3], pins[4], recent].map(\.id))
        XCTAssertTrue(model.movePinned(pins[1].id, onto: pins[4].id))
        XCTAssertEqual(model.items.map(\.id), [pins[2], pins[0], pins[3], pins[4], pins[1], recent].map(\.id))
        XCTAssertTrue(model.movePinned(pins[1].id, onto: pins[2].id))
        XCTAssertEqual(model.items.first?.id, pins[1].id)
    }

    func testShowsEveryPinBeforeTwentyRecentUnpinnedItemsWithoutDuplicates() {
        var history = items(60)
        for i in stride(from: 1, to: history.count, by: 2) { history[i].isPinned = true }
        var duplicate = history[1]
        duplicate.isPinned = false
        let model = ClipboardPickerModel(items: [duplicate] + history + [history[0], history[1]], autoPaste: false)
        let expected = history.filter(\.isPinned) + history.filter { !$0.isPinned }.prefix(20)
        XCTAssertEqual(model.items, Array(expected))
        model.query = " \n "
        XCTAssertEqual(model.items, Array(expected))
    }

    func testUnpinningOldItemDropsItFromRecentsAndSelectsFirstRemainingItem() {
        var history = items(30)
        history[29].isPinned = true
        let model = ClipboardPickerModel(items: history, autoPaste: false)
        XCTAssertEqual(model.items[model.selected], history[29])
        history[29].isPinned = false
        model.updateHistory(history)
        XCTAssertEqual(model.selected, 0)
        XCTAssertEqual(model.items, Array(history.prefix(20)))
    }

    private func waitForSearch(_ model: ClipboardPickerModel) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while model.isSearching && .now < deadline { try await Task.sleep(for: .milliseconds(2)) }
        XCTAssertFalse(model.isSearching, "검색이 끝나지 않음")
    }

    private func waitForImageText(_ model: ClipboardPickerModel) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while model.imageText == .recognizing && .now < deadline { try await Task.sleep(for: .milliseconds(2)) }
        XCTAssertNotEqual(model.imageText, .recognizing, "글자 추출이 끝나지 않음")
    }

    func testImageTextIsRecognizedOnDemandAndCopiedOnlyByExplicitAction() async throws {
        let png = Data([11, 22, 33])
        let image = ClipboardItem(content: .image(png: png), date: .now)
        let row = ClipboardItem(content: .text("다른 기록"), date: .now)
        let body = "첫째 줄\nSecond line"
        var inputs: [Data] = []
        let model = ClipboardPickerModel(items: [row, image], autoPaste: true) { data in
            inputs.append(data)
            return body
        }
        var copied: [String] = []
        model.onChoose = { _ in XCTFail("이미지 자체를 복사하거나 붙여넣으면 안 된다") }
        model.onCopyImageText = { source, result in
            XCTAssertEqual(source.id, image.id)
            copied.append(result)
        }
        model.extractImageText(id: row.id)
        XCTAssertTrue(inputs.isEmpty)
        XCTAssertNil(model.previewItem)
        model.extractImageText(id: image.id)
        XCTAssertEqual(model.imageText, .recognizing)
        model.copyImageText()
        try await waitForImageText(model)
        XCTAssertEqual(inputs, [png])
        XCTAssertEqual(model.imageText, .recognized(body))
        XCTAssertEqual(model.selected, 0)
        model.chooseSelected()
        XCTAssertTrue(copied.isEmpty)
        model.copyImageText()
        XCTAssertEqual(copied, [body])
        XCTAssertTrue(model.handle(keyCode: 53, characters: nil))
        XCTAssertNil(model.previewItem)
        XCTAssertNil(model.imageText)
    }

    func testImageTextEmptyAndErrorHaveNoCopyAction() async throws {
        let blank = ClipboardItem(content: .image(png: Data([0])), date: .now)
        let invalid = ClipboardItem(content: .image(png: Data([1])), date: .now)
        let model = ClipboardPickerModel(items: [blank, invalid], autoPaste: false) { png in
            if png == Data([0]) { return " \n" }
            throw TextRecognizerError.unreadableFile
        }
        model.onCopyImageText = { _, _ in XCTFail("결과 없는 항목을 복사하면 안 된다") }
        model.extractImageText(id: blank.id)
        try await waitForImageText(model)
        XCTAssertEqual(model.imageText, .empty)
        model.copyImageText()
        model.extractImageText(id: invalid.id)
        try await waitForImageText(model)
        XCTAssertEqual(model.imageText, .failed)
        model.copyImageText()
    }

    func testReplacingOrClearingInFlightImageDiscardsLateRecognition() async throws {
        let a = ClipboardItem(content: .image(png: Data([1])), date: .now)
        let b = ClipboardItem(content: .image(png: Data([2])), date: .now)
        let (starts, signal) = AsyncStream<Data>.makeStream()
        var began = starts.makeAsyncIterator()
        var pending: [Data: CheckedContinuation<String, Never>] = [:]
        let model = ClipboardPickerModel(items: [a, b], autoPaste: false) { bytes in
            await withCheckedContinuation { continuation in
                pending[bytes] = continuation
                signal.yield(bytes)
            }
        }
        model.extractImageText(id: a.id)
        _ = await began.next()
        model.extractImageText(id: b.id)
        _ = await began.next()
        pending.removeValue(forKey: Data([2]))?.resume(returning: "B")
        try await waitForImageText(model)
        pending.removeValue(forKey: Data([1]))?.resume(returning: "old A")
        await Task.yield()
        XCTAssertEqual(model.imageText, .recognized("B"))
        model.updateHistory([a, b])
        XCTAssertEqual(model.imageText, .recognized("B"))
        model.extractImageText(id: a.id)
        _ = await began.next()
        model.updateHistory([])
        pending.removeValue(forKey: Data([1]))?.resume(returning: "after clear")
        await Task.yield()
        XCTAssertNil(model.imageText)
        XCTAssertNil(model.previewItem)
    }

    func testPreviewOpensFullOriginalTextFromSearchWithoutChoosingOrChangingSelection() async throws {
        let body = "\t원문  \r\n\r\n찾기\n\n" + #"literal \n\t **제목** <br>"# + "\n"
            + String(repeating: "긴 본문\t", count: 10_000) + "끝  \r\n"
        let old = ClipboardItem(content: .text(body), date: .distantPast)
        let first = ClipboardItem(content: .text("찾기 최근 기록"), date: .now)
        let model = ClipboardPickerModel(items: [first] + items(24) + [old], autoPaste: true)
        model.onChoose = { _ in XCTFail("미리보기만 열 때는 복사하거나 붙여넣지 않는다") }
        model.query = "찾기"
        try await waitForSearch(model)
        XCTAssertEqual(model.items, [first, old])
        XCTAssertNotEqual(model.matchPreview(for: old), body)
        model.previewTextItem(id: old.id)
        guard case let .text(preview) = model.previewItem?.content else { return XCTFail("텍스트 미리보기 없음") }
        XCTAssertTrue(preview.utf8.elementsEqual(body.utf8))
        XCTAssertEqual(model.previewItem?.id, old.id)
        model.closePreview()
        XCTAssertNil(model.previewItem)
        XCTAssertEqual(model.query, "찾기")
        XCTAssertEqual(model.items[model.selected].id, first.id)
    }

    func testPreviewHighlightsFirstMatchUsingOriginalUTF16OffsetsOnlyFromSearch() async throws {
        let prefix = "표지 🎵\r\n\t"
        let first = "광학분석".decomposedStringWithCanonicalMapping
        let body = prefix + first + "\r\n광학분석"
        var item = ClipboardItem(content: .text(body), date: .now)
        let model = ClipboardPickerModel(items: [item], autoPaste: false)
        model.query = "  광학분석\n"
        try await waitForSearch(model)
        model.previewTextItem(id: item.id)
        XCTAssertEqual(model.previewMatchRange, NSRange(location: prefix.utf16.count, length: first.utf16.count))
        model.query = "다른 검색"
        item.content = .text("새 원문  광학분석")
        model.updateHistory([item])
        XCTAssertEqual(model.previewMatchRange, NSRange(location: "새 원문  ".utf16.count, length: "광학분석".utf16.count))
        model.closePreview()
        XCTAssertNil(model.previewMatchRange)
        model.query = "  "
        model.previewTextItem(id: item.id)
        XCTAssertNotNil(model.previewItem)
        XCTAssertNil(model.previewMatchRange)
    }

    func testPreviewRejectsFilesImagesAndStaleRowsAndTracksLiveRecord() {
        let file = ClipboardItem(content: .files([URL(fileURLWithPath: "/tmp/document.txt")]), date: .now)
        let image = ClipboardItem(content: .image(png: Data()), date: .now)
        let text = ClipboardItem(content: .text("현재 원문"), date: .now)
        let hidden = ClipboardItem(content: .text("오래된 기록"), date: .distantPast)
        let model = ClipboardPickerModel(items: [file, image, text] + items(20) + [hidden], autoPaste: true)
        for id in [file.id, image.id, hidden.id, UUID()] {
            model.previewTextItem(id: id)
            XCTAssertNil(model.previewItem)
        }
        model.previewTextItem(id: text.id)
        model.previewTextItem(id: file.id)
        XCTAssertEqual(model.previewItem, text)
        var changed = text
        changed.content = .text("갱신된 원문")
        changed.isPinned = true
        model.updateHistory([file, changed])
        XCTAssertEqual(model.previewItem, changed)
        XCTAssertEqual(model.items[model.selected].id, file.id)
        changed.content = image.content
        model.updateHistory([file, changed])
        XCTAssertNil(model.previewItem)
        model.updateHistory([text])
        model.previewTextItem(id: text.id)
        model.updateHistory([])
        XCTAssertNil(model.previewItem)
        model.previewTextItem(id: text.id)
        XCTAssertNil(model.previewItem)
    }

    func testPreviewKeysReturnToListAndLeaveNativeTextNavigationAndCopyAvailable() {
        let list = items(3)
        let model = ClipboardPickerModel(items: list, autoPaste: true)
        model.selected = 1
        var closeCount = 0
        var choices: [ClipboardItem] = []
        model.onClose = { closeCount += 1 }
        model.onChoose = { choices.append($0) }
        model.onSetPinned = { _, _ in XCTFail("미리보기에서 고정 상태가 바뀌었다") }
        model.previewTextItem(id: list[2].id)
        for key: UInt16 in [123, 124, 125, 126, 116, 121] {
            XCTAssertFalse(model.handle(keyCode: key, characters: nil))
        }
        XCTAssertFalse(model.handle(keyCode: 8, characters: "c", command: true))
        XCTAssertFalse(model.handle(keyCode: 0, characters: "a", command: true))
        XCTAssertTrue(model.handle(keyCode: 35, characters: "p", command: true))
        XCTAssertTrue(model.handle(keyCode: 18, characters: "1", command: true))
        for key: UInt16 in [36, 76] { XCTAssertTrue(model.handle(keyCode: key, characters: "\r")) }
        model.move(-1)
        model.chooseSelected()
        XCTAssertTrue(choices.isEmpty)
        XCTAssertEqual(model.selected, 1)
        XCTAssertEqual(model.previewItem?.id, list[2].id)
        XCTAssertTrue(model.handle(keyCode: 53, characters: nil))
        XCTAssertNil(model.previewItem)
        XCTAssertEqual(closeCount, 0)
        XCTAssertTrue(model.handle(keyCode: 36, characters: "\r"))
        XCTAssertEqual(choices, [list[1]])
        XCTAssertTrue(model.handle(keyCode: 53, characters: nil))
        XCTAssertEqual(closeCount, 1)
    }

    func testSearchesOlderFullTextAndRestoresRecentItemsWhenCleared() async throws {
        let body = String(repeating: "설명 ", count: 150) + "2026 Report의 원문입니다."
        let old = ClipboardItem(content: .text(body), date: .distantPast)
        let recent = items(25)
        let model = ClipboardPickerModel(items: recent + [old], autoPaste: true)
        model.query = " 2026 report "
        try await waitForSearch(model)
        XCTAssertEqual(model.items, [old])
        XCTAssertTrue(try XCTUnwrap(model.matchPreview(for: old)).contains("2026 Report"))
        var chosen: ClipboardItem?
        model.onChoose = { chosen = $0 }
        model.chooseSelected()
        XCTAssertEqual(chosen, old)
        model.query = "  "
        XCTAssertEqual(model.items, Array(recent.prefix(20)))
        XCTAssertNil(model.matchPreview(for: old))
    }

    func testMatchesAnyFilenameIncludingExtensionButNotDirectoryOrImages() async throws {
        let filename = "연구보고서.PDF".decomposedStringWithCanonicalMapping
        let files = ClipboardItem(content: .files([
            URL(fileURLWithPath: "/folder/first.txt"), URL(fileURLWithPath: "/folder/" + filename)
        ]), date: .now)
        let inFolder = ClipboardItem(content: .files([URL(fileURLWithPath: "/연구보고서.pdf/index.txt")]), date: .now)
        let image = ClipboardItem(content: .image(png: Data("연구보고서.pdf".utf8)), date: .now)
        let model = ClipboardPickerModel(items: [inFolder, image, files], autoPaste: false)
        model.query = "보고서.pdf"
        try await waitForSearch(model)
        XCTAssertEqual(model.items, [files])
        XCTAssertEqual(model.matchPreview(for: files), filename)
        var selected: ClipboardItem?
        model.onChoose = { selected = $0 }
        model.chooseSelected()
        XCTAssertEqual(selected, files, "여러 파일을 복사한 원래 항목을 선택해야 한다")
    }

    func testShowsAllMatchesAndTracksUpdatedHistoryWithoutChoosingStaleResults() async throws {
        let history = items(32)
        let model = ClipboardPickerModel(items: history, autoPaste: false)
        model.query = "item"
        try await waitForSearch(model)
        XCTAssertEqual(model.items, history)
        model.move(22)
        let newest = ClipboardItem(content: .text("new item"), date: .now)
        model.updateHistory([newest] + history)
        try await waitForSearch(model)
        XCTAssertEqual(model.items[model.selected].id, history[22].id)
        model.query = "item-"
        model.query = "item-31"
        var chosen: ClipboardItem?
        model.onChoose = { chosen = $0 }
        model.chooseSelected()
        XCTAssertNil(chosen, "새 검색 결과가 도착할 때까지 이전 항목을 선택할 수 없다")
        try await waitForSearch(model)
        XCTAssertEqual(model.items, [history[31]])
        model.updateHistory([])
        model.chooseSelected()
        XCTAssertNil(chosen)
        XCTAssertTrue(model.items.isEmpty)
    }

    func testSearchOrdersOnlyMatchingPinsFirstAndKeepsSelectionAcrossOverlappingUpdates() async throws {
        var history = items(28)
        for i in [1, 23, 26] { history[i].isPinned = true }
        let model = ClipboardPickerModel(items: history, autoPaste: false)
        model.query = "item-2"
        try await waitForSearch(model)
        XCTAssertEqual(model.items, [23, 26, 2, 20, 21, 22, 24, 25, 27].map { history[$0] })
        model.selected = try XCTUnwrap(model.items.firstIndex { $0.id == history[25].id })
        history[25].isPinned = true
        model.updateHistory(history)
        history[26].isPinned = false
        model.updateHistory(history)
        try await waitForSearch(model)
        XCTAssertEqual(model.items, [23, 25, 2, 20, 21, 22, 24, 26, 27].map { history[$0] })
        var chosen: ClipboardItem?
        model.onChoose = { chosen = $0 }
        _ = model.handle(keyCode: 36, characters: "\r")
        XCTAssertEqual(chosen, history[25])
    }

    func testCommandPRequestsPinAndUnpinWithoutChoosingOrChangingSelection() {
        let text = ClipboardItem(content: .text("메모"), date: .now)
        var file = ClipboardItem(content: .files([URL(fileURLWithPath: "/tmp/file.ext")]), date: .now)
        let image = ClipboardItem(content: .image(png: Data()), date: .now)
        let model = ClipboardPickerModel(items: [text, file, image], autoPaste: true)
        var requests: [(pinned: Bool, id: UUID)] = []
        model.onSetPinned = { requests.append(($0, $1)) }
        model.onChoose = { _ in XCTFail("고정 단축키로 붙여넣기를 실행하면 안 된다") }
        XCTAssertFalse(model.handle(keyCode: 35, characters: "p"))
        XCTAssertTrue(model.handle(keyCode: 35, characters: "p", command: true))
        model.move(1)
        XCTAssertTrue(model.handle(keyCode: 35, characters: "p", command: true))
        file.isPinned = true
        model.updateHistory([text, file, image])
        XCTAssertEqual(model.items[model.selected], file)
        XCTAssertTrue(model.handle(keyCode: 35, characters: "p", command: true))
        model.selected = 2
        XCTAssertTrue(model.handle(keyCode: 35, characters: "p", command: true))
        model.updateHistory([])
        XCTAssertTrue(model.handle(keyCode: 35, characters: "p", command: true))
        XCTAssertEqual(requests.map(\.pinned), [true, true, false])
        XCTAssertEqual(requests.map(\.id), [text.id, file.id, file.id])
    }

    func testArrowsMoveAndClamp() {
        let model = ClipboardPickerModel(items: items(3), autoPaste: false)
        XCTAssertTrue(model.handle(keyCode: 126, characters: nil))
        XCTAssertEqual(model.selected, 0, "맨 위에서 위로 가도 넘어가지 않는다")
        _ = model.handle(keyCode: 125, characters: nil)
        _ = model.handle(keyCode: 125, characters: nil)
        _ = model.handle(keyCode: 125, characters: nil)
        XCTAssertEqual(model.selected, 2)
    }

    func testEnterChoosesSelected() {
        let model = ClipboardPickerModel(items: items(3), autoPaste: false)
        var chosen: ClipboardItem?
        model.onChoose = { chosen = $0 }
        _ = model.handle(keyCode: 125, characters: nil)
        XCTAssertTrue(model.handle(keyCode: 36, characters: "\r"))
        XCTAssertEqual(chosen, model.items[1])
    }

    func testDigitsTypeIntoSearchAndCommandDigitsChooseDirectly() {
        let model = ClipboardPickerModel(items: items(3), autoPaste: false)
        var chosen: [ClipboardItem] = []
        model.onChoose = { chosen.append($0) }
        XCTAssertFalse(model.handle(keyCode: 20, characters: "3"))
        XCTAssertTrue(chosen.isEmpty)
        XCTAssertTrue(model.handle(keyCode: 20, characters: "3", command: true))
        XCTAssertEqual(chosen, [model.items[2]])
        XCTAssertTrue(model.handle(keyCode: 21, characters: "4", command: true))
        XCTAssertEqual(chosen.count, 1)
        XCTAssertFalse(model.handle(keyCode: 29, characters: "0"))
        XCTAssertFalse(model.handle(keyCode: 0, characters: "a"))
        XCTAssertFalse(model.handle(keyCode: 0, characters: "a", command: true))
    }

    func testEscapeCloses() {
        let model = ClipboardPickerModel(items: items(1), autoPaste: false)
        var closed = false
        model.onClose = { closed = true }
        XCTAssertTrue(model.handle(keyCode: 53, characters: nil))
        XCTAssertTrue(closed)
    }

    func testEmptyListIsSafe() {
        let model = ClipboardPickerModel(items: [], autoPaste: false)
        var chosen = false
        model.onChoose = { _ in chosen = true }
        _ = model.handle(keyCode: 125, characters: nil)
        _ = model.handle(keyCode: 36, characters: "\r")
        XCTAssertEqual(model.selected, 0)
        XCTAssertFalse(chosen)
    }

    func testCommandYPreviewsAndCommandDeleteRemovesOnlyWithoutQuery() {
        let list = items(3)
        let model = ClipboardPickerModel(items: list, autoPaste: true)
        var removed: [UUID] = []
        model.onRemoveItem = { removed.append($0) }
        XCTAssertTrue(model.handle(keyCode: 16, characters: "y", command: true))
        XCTAssertEqual(model.previewItem?.id, model.items[0].id)
        XCTAssertFalse(model.handle(keyCode: 51, characters: "\u{7f}", command: true), "읽는 중에는 지우지 않는다")
        XCTAssertTrue(model.handle(keyCode: 16, characters: "y", command: true))
        XCTAssertNil(model.previewItem)
        XCTAssertTrue(model.handle(keyCode: 51, characters: "\u{7f}", command: true))
        XCTAssertEqual(removed, [model.items[0].id])
        XCTAssertTrue(model.handle(keyCode: 51, characters: "\u{7f}", command: true, isRepeat: true))
        XCTAssertEqual(removed.count, 1, "누르고 있어도 한 건만 지운다")
        model.query = "item"
        XCTAssertFalse(model.handle(keyCode: 51, characters: "\u{7f}", command: true), "검색어가 있으면 검색 칸의 몫이다")
        XCTAssertEqual(removed.count, 1)
    }

    func testHoldingPreviewShortcutOpensOnce() {
        let model = ClipboardPickerModel(items: items(1), autoPaste: true)
        XCTAssertTrue(model.handle(keyCode: 16, characters: "y", command: true))
        for _ in 0 ..< 3 { XCTAssertTrue(model.handle(keyCode: 16, characters: "y", command: true, isRepeat: true)) }
        XCTAssertNotNil(model.previewItem)
    }
}
