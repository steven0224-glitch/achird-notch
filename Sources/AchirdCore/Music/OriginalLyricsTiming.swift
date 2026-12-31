import Foundation

/// 로마자 표기는 판별·대조에만 쓴다. 화면에 들어갈 글자는 항상 제공자가 준 원문이다.
enum OriginalLyricsTiming {
    static func containsHangul(_ text: String) -> Bool {
        text.unicodeScalars.contains {
            switch $0.value {
            case 0xAC00...0xD7A3, 0x1100...0x11FF, 0x3130...0x318F, 0xA960...0xA97F, 0xD7B0...0xD7FF: true
            default: false
            }
        }
    }

    /// 한국어에서 반복되는 모음·조사 조합이 여러 다른 단어에 걸쳐 나타나는지 본다.
    /// 한두 단어나 한글 가수명만으로는 영어 원곡을 발음판으로 취급하지 않는다.
    static func looksRomanized(_ lyrics: TrackLyrics) -> Bool {
        let rows: [String]
        switch lyrics {
        case .synced(let cues): rows = cues.map(\.text)
        case .plain(let text): rows = text.components(separatedBy: .newlines)
        case .instrumental, .unavailable, .koreanOriginalUnavailable: return false
        }
        let sung = rows.filter { !$0.trimmingCharacters(in: .whitespaces).contains(/^(?:작사|작곡|편곡|원작자|가사 제공)\s*[:：]/) }
        guard !sung.contains(where: containsHangul) else { return false }
        var words: Set<Substring> = []
        var distinctive: Set<Substring> = []
        var markedRows = 0
        for row in sung {
            let tokens = row.lowercased().split { !$0.isASCII || !$0.isLetter }
            var marked = false
            for token in tokens {
                if token.contains(/(?:geu|keu|neun|eoss|eobs|eops|[bghjkmnprst]yeo|gwaen|dwae|sseo|jwo|sarang)/) {
                    distinctive.insert(token)
                } else if !token.contains(/(?:eul|eum)/) {
                    continue
                }
                words.insert(token)
                marked = true
            }
            if marked { markedRows += 1 }
            if distinctive.count >= 2, words.count >= 3, markedRows >= 2 || distinctive.count >= 4 { return true }
        }
        return false
    }

    /// 같은 녹음에서 받은 두 판본의 모든 발음 줄을 확인한 경우에만 기존 타임코드를 쓴다.
    static func applying(_ original: String, to romanized: [LyricLine]) -> TrackLyrics {
        guard containsHangul(original), !romanized.isEmpty else { return .plain(original) }
        let rows = original.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let active = romanized.filter { !$0.text.isEmpty }
        guard !active.isEmpty, active.count <= 1_000, rows.count <= 2_000 else { return .plain(original) }

        var replacements: [String] = []
        var r = 0
        var c = 0
        while r < rows.count, c < active.count {
            let row = rows[r]
            let cue = active[c].text
            if matches(row, cue) {
                replacements.append(row)
            } else if r + 1 < rows.count, matches(row + " " + rows[r + 1], cue) {
                replacements.append(row + " " + rows[r + 1])
                r += 1
            } else if c + 1 < active.count, let pair = split(row, matching: cue, and: active[c + 1].text) {
                replacements += [pair.0, pair.1]
                c += 1
            } else {
                return .plain(original)
            }
            r += 1
            c += 1
        }
        guard r == rows.count, c == active.count else { return .plain(original) }
        var words = replacements.makeIterator()
        return .synced(romanized.map { cue in
            LyricLine(time: cue.time, text: cue.text.isEmpty ? "" : words.next()!)
        })
    }

    private static func split(_ row: String, matching first: String, and second: String) -> (String, String)? {
        var found: (String, String)?
        guard row.count <= 240 else { return nil }
        for boundary in row.indices where row[boundary].isWhitespace {
            let next = row.index(after: boundary)
            guard next < row.endIndex, !row[next].isWhitespace else { continue }
            let left = row[..<boundary].trimmingCharacters(in: .whitespaces)
            let right = String(row[next...])
            guard matches(left, first), matches(right, second) else { continue }
            if found != nil { return nil }
            found = (left, right)
        }
        return found
    }

    private static func matches(_ original: String, _ candidate: String) -> Bool {
        let korean = containsHangul(original)
        let source = korean ? original.applyingTransform(StringTransform("Hangul-Latin"), reverse: false) ?? original : original
        func letters(_ value: String) -> [UInt8] {
            // ICU는 모음 사이의 ㄹ도 l로 쓸 수 있다(‘노래’의 nolae/norae).
            value.lowercased().utf8.compactMap { byte in
                if korean, byte == 114 { return 108 }
                return (97...122).contains(byte) || (48...57).contains(byte) ? byte : nil
            }
        }
        let a = letters(source), b = letters(candidate)
        guard !a.isEmpty, !b.isEmpty else { return false }
        if a == b { return true }
        guard korean, max(a.count, b.count) <= 400 else { return false }
        // 짧은 감탄사·다른 영어 구절은 그대로 같아야 한다. 긴 줄은 받침·연음 등의 작은 차이만 허용한다.
        let tolerance = min(5, min(a.count, b.count) / 7)
        guard tolerance > 0, abs(a.count - b.count) <= tolerance else { return false }
        var prior = Array(0...b.count)
        for (i, letter) in a.enumerated() {
            var next = [i + 1]
            for (j, other) in b.enumerated() {
                next.append(min(prior[j] + (letter == other ? 0 : 1), next[j] + 1, prior[j + 1] + 1))
            }
            if next.min()! > tolerance { return false }
            prior = next
        }
        return prior[b.count] <= tolerance
    }
}
