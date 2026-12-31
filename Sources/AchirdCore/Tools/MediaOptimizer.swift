import Foundation
import ImageIO
import PDFKit
import UniformTypeIdentifiers

// Sapphire 의 MediaOptimizer 는 비공개 스텁이고, 공개된 문서(docs/parity/vorssaint-gap-map.md #12)가 적은 결함
// (EXIF 방향·색 프로필 손실, PDF 쪽이 Letter 로 잘림)만 피했다. 코드는 옮기지 않았다.

public enum MediaOptimizerError: Error, Equatable, Sendable {
    /// JPEG·PNG·HEIC 가 아닌 파일.
    case unsupportedFile
    /// 디코드·열기에 실패했거나 암호가 걸린 PDF.
    case unreadableFile
    case encodeFailed
    /// 결과가 원본보다 크거나 같다. 출력 파일은 만들지 않는다.
    case noGain
}

/// 이미지(JPEG·PNG·HEIC)와 PDF 의 용량을 줄여 같은 폴더에 `<이름>-optimized.<확장자>` 로 쓴다. 원본은 건드리지 않는다.
/// 동기 함수라 부르는 쪽이 메인 스레드 밖에서 부른다.
public enum MediaOptimizer {
    /// 줄일 수 있는지(메뉴 노출 판정용): JPEG·PNG·HEIC·PDF. 움직이는 PNG 처럼 장이 여럿이면 첫 장만 남으므로 뺀다.
    public static func supports(fileURL: URL) -> Bool {
        guard let type = contentType(fileURL) else { return false }
        if type.conforms(to: .pdf) { return true }
        guard [UTType.jpeg, .png, .heic].contains(where: { type.conforms(to: $0) }) else { return false }
        return CGImageSourceCreateWithURL(fileURL as CFURL, nil).map { CGImageSourceGetCount($0) <= 1 } ?? true
    }

    /// 긴 변이 `maxPixel` 을 넘으면 줄이고(작은 이미지는 키우지 않는다) 다시 인코딩한다.
    /// 픽셀은 회전시키지 않고 EXIF 방향 값과 색 프로필을 결과에 그대로 남긴다. `quality` 는 JPEG·HEIC 에만 쓰고 PNG 는 무손실이다.
    public static func optimizeImage(at url: URL, maxPixel: Int, quality: Double) throws -> URL {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let identifier = CGImageSourceGetType(source) as String?,
              let type = UTType(identifier), [UTType.jpeg, .png, .heic].contains(type) else {
            throw MediaOptimizerError.unsupportedFile
        }
        guard CGImageSourceGetCount(source) <= 1 else { throw MediaOptimizerError.unsupportedFile }
        guard CGImageSourceGetCount(source) == 1,
              let original = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = original[kCGImagePropertyPixelWidth] as? Int,
              let height = original[kCGImagePropertyPixelHeight] as? Int else {
            throw MediaOptimizerError.unreadableFile
        }
        let thumbnailOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: max(1, min(maxPixel, max(width, height))),
            // 픽셀을 돌리지 않는다. 방향은 아래에서 속성으로 되살린다.
            kCGImageSourceCreateThumbnailWithTransform: false,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbnailOptions as CFDictionary) else {
            throw MediaOptimizerError.unreadableFile
        }

