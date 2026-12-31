import AchirdCore
import AppKit
import QuickLookThumbnailing

// Adapted from TheBoredTeam/boring.notch @b7611bb boringNotch/components/Shelf/Services/ThumbnailService.swift (GPL-3.0):
//   `QLThumbnailGenerator` 로 칸 크기 × 화면 배율 썸네일을 만들고 메모리에 캐시하는 구조.

/// 선반 칸의 실제 미리보기(이미지·PDF·영상 첫 장 등). 썸네일이 없는 종류는 nil 이라 칸은 아이콘을 그대로 쓴다.
/// 자리표시(dataless) 파일은 요청하지 않는다(`ShelfThumbnail.cacheKey`) — 요청이 OneDrive·iCloud 내려받기를 일으키지 않게.
@MainActor
enum ShelfThumbnails {
    // shortcut: 메모리 캐시만 둔다(디스크 캐시 없음). 선반은 항목이 적고 실행마다 한 번 만들면 된다. 지운 항목의 썸네일이 디스크에 남지 않는 것도 이 때문.
    private static let cache: NSCache<NSString, NSImage> = {
        let c = NSCache<NSString, NSImage>()
        c.countLimit = 64
        return c
    }()

    /// 노치가 있는 Mac 은 모두 Retina 라 배율 2 로 만든다.
    static func image(for url: URL, side: CGFloat) async -> NSImage? {
        guard ShelfThumbnail.isLegible(url) else { return nil }
        // 연결이 끊긴 외장·네트워크 디스크에서는 `stat` 이 몇 초씩 멈춘다. 메인 스레드에서 부르면 노치가 함께 멈춘다.
        guard let base = await Task.detached(operation: { ShelfThumbnail.cacheKey(fileAt: url) }).value else { return nil }
        let key = "\(base)|\(side)" as NSString
        if let hit = cache.object(forKey: key) { return hit }
        let request = QLThumbnailGenerator.Request(fileAt: url, size: CGSize(width: side, height: side), scale: 2,
                                                   representationTypes: .thumbnail)
        guard let cgImage = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request).cgImage
        else { return nil }
        // 정수 나눗셈이면 1px 홀수 변이 0pt 로 줄어들어 그려지지 않는다.
        let image = NSImage(cgImage: cgImage, size: NSSize(width: CGFloat(cgImage.width) / 2, height: CGFloat(cgImage.height) / 2))
        cache.setObject(image, forKey: key)
        return image
    }
}
