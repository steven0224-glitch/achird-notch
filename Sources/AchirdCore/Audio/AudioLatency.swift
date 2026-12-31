import Foundation

/// 개발자 탭의 추정 추가 지연(설계 §5.12): 집합 장치의 버퍼·지연·안전 여유 프레임과 리미터 미리 보기.
public enum AudioLatency {
    /// 샘플레이트가 0 이면(아직 모름) 0.
    public static func estimateMs(deviceFrames: Int, sampleRate: Double,
                                  limiterSeconds: Double = RenderChain.limiterLookahead) -> Double {
        guard sampleRate > 0 else { return 0 }
        return Double(deviceFrames) / sampleRate * 1000 + limiterSeconds * 1000
    }
}
