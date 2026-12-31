import CryptoKit
import Foundation
import Security

public protocol SymmetricKeyProvider: Sendable {
    func key() throws -> SymmetricKey
}

/// Keychain(`local.achird.notch` / `clipboard-key`)에 256비트 키를 두고 쓴다.
///
/// 키는 "항목 없음"이 확인됐을 때만 만들고, 만들 때도 추가만 한다(`SecItemAdd`). 읽기 실패(거절·잠김·인증 실패)나
/// 32바이트가 아닌 값은 던질 뿐 기존 항목을 바꾸지 않는다. 키를 덮어쓰면 그 키로 봉인한 기록이 영영 열리지 않는다.
public struct KeychainKeyProvider: SymmetricKeyProvider {
    public struct Malformed: Error, Equatable {}

    public let service = AchirdCore.bundleID
    public let account = "clipboard-key"

    private let read: @Sendable (_ service: String, _ account: String) throws -> Data?
    private let add: @Sendable (_ data: Data, _ service: String, _ account: String) throws -> Void

    public init() {
        self.init(read: { try KeychainStore.readThrowing(service: $0, account: $1) },
                  add: { try KeychainStore.add($0, service: $1, account: $2) })
    }

    init(read: @escaping @Sendable (String, String) throws -> Data?,
         add: @escaping @Sendable (Data, String, String) throws -> Void) {
        self.read = read
        self.add = add
    }

    public func key() throws -> SymmetricKey {
        if let existing = try stored() { return existing }
        let created = SymmetricKey(size: .bits256)
        do {
            try add(created.withUnsafeBytes { Data($0) }, service, account)
            return created
        } catch let failure as KeychainStore.Failure where failure.status == errSecDuplicateItem {
            // 읽은 뒤 추가하기 전에 다른 쪽이 먼저 만들었다. 그 키를 쓴다.
            guard let winner = try stored() else { throw failure }
            return winner
        }
    }

    private func stored() throws -> SymmetricKey? {
        guard let data = try read(service, account) else { return nil }
        guard data.count == 32 else { throw Malformed() }
        return SymmetricKey(data: data)
    }
}
