import Foundation

/// 한 작업에 걸린 시간 글자(Claude·Gemini 공용). 다 찬 분만 세고 1분이 안 되면 nil.
public enum WorkTime {
    public static func text(_ seconds: TimeInterval) -> String? {
        seconds >= 60 ? KeepAwake.durationText((seconds / 60).rounded(.down) * 60) : nil
    }
}
