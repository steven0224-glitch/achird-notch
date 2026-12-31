@testable import AchirdCore
import CoreGraphics
import Foundation
import ImageIO
import PDFKit
import UniformTypeIdentifiers
import XCTest

/// 선반의 파일 도구(용량 줄이기·형식 바꾸기·글자 추출)에서 내용이 말없이 줄어드는 길을 막는다.
final class FileToolAuditTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("file-tool-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: dir) }

    private func image(_ side: Int, seed: UInt8, space: CGColorSpace, bytes: Int, info: UInt32) throws -> CGImage {
        let ctx = try XCTUnwrap(CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * bytes, space: space, bitmapInfo: info))
        let buffer = try XCTUnwrap(ctx.data).bindMemory(to: UInt8.self, capacity: side * side * bytes)
        var state = UInt32(seed) + 1
        for i in 0 ..< side * side * bytes {
            state = state &* 1_664_525 &+ 1_013_904_223
            buffer[i] = UInt8(truncatingIfNeeded: state >> 24)
        }
        return try XCTUnwrap(ctx.makeImage())
    }

    func testAnimatedPNGIsNotFlattenedToItsFirstFrame() throws {
        let url = dir.appendingPathComponent("움직임.png")
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 3, nil))
        let frame = [kCGImagePropertyPNGDictionary: [kCGImagePropertyAPNGDelayTime: 0.1]] as CFDictionary
        for seed in 0 ..< 3 {
            CGImageDestinationAddImage(destination, try image(400, seed: UInt8(seed * 40), space: CGColorSpaceCreateDeviceRGB(), bytes: 4,
                                                              info: CGImageAlphaInfo.noneSkipLast.rawValue), frame)
        }
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        XCTAssertEqual(CGImageSourceCreateWithURL(url as CFURL, nil).map(CGImageSourceGetCount), 3)

        XCTAssertFalse(MediaOptimizer.supports(fileURL: url))
        XCTAssertThrowsError(try MediaOptimizer.optimizeImage(at: url, maxPixel: 200, quality: 0.7))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path).count, 1)
    }

    func testCMYKPhotoConvertsToEveryTarget() throws {
        let url = dir.appendingPathComponent("인쇄용.jpg")
        let cmyk = try image(64, seed: 0, space: CGColorSpaceCreateDeviceCMYK(), bytes: 4, info: CGImageAlphaInfo.none.rawValue)
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, cmyk, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        for target in [UTType.png, .heic] {
            let out = try MediaOptimizer.convertImage(at: url, to: target, quality: 0.8)
            let source = try XCTUnwrap(CGImageSourceCreateWithURL(out as CFURL, nil))
            XCTAssertEqual(CGImageSourceCreateImageAtIndex(source, 0, nil)?.width, 64, target.identifier)
        }
    }

    func testLongPDFIsReportedAsCut() async throws {
        for (pages, cut) in [(TextRecognizer.maxPDFPages, false), (TextRecognizer.maxPDFPages + 1, true)] {
            let url = dir.appendingPathComponent("\(pages)쪽.pdf")
            let document = PDFDocument()
            for index in 0 ..< pages { document.insert(PDFPage(), at: index) }
            XCTAssertTrue(document.write(to: url))
            let result = await TextRecognizer.exceedsPageLimit(url)
            XCTAssertEqual(result, cut, "\(pages)쪽")
        }
    }
}