        var properties: [CFString: Any] = [:]
        if let orientation = original[kCGImagePropertyOrientation] { properties[kCGImagePropertyOrientation] = orientation }
        if let profile = original[kCGImagePropertyProfileName] { properties[kCGImagePropertyProfileName] = profile }
        if type != .png { properties[kCGImageDestinationLossyCompressionQuality] = min(max(quality, 0), 1) }

        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, identifier as CFString, 1, nil) else {
            throw MediaOptimizerError.encodeFailed
        }
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw MediaOptimizerError.encodeFailed }
        return try writeIfSmaller(data as Data, source: url, ext: url.pathExtension)
    }

    /// PDFKit 이 이미지를 JPEG 로 다시 저장하고 화면용으로 줄인다. 쪽은 다시 그리지 않으므로 쪽 크기·회전이 그대로다.
    public static func optimizePDF(at url: URL) throws -> URL {
        guard let document = PDFDocument(url: url), !document.isLocked else { throw MediaOptimizerError.unreadableFile }
        let options: [PDFDocumentWriteOption: Any] = [
            .saveImagesAsJPEGOption: true,
            .optimizeImagesForScreenOption: true,
        ]
        // 실측(macOS 27.2): 고치지 않은 문서는 이 옵션을 무시하고 원본 바이트를 그대로 내보낸다. 쪽을 하나 넣었다 빼서 "수정됨" 으로 만들면
        // 이미지가 JPEG 로 다시 저장된다(burn-in 옵션을 같이 주는 방법은 주석·링크를 쪽에 구워 버려서 쓰지 않는다).
        document.insert(PDFPage(), at: document.pageCount)
        document.removePage(at: document.pageCount - 1)
        guard let data = document.dataRepresentation(options: options) else { throw MediaOptimizerError.encodeFailed }
        return try writeIfSmaller(data, source: url, ext: url.pathExtension.isEmpty ? "pdf" : url.pathExtension)
    }

    // MARK: 형식 바꾸기 · 합치기

    /// 바꿀 수 있는 형식(메뉴 순서).
    public static let imageTargets: [UTType] = [.png, .jpeg, .heic]

    /// 이 파일을 `target` 이미지로 바꿀 수 있는지(메뉴 노출 판정용). 같은 형식이면 아니다.
    public static func canConvert(fileURL: URL, to target: UTType) -> Bool {
        guard let type = contentType(fileURL), !type.conforms(to: target) else { return false }
        guard [UTType.jpeg, .png, .heic, .tiff, .webP, .bmp].contains(where: { type.conforms(to: $0) }) else { return false }
        // 여러 쪽 스캔이나 움직이는 이미지는 첫 장만 남게 되므로 뺀다.
        return CGImageSourceCreateWithURL(fileURL as CFURL, nil).map { CGImageSourceGetCount($0) == 1 } ?? false
    }

    public static func isPDF(_ url: URL) -> Bool { contentType(url)?.conforms(to: .pdf) == true }

    /// 같은 폴더에 `<이름>.<새 확장자>` 로 쓴다(있으면 번호). 원본은 건드리지 않는다. 크기·색 프로필·해상도·촬영 정보는 그대로이고,
    /// 방향 값을 못 읽는 앱에서도 바로 보이게 픽셀을 돌려 담는다. JPEG 는 투명을 못 담으므로 흰 바탕에 얹는다.
    public static func convertImage(at url: URL, to target: UTType, quality: Double) throws -> URL {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              var image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceThumbnailMaxPixelSize: max(width, height),
                  kCGImageSourceCreateThumbnailWithTransform: true,
              ] as CFDictionary) else { throw MediaOptimizerError.unreadableFile }
        if target == .jpeg, ![.none, .noneSkipFirst, .noneSkipLast].contains(image.alphaInfo) {
            guard let space = image.colorSpace.flatMap({ $0.model == .rgb ? $0 : nil }) ?? CGColorSpace(name: CGColorSpace.sRGB),
                  let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                                          space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
            else { throw MediaOptimizerError.encodeFailed }
            let rect = CGRect(x: 0, y: 0, width: image.width, height: image.height)
            context.setFillColor(CGColor(gray: 1, alpha: 1))
            context.fill(rect)
            context.draw(image, in: rect)
            guard let flat = context.makeImage() else { throw MediaOptimizerError.encodeFailed }
            image = flat
        }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, target.identifier as CFString, 1, nil) else {
            throw MediaOptimizerError.encodeFailed
        }
        var output: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: min(max(quality, 0), 1), kCGImagePropertyOrientation: 1]
        for key in [kCGImagePropertyDPIWidth, kCGImagePropertyDPIHeight, kCGImagePropertyExifDictionary,
                    kCGImagePropertyTIFFDictionary, kCGImagePropertyGPSDictionary] { output[key] = properties[key] }
        // 픽셀을 이미 돌려 담았으므로 옛 방향과 가로세로 값은 빼야 한다.
        if var tiff = output[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
            tiff[kCGImagePropertyTIFFOrientation] = nil
            output[kCGImagePropertyTIFFDictionary] = tiff
        }
        if var exif = output[kCGImagePropertyExifDictionary] as? [CFString: Any] {
            exif[kCGImagePropertyExifPixelXDimension] = nil
            exif[kCGImagePropertyExifPixelYDimension] = nil
            output[kCGImagePropertyExifDictionary] = exif
        }
        CGImageDestinationAddImage(destination, image, output as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw MediaOptimizerError.encodeFailed }
        return try writeUniquely(data as Data, in: url.deletingLastPathComponent(), base: url.deletingPathExtension().lastPathComponent,
                                 ext: target == .jpeg ? "jpg" : target.preferredFilenameExtension ?? "", suffix: nil)
    }

    /// 받은 순서대로 이어 첫 파일 옆에 `<첫 이름>-합침.pdf` 로 쓴다. 하나라도 못 열거나 잠겨 있으면 만들지 않는다.
    public static func mergePDFs(_ urls: [URL]) throws -> URL {
        guard let first = urls.first else { throw MediaOptimizerError.unreadableFile }
        let sources = try urls.map { url -> PDFDocument in
            guard let document = PDFDocument(url: url), !document.isLocked, document.pageCount > 0 else {
                throw MediaOptimizerError.unreadableFile
            }
            return document
        }
        let merged = PDFDocument()
        let starts = sources.reduce(into: [0]) { $0.append($0[$0.count - 1] + $1.pageCount) }
        // 쪽을 옮기면 책갈피가 가리키던 쪽 번호를 알 수 없으므로 먼저 읽는다.
        let bookmarks = sources.map { source in source.outlineRoot.map { Bookmark.children(of: $0, in: source) } ?? [] }
        for source in sources {
            for index in 0 ..< source.pageCount {
                guard let page = source.page(at: index) else { throw MediaOptimizerError.unreadableFile }
                merged.insert(page, at: merged.pageCount)
            }
        }
        if bookmarks.contains(where: { !$0.isEmpty }) {
            let files = zip(urls, zip(starts, bookmarks)).map { url, part in
                Bookmark(label: url.deletingPathExtension().lastPathComponent, page: 0, point: nil, children: part.1).shifted(by: part.0)
            }
            merged.outlineRoot = Bookmark(label: "", page: nil, point: nil, children: files).outline(in: merged)
        }
        // 쪽은 원래 문서를 약하게 가리키므로 다 쓸 때까지 붙잡는다.
        guard let data = withExtendedLifetime(sources, { merged.dataRepresentation() }) else { throw MediaOptimizerError.encodeFailed }
        return try writeUniquely(data, in: first.deletingLastPathComponent(), base: first.deletingPathExtension().lastPathComponent,
                                 ext: "pdf", suffix: String(localized: "-합침"))
    }

    private struct Bookmark {
        var label: String
        var page: Int?
        var point: CGPoint?
        var children: [Bookmark]

        static func children(of outline: PDFOutline, in document: PDFDocument) -> [Bookmark] {
            (0 ..< outline.numberOfChildren).compactMap { outline.child(at: $0) }.map { child in
                let target = child.destination ?? (child.action as? PDFActionGoTo)?.destination
                let page = target?.page.map { document.index(for: $0) }.flatMap { $0 == NSNotFound ? nil : $0 }
                return Bookmark(label: child.label ?? "", page: page, point: target?.point, children: children(of: child, in: document))
            }
        }

        func shifted(by offset: Int) -> Bookmark {
            Bookmark(label: label, page: page.map { $0 + offset }, point: point, children: children.map { $0.shifted(by: offset) })
        }

        func outline(in document: PDFDocument) -> PDFOutline {
            let outline = PDFOutline()
            outline.label = label
            if let page = page.flatMap(document.page(at:)) {
                outline.destination = PDFDestination(page: page, at: point ?? CGPoint(x: 0, y: page.bounds(for: .cropBox).maxY))
            }
            for (index, child) in children.enumerated() { outline.insertChild(child.outline(in: document), at: index) }
            return outline
        }
    }

    // MARK: 내부

    private static func contentType(_ url: URL) -> UTType? {
        (try? url.resourceValues(forKeys: [.contentTypeKey]).contentType) ?? UTType(filenameExtension: url.pathExtension)
    }

    private static func writeIfSmaller(_ data: Data, source: URL, ext: String) throws -> URL {
        let originalSize = (try? source.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        guard data.count < originalSize else { throw MediaOptimizerError.noGain }
        return try writeUniquely(data, in: source.deletingLastPathComponent(),
                                 base: source.deletingPathExtension().lastPathComponent, ext: ext)
    }

    /// 이름을 정하고 쓴다. 정한 뒤 같은 이름이 생겨 쓰기가 "이미 있음" 으로 실패하면(동시에 두 번 돌린 경우) 이름을 다시 정해 최대 3번 시도한다.
    /// `afterNaming` 은 시험에서 그 틈을 만들기 위한 갈고리다.
    static func writeUniquely(_ data: Data, in dir: URL, base: String, ext: String, suffix: String? = "-optimized",
                              afterNaming: (URL) -> Void = { _ in }) throws -> URL {
        var attempt = 0
        while true {
            attempt += 1
            let out = FileNaming.uniqueURL(in: dir, base: base, ext: ext, suffix: suffix)
            afterNaming(out)
            do {
                try write(data, to: out)
                return out
            } catch where isAlreadyExists(error) && attempt < 3 {
                continue
            }
        }
    }

    /// 같은 이름이 이미 있으면(이름을 정한 뒤 생겼더라도) 덮어쓰지 않고 실패한다. `FileManager` 가 아닌 `Data.write` 로 써서 NFC 이름을 지킨다.
    /// 쓰다 실패하면 방금 만든(잘린) 파일을 지운다. "이미 있음" 은 남의 파일이므로 지우지 않는다.
    static func write(_ data: Data, to url: URL) throws {
        do {
            try data.write(to: url, options: .withoutOverwriting)
        } catch {
            if !isAlreadyExists(error) { _ = url.withUnsafeFileSystemRepresentation { $0.map { unlink($0) } } }
            throw error
        }
    }

    private static func isAlreadyExists(_ error: Error) -> Bool {
        let e = error as NSError
        if e.domain == NSCocoaErrorDomain && e.code == NSFileWriteFileExistsError { return true }
        let underlying = e.userInfo[NSUnderlyingErrorKey] as? NSError
        return (e.domain == NSPOSIXErrorDomain && e.code == Int(EEXIST))
            || (underlying?.domain == NSPOSIXErrorDomain && underlying?.code == Int(EEXIST))
    }
}
