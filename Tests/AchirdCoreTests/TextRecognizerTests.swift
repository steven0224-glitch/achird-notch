import AppKit
import CoreText
import ImageIO
import PDFKit
import UniformTypeIdentifiers
import XCTest
@testable import AchirdCore

final class TextRecognizerTests: XCTestCase {
    private var root: URL!
    private let languages = ["ko-KR", "en-US"]

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("TextRecognizerTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    /// 흰 배경 1200×300 에 CoreText 로 두 줄을 그린다.
    private func renderedImage(_ lines: [String] = ["Hello achird 2026", "안녕하세요"]) throws -> CGImage {
        let width = 1200, height = 300
        let ctx = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                          space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
        let font = CTFontCreateUIFontForLanguage(.system, 84, nil)!
        for (i, text) in lines.enumerated() {
            let attributed = NSAttributedString(string: text, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font])
            ctx.textPosition = CGPoint(x: 48, y: CGFloat(height) - 110 - CGFloat(i) * 110)
            CTLineDraw(CTLineCreateWithAttributedString(attributed), ctx)
        }
        return try XCTUnwrap(ctx.makeImage())
    }

    private func writePNG(_ image: CGImage, name: String) throws -> URL {
        let url = root.appendingPathComponent(name)
        let dest = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        return url
    }

    private func writePDF(pages: Int, image: CGImage, name: String = "scan.pdf") throws -> URL {
        let doc = PDFDocument()
        let nsImage = NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
        for i in 0..<pages { doc.insert(try XCTUnwrap(PDFPage(image: nsImage)), at: i) }
        let url = root.appendingPathComponent(name)
        XCTAssertTrue(doc.write(to: url))
        return url
    }

    func testRecognizesRenderedText() async throws {
        let text = try await TextRecognizer.recognize(renderedImage(), languages: languages)
        XCTAssertTrue(text.contains("Hello"), text)
        XCTAssertTrue(text.contains("2026"), text)
        XCTAssertTrue(text.contains("안녕"), text)
        // 줄은 \n 으로 이어진다.
        XCTAssertTrue(text.contains("\n"), text)
    }

    func testRecognizesImageFile() async throws {
        let url = try writePNG(renderedImage(), name: "shot.png")
        let text = try await TextRecognizer.recognize(fileURL: url, languages: languages)
        XCTAssertTrue(text.contains("2026"), text)
    }

    func testRecognizesOriginalClipboardPNGDataLocally() async throws {
        let bytes = NSMutableData()
        let writer = try XCTUnwrap(CGImageDestinationCreateWithData(bytes, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(writer, try renderedImage(), nil)
        XCTAssertTrue(CGImageDestinationFinalize(writer))
        let text = try await TextRecognizer.recognize(png: bytes as Data, languages: languages)
        XCTAssertTrue(text.contains("Hello") && text.contains("안녕") && text.contains("2026"), text)
    }

    func testInvalidClipboardImageDataFailsWithoutReadingAFile() async {
        do {
            _ = try await TextRecognizer.recognize(png: Data([0x50, 0x4b, 3, 4]), languages: languages)
            XCTFail("이미지가 아닌 데이터")
        } catch {
            XCTAssertEqual(error as? TextRecognizerError, .unreadableFile)
        }
    }

    func testRecognizesPDF() async throws {
        let url = try writePDF(pages: 1, image: renderedImage())
        let text = try await TextRecognizer.recognize(fileURL: url, languages: languages)
        XCTAssertTrue(text.contains("2026"), text)
    }

    func testPDFRenderAppliesPageRotationAt2x() throws {
        // Vision 은 거꾸로·옆으로 누운 글자도 읽으므로 내용이 아니라 그려진 크기와 표식(왼쪽 위 검은 네모) 위치로 회전 적용을 확인한다.
        let marked = try XCTUnwrap(CGContext(data: nil, width: 1200, height: 300, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        marked.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        marked.fill(CGRect(x: 0, y: 0, width: 1200, height: 300))
        marked.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
        marked.fill(CGRect(x: 0, y: 200, width: 100, height: 100)) // CG 는 y 가 위로 자라므로 이미지의 왼쪽 위
        let image = try XCTUnwrap(marked.makeImage())
        let page = try XCTUnwrap(PDFPage(image: NSImage(cgImage: image, size: NSSize(width: 1200, height: 300))))

        let flat = try TextRecognizer.render(page)
        XCTAssertEqual([flat.width, flat.height], [2400, 600])
        XCTAssertTrue(try isDark(flat, x: 20, y: 20))
        XCTAssertFalse(try isDark(flat, x: flat.width - 20, y: 20))

        // 시계 방향 90도: 왼쪽 위 표식이 오른쪽 위로 간다.
        page.rotation = 90
        let turned = try TextRecognizer.render(page)
        XCTAssertEqual([turned.width, turned.height], [600, 2400])
        XCTAssertTrue(try isDark(turned, x: turned.width - 20, y: 20))
        XCTAssertFalse(try isDark(turned, x: 20, y: 20))
    }

    /// 위에서부터 센 (x, y) 픽셀이 어두운지.
    private func isDark(_ image: CGImage, x: Int, y: Int) throws -> Bool {
        let ctx = try XCTUnwrap(CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                                          space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let data = try XCTUnwrap(ctx.data).assumingMemoryBound(to: UInt8.self)
        return data[y * ctx.bytesPerRow + x * 4] < 64
    }

    func testPDFStopsAtTwentyPages() async throws {
        // 글자가 없는 작은 쪽 25장: 앞 20쪽만 처리하고 진행률이 쪽마다 한 번씩 온다.
        let blank = try renderedImage([])
        let url = try writePDF(pages: 25, image: blank)
        let calls = ProgressLog()
        _ = try await TextRecognizer.recognize(fileURL: url, languages: languages) { calls.add($0) }
        XCTAssertEqual(calls.values.count, TextRecognizer.maxPDFPages)
        XCTAssertEqual(calls.values.last, 1)
    }

    func testUnsupportedFileThrows() async throws {
        let url = root.appendingPathComponent("a.zip")
        try Data([0x50, 0x4B, 0x03, 0x04]).write(to: url)
        do {
            _ = try await TextRecognizer.recognize(fileURL: url, languages: languages)
            XCTFail("zip 은 지원하지 않는다")
        } catch {
            XCTAssertEqual(error as? TextRecognizerError, .unsupportedFile)
        }
    }

    func testUnknownLanguageFallsBackToDefault() async throws {
        let text = try await TextRecognizer.recognize(renderedImage(), languages: ["xx-XX"])
        XCTAssertTrue(text.contains("2026"), text)
    }
}

private final class ProgressLog: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [Double] = []
    var values: [Double] { lock.withLock { stored } }
    func add(_ v: Double) { lock.withLock { stored.append(v) } }
}
