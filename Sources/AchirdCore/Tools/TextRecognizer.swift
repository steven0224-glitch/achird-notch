import CoreGraphics
import Foundation
import ImageIO
import PDFKit
import UniformTypeIdentifiers
import Vision

public enum TextRecognizerError: Error, Equatable, Sendable {
    /// 이미지도 PDF 도 아닌 파일.
    case unsupportedFile
    /// 이미지를 디코드하지 못했거나 PDF 가 열리지 않음(암호가 걸린 PDF 포함).
    case unreadableFile
    case renderFailed
}

/// 기기 안에서 Vision 으로 글자를 읽는다. 이미지는 디스크에 쓰지 않고, 네트워크도 쓰지 않는다.
public enum TextRecognizer {
    public static let maxPDFPages = 20
    private static let pdfScale: CGFloat = 2
    /// 큰 판형(포스터 등) PDF 쪽이 메모리를 터뜨리지 않도록 렌더 결과의 긴 변 상한(픽셀).
    private static let maxRenderedSide: CGFloat = 6000
    private static let maxImageSide = 8192

    /// 이미지에서 글자를 읽어 줄마다 `\n` 으로 이어 돌려준다. 글자가 없으면 빈 문자열.
    @concurrent
    public static func recognize(_ image: CGImage, languages: [String]) async throws -> String {
        try recognizeSync(image, languages: languages)
    }

    @concurrent
    public static func recognize(png: Data, languages: [String]) async throws -> String {
        try Task.checkCancellation()
        guard let source = CGImageSourceCreateWithData(png as CFData, nil),
              CGImageSourceGetType(source) as String? == UTType.png.identifier else {
            throw TextRecognizerError.unreadableFile
        }
        let image = try decodeImage(source)
        let request = VNRecognizeTextRequest()
        // Vision의 cancel()은 진행 중인 perform을 다른 스레드에서 중단할 수 있다.
        nonisolated(unsafe) let cancellable = request
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try recognizeSync(image, languages: languages, request: request)
        } onCancel: { cancellable.cancel() }
    }

    /// 이미지 파일 또는 PDF 에서 글자를 읽는다. PDF 는 쪽마다 2배로 그려 앞 `maxPDFPages` 쪽까지 읽고 쪽 사이는 빈 줄로 나눈다.
    /// `progress` 는 PDF 쪽을 하나 끝낼 때마다 0…1 로 불린다(이미지는 부르지 않는다).
    @concurrent
    public static func recognize(fileURL: URL, languages: [String],
                                 progress: (@Sendable (Double) -> Void)? = nil) async throws -> String {
        let type = (try? fileURL.resourceValues(forKeys: [.contentTypeKey]).contentType)
            ?? UTType(filenameExtension: fileURL.pathExtension)
        if let type, type.conforms(to: .pdf) {
            return try recognizePDF(fileURL, languages: languages, progress: progress)
        }
        if let type, type.conforms(to: .image) {
            return try recognizeSync(decodeImage(CGImageSourceCreateWithURL(fileURL as CFURL, nil)), languages: languages)
        }
        throw TextRecognizerError.unsupportedFile
    }

    /// 파일 종류만 보고 이 파일을 읽을 수 있는지(메뉴 노출 판정용).
    public static func supports(fileURL: URL) -> Bool {
        guard let type = (try? fileURL.resourceValues(forKeys: [.contentTypeKey]).contentType)
            ?? UTType(filenameExtension: fileURL.pathExtension) else { return false }
        return type.conforms(to: .pdf) || type.conforms(to: .image)
    }

    /// 앞 `maxPDFPages` 쪽만 읽게 되는 긴 PDF 인지. 뒤쪽이 빠진 것을 결과에 알릴 때 쓴다.
    @concurrent
    public static func exceedsPageLimit(_ url: URL) async -> Bool {
        let type = (try? url.resourceValues(forKeys: [.contentTypeKey]).contentType) ?? UTType(filenameExtension: url.pathExtension)
        guard type?.conforms(to: .pdf) == true else { return false }
        return (PDFDocument(url: url)?.pageCount ?? 0) > maxPDFPages
    }

    // MARK: 내부

    private static func recognizeSync(_ image: CGImage, languages: [String],
                                      request: VNRecognizeTextRequest = VNRecognizeTextRequest()) throws -> String {
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        // 이 OS 가 모르는 언어 코드를 주면 요청이 실패하므로 지원하는 것만 넘긴다. 하나도 안 남으면 기본값(자동)을 쓴다.
        let supported = Set((try? request.supportedRecognitionLanguages()) ?? [])
        let usable = languages.filter { supported.contains($0) }
        if !usable.isEmpty { request.recognitionLanguages = usable }
        try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
        return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
    }

    /// EXIF 방향을 적용한 픽셀로 디코드한다(휴대폰으로 찍은 사진이 옆으로 누워 있어도 읽히게).
    private static func decodeImage(_ source: CGImageSource?) throws -> CGImage {
        guard let source,
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int
        else { throw TextRecognizerError.unreadableFile }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: min(max(w, h), maxImageSide),
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        else { throw TextRecognizerError.unreadableFile }
        return image
    }

    private static func recognizePDF(_ url: URL, languages: [String], progress: (@Sendable (Double) -> Void)?) throws -> String {
        guard let document = PDFDocument(url: url), !document.isLocked, document.pageCount > 0
        else { throw TextRecognizerError.unreadableFile }
        let count = min(document.pageCount, maxPDFPages)
        var pages: [String] = []
        for index in 0..<count {
            try Task.checkCancellation()
            guard let page = document.page(at: index) else { continue }
            let text = try recognizeSync(render(page), languages: languages)
            if !text.isEmpty { pages.append(text) }
            progress?(Double(index + 1) / Double(count))
        }
        return pages.joined(separator: "\n\n")
    }

    /// 쪽을 흰 바탕에 2배로 그린다(회전된 쪽은 회전한 모습 그대로).
    static func render(_ page: PDFPage) throws -> CGImage {
        let box = page.bounds(for: .cropBox)
        let turned = page.rotation % 180 != 0
        let pageSize = turned ? CGSize(width: box.height, height: box.width) : box.size
        guard pageSize.width > 0, pageSize.height > 0 else { throw TextRecognizerError.renderFailed }
        let scale = min(pdfScale, maxRenderedSide / max(pageSize.width, pageSize.height))
        let width = Int((pageSize.width * scale).rounded(.up)), height = Int((pageSize.height * scale).rounded(.up))
        guard let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { throw TextRecognizerError.renderFailed }
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.scaleBy(x: CGFloat(width) / pageSize.width, y: CGFloat(height) / pageSize.height)
        page.draw(with: .cropBox, to: ctx)
        guard let image = ctx.makeImage() else { throw TextRecognizerError.renderFailed }
        return image
    }
}
