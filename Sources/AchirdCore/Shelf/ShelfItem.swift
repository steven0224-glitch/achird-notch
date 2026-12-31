import Foundation

// Adapted from TheBoredTeam/boring.notch @b7611bb boringNotch/components/Shelf/Models/ShelfItem.swift (GPL-3.0):
//   선반 항목 종류를 파일·텍스트·링크 셋으로 나누는 구조. 북마크 대신 경로 URL 을 저장한다(원본이 없어지면 "없음"으로 표시).

public enum ShelfContent: Codable, Equatable, Sendable {
    case file(URL), text(String), link(URL)
}

public struct ShelfItem: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var content: ShelfContent
    public var added: Date
    /// 복사본 모드에서 넣은 파일의 선반 폴더 안 복사본.
    public var copyURL: URL?

    public init(id: UUID = UUID(), content: ShelfContent, added: Date = Date(), copyURL: URL? = nil) {
        self.id = id
        self.content = content
        self.added = added
        self.copyURL = copyURL
    }
}
