import CoreGraphics
import CoreText
import ImageIO
import PDFKit
import UniformTypeIdentifiers
import XCTest
@testable import AchirdCore

final class MediaOptimizerTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("MediaOptimizerTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    /// 그라데이션 + 잡음이라 JPEG 이 충분히 크다. Display P3 로 그린다.
    private func noisyImage(width: Int, height: Int) throws -> CGImage {
        let p3 = try XCTUnwrap(CGColorSpace(name: CGColorSpace.displayP3))
        let ctx = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                          space: p3, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let bytes = try XCTUnwrap(ctx.data).assumingMemoryBound(to: UInt8.self)
        let stride = ctx.bytesPerRow
        var seed: UInt32 = 12345
        for y in 0..<height {
            for x in 0..<width {
                seed = seed &* 1664525 &+ 1013904223
                let noise = Int(seed >> 28)
                let p = bytes + y * stride + x * 4
                p[0] = UInt8(min(255, x * 255 / width + noise))
                p[1] = UInt8(min(255, y * 255 / height + noise))
                p[2] = UInt8(min(255, 128 + noise * 4))
                p[3] = 255
            }
        }
        return try XCTUnwrap(ctx.makeImage())
    }

    private func writeJPEG(_ image: CGImage, to url: URL, orientation: Int?) throws {
        let dest = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        var props: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: 0.95]
        if let orientation { props[kCGImagePropertyOrientation] = orientation }
        CGImageDestinationAddImage(dest, image, props as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
    }

    private func properties(_ url: URL) throws -> [CFString: Any] {
        let src = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
        return try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any])
    }

    private func size(_ url: URL) throws -> Int {
        try XCTUnwrap(FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int)
    }

    func testImageShrinksAndKeepsOrientation() throws {
        let src = root.appendingPathComponent("big.jpg")
        try writeJPEG(noisyImage(width: 4000, height: 3000), to: src, orientation: 6)
        let before = try Data(contentsOf: src)
        XCTAssertEqual(try properties(src)[kCGImagePropertyOrientation] as? Int, 6)
        XCTAssertTrue((try properties(src)[kCGImagePropertyProfileName] as? String ?? "").contains("P3"))

        let out = try MediaOptimizer.optimizeImage(at: src, maxPixel: 2560, quality: 0.7)

        XCTAssertEqual(out.lastPathComponent, "big-optimized.jpg")
        let p = try properties(out)
        XCTAssertEqual(max(p[kCGImagePropertyPixelWidth] as? Int ?? 0, p[kCGImagePropertyPixelHeight] as? Int ?? 0), 2560)
        XCTAssertEqual(p[kCGImagePropertyOrientation] as? Int, 6)
        XCTAssertTrue((p[kCGImagePropertyProfileName] as? String ?? "").contains("P3"), "\(p[kCGImagePropertyProfileName] ?? "nil")")
        XCTAssertEqual(try Data(contentsOf: src), before)
        XCTAssertLessThan(try size(out), before.count)
    }

    func testSmallImageIsNotUpscaled() throws {
        let src = root.appendingPathComponent("small.jpg")
        try writeJPEG(noisyImage(width: 1000, height: 800), to: src, orientation: nil)
        let out = try MediaOptimizer.optimizeImage(at: src, maxPixel: 2560, quality: 0.5)
        let p = try properties(out)
        XCTAssertEqual(p[kCGImagePropertyPixelWidth] as? Int, 1000)
        XCTAssertEqual(p[kCGImagePropertyPixelHeight] as? Int, 800)
    }

    func testOutputNameKoreanCollision() throws {
        let src = root.appendingPathComponent("사진 1.jpg".precomposedStringWithCanonicalMapping)
        try writeJPEG(noisyImage(width: 3000, height: 2000), to: src, orientation: nil)
        let taken = FileNaming.uniqueURL(in: root, base: "사진 1", ext: "jpg", suffix: "-optimized")
        try Data("x".utf8).write(to: taken)
        XCTAssertEqual(taken.lastPathComponent, "사진 1-optimized.jpg".precomposedStringWithCanonicalMapping)

        let out = try MediaOptimizer.optimizeImage(at: src, maxPixel: 1600, quality: 0.6)

        let expected = "사진 1-optimized-2.jpg".precomposedStringWithCanonicalMapping
        XCTAssertEqual(Array(out.lastPathComponent.unicodeScalars), Array(expected.unicodeScalars))
        let listed = try FileManager.default.contentsOfDirectory(atPath: root.path)
        XCTAssertTrue(listed.contains { Array($0.unicodeScalars) == Array(expected.unicodeScalars) })
        XCTAssertEqual(try Data(contentsOf: taken), Data("x".utf8), "기존 파일은 그대로")
    }

    func testNeverOverwritesExistingOutput() throws {
        // 이름을 정한 뒤 쓰기 전에 같은 이름이 생기면 덮어쓰지 않고 실패해야 한다.
        let src = root.appendingPathComponent("a.jpg")
        try writeJPEG(noisyImage(width: 3000, height: 2000), to: src, orientation: nil)
        let target = FileNaming.uniqueURL(in: root, base: "a", ext: "jpg", suffix: "-optimized")
        let marker = Data("keep".utf8)
        try marker.write(to: target)
        XCTAssertThrowsError(try MediaOptimizer.write(Data("new".utf8), to: target))
        XCTAssertEqual(try Data(contentsOf: target), marker)
    }

    func testImageNoGainThrowsAndLeavesNoOutput() throws {
        let src = root.appendingPathComponent("tiny.jpg")
        try writeJPEG(noisyImage(width: 64, height: 64), to: src, orientation: nil)
        // 품질 1.0 으로 다시 인코딩하면 원본(0.95)보다 커진다.
        XCTAssertThrowsError(try MediaOptimizer.optimizeImage(at: src, maxPixel: 2560, quality: 1.0)) {
            XCTAssertEqual($0 as? MediaOptimizerError, .noGain)
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path), ["tiny.jpg"])
    }

    func testPNGStaysPNGAndShrinks() throws {
        let src = root.appendingPathComponent("shot.png")
        let dest = try XCTUnwrap(CGImageDestinationCreateWithURL(src as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, try noisyImage(width: 3000, height: 2000), nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        let out = try MediaOptimizer.optimizeImage(at: src, maxPixel: 1500, quality: 0.7)
        XCTAssertEqual(out.pathExtension, "png")
        XCTAssertEqual(try properties(out)[kCGImagePropertyPixelWidth] as? Int, 1500)
        XCTAssertLessThan(try size(out), try size(src))
    }

    func testPNGKeepsOrientationAndProfile() throws {
        let src = root.appendingPathComponent("rot.png")
        let dest = try XCTUnwrap(CGImageDestinationCreateWithURL(src as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, try noisyImage(width: 3000, height: 2000), [kCGImagePropertyOrientation: 8] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        let out = try MediaOptimizer.optimizeImage(at: src, maxPixel: 1500, quality: 0.7)
        let p = try properties(out)
        XCTAssertEqual(p[kCGImagePropertyOrientation] as? Int, 8)
        XCTAssertTrue((p[kCGImagePropertyProfileName] as? String ?? "").contains("P3"), "\(p[kCGImagePropertyProfileName] ?? "nil")")
    }

    func testFailedWriteRemovesTruncatedOutput() throws {
        let target = root.appendingPathComponent("cut-optimized.jpg")
        // 파일 크기 한도를 1MB 로 낮춰 쓰기를 중간에 실패시킨다(SIGXFSZ 는 무시해 오류로 받는다).
        var old = rlimit()
        XCTAssertEqual(getrlimit(RLIMIT_FSIZE, &old), 0)
        let previousHandler = signal(SIGXFSZ, SIG_IGN)
        var limited = old
        limited.rlim_cur = 1_000_000
        XCTAssertEqual(setrlimit(RLIMIT_FSIZE, &limited), 0)
        var failure: Error?
        do { try MediaOptimizer.write(Data(count: 3_000_000), to: target) } catch { failure = error }
        setrlimit(RLIMIT_FSIZE, &old)
        signal(SIGXFSZ, previousHandler)

        XCTAssertNotNil(failure, "오류가 그대로 올라간다")
        XCTAssertFalse(FileManager.default.fileExists(atPath: target.path), "잘린 파일이 남지 않는다")
    }

    func testExistingFileSurvivesEEXISTAndNameIsRepicked() throws {
        let marker = Data("mine".utf8)
        var raced: URL?
        let out = try MediaOptimizer.writeUniquely(Data("new".utf8), in: root, base: "r", ext: "jpg") { picked in
            guard raced == nil else { return }
            raced = picked
            try? marker.write(to: picked)   // 이름을 정한 직후 남이 같은 이름을 만든다
        }
        XCTAssertEqual(raced?.lastPathComponent, "r-optimized.jpg")
        XCTAssertEqual(try Data(contentsOf: try XCTUnwrap(raced)), marker, "남의 파일은 지우지 않는다")
        XCTAssertEqual(out.lastPathComponent, "r-optimized-2.jpg")
        XCTAssertEqual(try Data(contentsOf: out), Data("new".utf8))
    }

    func testEEXISTGivesUpAfterThreeAttempts() throws {
        var attempts = 0
        XCTAssertThrowsError(try MediaOptimizer.writeUniquely(Data("new".utf8), in: root, base: "g", ext: "jpg") { picked in
            attempts += 1
            try? Data("x".utf8).write(to: picked)
        })
        XCTAssertEqual(attempts, 3)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path).count, 3)
    }

    func testHEICStaysHEICAndKeepsOrientation() throws {
        let src = root.appendingPathComponent("live.heic")
        let dest = try XCTUnwrap(CGImageDestinationCreateWithURL(src as CFURL, UTType.heic.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, try noisyImage(width: 3000, height: 2000),
                                   [kCGImageDestinationLossyCompressionQuality: 0.95, kCGImagePropertyOrientation: 3] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        let out = try MediaOptimizer.optimizeImage(at: src, maxPixel: 1500, quality: 0.5)
        XCTAssertEqual(out.pathExtension, "heic")
        let p = try properties(out)
        XCTAssertEqual(p[kCGImagePropertyPixelWidth] as? Int, 1500)
        XCTAssertEqual(p[kCGImagePropertyOrientation] as? Int, 3)
        XCTAssertLessThan(try size(out), try size(src))
    }

    func testUnsupportedFileThrows() throws {
        let txt = root.appendingPathComponent("a.txt")
        try Data("hello".utf8).write(to: txt)
        XCTAssertThrowsError(try MediaOptimizer.optimizeImage(at: txt, maxPixel: 100, quality: 0.5)) {
            XCTAssertEqual($0 as? MediaOptimizerError, .unsupportedFile)
        }
        XCTAssertThrowsError(try MediaOptimizer.optimizePDF(at: txt)) {
            XCTAssertEqual($0 as? MediaOptimizerError, .unreadableFile)
        }
    }

    func testSupportsByType() {
        for ext in ["jpg", "jpeg", "png", "heic", "pdf"] { XCTAssertTrue(MediaOptimizer.supports(fileURL: root.appendingPathComponent("a.\(ext)")), ext) }
        for ext in ["txt", "zip", "gif", "mp4"] { XCTAssertFalse(MediaOptimizer.supports(fileURL: root.appendingPathComponent("a.\(ext)")), ext) }
    }

    // MARK: 형식 바꾸기

    func testConvertKeepsOriginalBakesOrientationAndNeverOverwrites() throws {
        let src = root.appendingPathComponent("사진.jpg")
        try writeJPEG(noisyImage(width: 60, height: 40), to: src, orientation: 6)
        let before = try Data(contentsOf: src)
        for target in [UTType.png, .heic] {
            XCTAssertTrue(MediaOptimizer.canConvert(fileURL: src, to: target))
            let out = try MediaOptimizer.convertImage(at: src, to: target, quality: 0.8)
            let source = try XCTUnwrap(CGImageSourceCreateWithURL(out as CFURL, nil))
            XCTAssertEqual(CGImageSourceGetType(source) as String?, target.identifier)
            let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
            XCTAssertEqual([image.width, image.height], [40, 60], "방향 6 은 옆으로 누운 사진")
        }
        let second = try MediaOptimizer.convertImage(at: src, to: .png, quality: 0.8)
        XCTAssertEqual(second.lastPathComponent.precomposedStringWithCanonicalMapping, "사진-2.png")
        XCTAssertEqual(try Data(contentsOf: src), before)
        XCTAssertFalse(MediaOptimizer.canConvert(fileURL: src, to: .jpeg), "같은 형식")
        XCTAssertFalse(MediaOptimizer.canConvert(fileURL: root.appendingPathComponent("a.pdf"), to: .png))
    }

    func testTransparentPNGBecomesWhiteBackedJPEG() throws {
        let ctx = try XCTUnwrap(CGContext(data: nil, width: 16, height: 16, bitsPerComponent: 8, bytesPerRow: 0,
                                          space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let src = root.appendingPathComponent("clear.png")
        let dest = try XCTUnwrap(CGImageDestinationCreateWithURL(src as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, try XCTUnwrap(ctx.makeImage()), nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        let out = try MediaOptimizer.convertImage(at: src, to: .jpeg, quality: 0.9)
        XCTAssertEqual(out.pathExtension, "jpg")
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(out as CFURL, nil))
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        var pixel = [UInt8](repeating: 0, count: 4)
        let read = try XCTUnwrap(CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                           space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        read.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        XCTAssertGreaterThan(Int(pixel[0]), 250)
    }

    func testMergeKeepsOrderAndPageSizesAndRefusesBrokenFiles() throws {
        let a = root.appendingPathComponent("첫째.pdf"), b = root.appendingPathComponent("b.pdf")
        try makePDF(at: a, mediaBox: CGRect(x: 0, y: 0, width: 200, height: 300)) { _ in }
        try makePDF(at: b, mediaBox: CGRect(x: 0, y: 0, width: 400, height: 100)) { _ in }
        let out = try MediaOptimizer.mergePDFs([a, b])
        XCTAssertEqual(out.lastPathComponent.precomposedStringWithCanonicalMapping, "첫째-합침.pdf")
        let doc = try XCTUnwrap(PDFDocument(url: out))
        XCTAssertEqual((0 ..< doc.pageCount).map { doc.page(at: $0)!.bounds(for: .mediaBox).width }, [200, 400])
        let broken = root.appendingPathComponent("broken.pdf")
        try Data("x".utf8).write(to: broken)
        let count = try FileManager.default.contentsOfDirectory(atPath: root.path).count
        XCTAssertThrowsError(try MediaOptimizer.mergePDFs([a, broken]))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path).count, count)
    }

    func testConvertKeepsResolutionAndDateAndSkipsMultiPageImages() throws {
        let src = root.appendingPathComponent("retina.tiff"), image = try noisyImage(width: 40, height: 20)
        func write(_ url: URL, pages: Int) throws {
            let dest = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.tiff.identifier as CFString, pages, nil))
            for _ in 0 ..< pages {
                CGImageDestinationAddImage(dest, image, [kCGImagePropertyDPIWidth: 144, kCGImagePropertyDPIHeight: 144, kCGImagePropertyOrientation: 6,
                    kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: "2026:12:01 10:00:00"]] as CFDictionary)
            }
            XCTAssertTrue(CGImageDestinationFinalize(dest))
        }
        try write(src, pages: 1)
        for target in MediaOptimizer.imageTargets {
            let made = try properties(MediaOptimizer.convertImage(at: src, to: target, quality: 0.8))
            XCTAssertEqual(try XCTUnwrap(made[kCGImagePropertyDPIWidth] as? Double), 144, accuracy: 0.5, target.identifier)
            XCTAssertEqual((made[kCGImagePropertyExifDictionary] as? [CFString: Any])?[kCGImagePropertyExifDateTimeOriginal] as? String,
                           "2026:12:01 10:00:00", target.identifier)
            XCTAssertEqual(made[kCGImagePropertyOrientation] as? Int ?? 1, 1, target.identifier)
            XCTAssertEqual(made[kCGImagePropertyPixelWidth] as? Int, 20, target.identifier)
        }
        let scan = root.appendingPathComponent("scan.tiff")
        try write(scan, pages: 2)
        XCTAssertTrue(MediaOptimizer.canConvert(fileURL: src, to: .png))
        XCTAssertFalse(MediaOptimizer.canConvert(fileURL: scan, to: .png), "첫 쪽만 남게 된다")
    }

    func testMergeKeepsBookmarks() throws {
        let a = root.appendingPathComponent("a.pdf"), b = root.appendingPathComponent("b.pdf")
        for url in [a, b] { try makePDF(at: url, mediaBox: CGRect(x: 0, y: 0, width: 200, height: 300)) { _ in } }
        let source = try XCTUnwrap(PDFDocument(url: b)), chapter = PDFOutline(), outline = PDFOutline()
        chapter.label = "1장"
        chapter.destination = PDFDestination(page: try XCTUnwrap(source.page(at: 0)), at: CGPoint(x: 0, y: 250))
        outline.insertChild(chapter, at: 0)
        source.outlineRoot = outline
        // PDFKit 은 쪽이 바뀌지 않은 문서를 원본 그대로 내보내 책갈피가 저장되지 않는다.
        source.insert(PDFPage(), at: 1)
        source.removePage(at: 1)
        let marked = root.appendingPathComponent("책.pdf")
        XCTAssertTrue(source.write(to: marked))
        let merged = try XCTUnwrap(PDFDocument(url: MediaOptimizer.mergePDFs([a, marked])))
        let file = try XCTUnwrap(merged.outlineRoot?.child(at: 1)), found = try XCTUnwrap(file.child(at: 0))
        XCTAssertEqual(file.label?.precomposedStringWithCanonicalMapping, "책")
        XCTAssertEqual(found.label, "1장")
        XCTAssertEqual(merged.index(for: try XCTUnwrap(found.destination?.page)), 1)
        XCTAssertNil(PDFDocument(url: try MediaOptimizer.mergePDFs([a, b]))?.outlineRoot, "책갈피가 없던 문서에는 만들지 않는다")
    }

    // MARK: PDF

    private func makePDF(at url: URL, mediaBox: CGRect, draw: (CGContext) throws -> Void) throws {
        var box = mediaBox
        let ctx = try XCTUnwrap(CGContext(url as CFURL, mediaBox: &box, nil))
        ctx.beginPDFPage(nil)
        try draw(ctx)
        ctx.endPDFPage()
        ctx.closePDF()
    }

    func testPDFNoGainThrows() throws {
        let src = root.appendingPathComponent("text.pdf")
        try makePDF(at: src, mediaBox: CGRect(x: 0, y: 0, width: 595, height: 842)) { ctx in
            let font = CTFontCreateWithName("Helvetica" as CFString, 24, nil)
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: "Hello achird", attributes: [.font: font]))
            ctx.textPosition = CGPoint(x: 72, y: 700)
            CTLineDraw(line, ctx)
        }
        XCTAssertThrowsError(try MediaOptimizer.optimizePDF(at: src)) {
            XCTAssertEqual($0 as? MediaOptimizerError, .noGain)
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path), ["text.pdf"])
    }

    func testPDFWithLargeImageShrinksAndKeepsPageSize() throws {
        let src = root.appendingPathComponent("scan.pdf")
        let a4 = CGRect(x: 0, y: 0, width: 595, height: 842)
        let image = try noisyImage(width: 4000, height: 3000)
        try makePDF(at: src, mediaBox: a4) { $0.draw(image, in: a4.insetBy(dx: 36, dy: 200)) }
        let rotated = try XCTUnwrap(PDFDocument(url: src))
        rotated.page(at: 0)?.rotation = 90
        rotated.page(at: 0)?.addAnnotation(PDFAnnotation(bounds: CGRect(x: 40, y: 40, width: 100, height: 20), forType: .link, withProperties: nil))
        XCTAssertTrue(rotated.write(to: src))
        let before = try Data(contentsOf: src)

        let out = try MediaOptimizer.optimizePDF(at: src)

        XCTAssertEqual(out.lastPathComponent, "scan-optimized.pdf")
        XCTAssertLessThan(try size(out), before.count)
        XCTAssertEqual(try Data(contentsOf: src), before)
        let doc = try XCTUnwrap(PDFDocument(url: out))
        XCTAssertEqual(doc.pageCount, 1)
        XCTAssertEqual(doc.page(at: 0)?.rotation, 90)
        XCTAssertEqual(doc.page(at: 0)?.annotations.count, 1, "주석·링크를 쪽에 굽지 않는다")
        let bounds = try XCTUnwrap(doc.page(at: 0)).bounds(for: .mediaBox)
        XCTAssertEqual(bounds.size.width, 595, accuracy: 0.5)
        XCTAssertEqual(bounds.size.height, 842, accuracy: 0.5, "Letter 로 잘리지 않는다")
    }
}
