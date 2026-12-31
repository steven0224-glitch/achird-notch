import Foundation

/// 루프백 서버의 연결 상한과 머리 마감. 연결을 여는 데는 토큰이 필요 없어 아무 로컬 프로세스나 소켓을 쌓을 수 있다.
/// fd 가 바닥나면(보통 소프트 한도 256) 리스너만이 아니라 앱 전체가 깨지므로 연결 수를 묶는다.
public enum ClaudeConnectionLimits {
    /// 이 시간 안에 요청을 다 받아 승인 대기에 들거나 답하지 못한 연결은 닫는다.
    public static let headDeadline: TimeInterval = 10
    /// 열린 연결 전체 상한(답을 기다리는 승인 포함).
    public static let maxConnections = 64
    /// 아직 승인 대기에 들지 않은 연결(머리·본문을 받는 중이거나 바로 답하는 짧은 요청) 상한.
    /// 쓰레기 연결은 이만큼만 자리를 차지하고, 나머지 `maxConnections - maxNotWaiting` 자리는 승인 대기에 남는다.
    public static let maxNotWaiting = 16

    /// 새 연결을 받을지. `open` = 지금 열린 연결 수, `waiting` = 그중 사용자의 답을 기다리는 승인 요청 수.
    public static func admits(open: Int, waiting: Int) -> Bool {
        open < maxConnections && open - waiting < maxNotWaiting
    }

    /// 마감이 됐을 때 닫을 연결인가: 승인 대기도 아니고 이미 답한 것도 아니다.
    public static func expiresAtDeadline(waiting: Bool, responded: Bool) -> Bool {
        !waiting && !responded
    }
}
