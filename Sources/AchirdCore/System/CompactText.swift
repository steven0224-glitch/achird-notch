import Foundation

/// 좁은 칸에 들어가는 숫자. 자리가 늘면 소수를 빼고 단위를 올려 글자가 잘리지 않게 한다.
public enum CompactText {
    /// 410k · 1M · 1.2M · 112M · 1.3B
    public static func count(_ n: Int) -> String {
        if n >= 999_500_000 { return scaled(Double(n) / 1_000_000_000) + "B" }
        if n >= 1_000_000 { return scaled(Double(n) / 1_000_000) + "M" }
        return n >= 1000 ? "\(n / 1000)k" : "\(n)"
    }

    /// 512 B/s · 278 KB/s · 48.2 MB/s · 485 MB/s · 7.1 GB/s
    public static func rate(_ bytesPerSecond: Double) -> String {
        let mega = bytesPerSecond / 1_048_576
        if mega >= 999.5 { return String(format: "%.1f GB/s", mega / 1024) }
        if mega >= 99.95 { return String(format: "%.0f MB/s", mega) }
        if mega >= 1 { return String(format: "%.1f MB/s", mega) }
        return bytesPerSecond >= 1024 ? String(format: "%.0f KB/s", bytesPerSecond / 1024) : String(format: "%.0f B/s", bytesPerSecond)
    }

    /// 17.8 / 24 GB · 101 / 128 GB
    public static func memory(used: UInt64, total: UInt64) -> String {
        let giga = (Double(used) / 1_073_741_824, Double(total) / 1_073_741_824)
        return String(format: giga.1 >= 99.5 ? "%.0f / %.0f GB" : "%.1f / %.0f GB", giga.0, giga.1)
    }

    /// 62.9 GB · 494 GB · 1 TB · 512 MB. Finder 와 같은 10진 단위.
    public static func disk(_ bytes: Int64) -> String {
        let value = Double(max(0, bytes))
        if value >= 999_500_000_000 { return scaled(value / 1e12) + " TB" }
        return value >= 999_500_000 ? scaled(value / 1e9) + " GB" : "\(Int((value / 1e6).rounded())) MB"
    }

    /// 줄바꿈과 겹친 공백을 한 칸으로. 한 줄 제목에 줄바꿈이 있으면 첫 줄만 보인다.
    public static func singleLine(_ text: String) -> String {
        // 제목은 대개 이미 한 줄이다. 신호가 올 때마다 모든 세션의 제목을 지나므로 고칠 것이 없으면 글자로 쪼개지 않는다.
        var afterSpace = true
        for scalar in text.unicodeScalars {
            if scalar == " " {
                if afterSpace { return rejoined(text) }
                afterSpace = true
            } else if scalar.properties.isWhitespace {
                return rejoined(text)
            } else {
                afterSpace = false
            }
        }
        return afterSpace ? rejoined(text) : text
    }

    private static func rejoined(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// 소수 첫째 자리까지. 정수면 소수를 빼고, 세 자리부터는 정수만.
    private static func scaled(_ value: Double) -> String {
        if value >= 99.95 { return "\(Int(value.rounded()))" }
        let tenths = (value * 10).rounded() / 10
        return tenths == tenths.rounded() ? "\(Int(tenths))" : "\(tenths)"
    }
}
