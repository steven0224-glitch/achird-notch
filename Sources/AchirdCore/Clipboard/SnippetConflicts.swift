import Foundation

/// 한 트리거가 다른 트리거의 앞부분이나 가운데에 들어 있어, 긴 쪽을 다 치기 전에 짧은 쪽이 먼저 바뀌는 쌍.
/// 트리거가 완전히 같으면 `isDuplicate` (목록에서 앞선 쪽이 `shorter`).
public struct SnippetConflict: Equatable, Sendable {
    public var shorter: Snippet
    public var longer: Snippet

    public init(shorter: Snippet, longer: Snippet) {
        self.shorter = shorter
        self.longer = longer
    }

    public var isDuplicate: Bool { shorter.trigger == longer.trigger }
}

/// 스니펫 확장기는 글자를 칠 때마다 "끝이 트리거와 같은가"를 보므로(`snippetExpansion`) 짧은 쪽이 긴 쪽의 마지막 글자 전까지
/// 어디에든 들어 있으면 긴 쪽은 영영 못 친다. 끝부분에만 있으면 긴 쪽이 이기므로 충돌이 아니다.
/// 빈 트리거는 확장기가 무시하므로 건너뛴다. 쌍마다 한 번씩, 목록 순서대로.
public func snippetConflicts(_ snippets: [Snippet]) -> [SnippetConflict] {
    var result: [SnippetConflict] = []
    for (i, a) in snippets.enumerated() where !a.trigger.isEmpty {
        for b in snippets[(i + 1)...] where !b.trigger.isEmpty {
            if a.trigger == b.trigger || firesInside(a.trigger, b.trigger) {
                result.append(SnippetConflict(shorter: a, longer: b))
            } else if firesInside(b.trigger, a.trigger) {
                result.append(SnippetConflict(shorter: b, longer: a))
            }
        }
    }
    return result
}

private func firesInside(_ short: String, _ long: String) -> Bool { long.dropLast().contains(short) }
