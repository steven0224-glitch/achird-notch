import Foundation
import Security

/// Keychain 일반 암호 항목 읽기·쓰기. 첫 잠금 해제 뒤 접근 가능, iCloud 동기화 안 함.
public enum KeychainStore {
    public struct Failure: Error, Equatable {
        public let status: OSStatus
    }

    private static func baseQuery(service: String, account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrSynchronizable as String: kCFBooleanFalse as Any,
        ]
    }

    public static func read(service: String, account: String) -> Data? {
        var query = baseQuery(service: service, account: account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess else { return nil }
        return result as? Data
    }

    /// 읽기 결과를 세 가지로 나눈다: 데이터 / 항목 없음(nil) / 그 밖의 오류(던짐).
    /// 거절·잠김·인증 실패를 "없음"으로 취급하면 있는 항목을 덮어쓰게 되므로 `read` 와 달리 구분한다.
    static func interpretRead(status: OSStatus, result: CFTypeRef?) throws -> Data? {
        switch status {
        case errSecSuccess:
            guard let data = result as? Data else { throw Failure(status: errSecDecode) }
            return data
        case errSecItemNotFound:
            return nil
        default:
            throw Failure(status: status)
        }
    }

    /// `read` 와 같지만 항목이 없을 때만 nil 이고, 그 밖의 실패는 `Failure` 로 던진다.
    public static func readThrowing(service: String, account: String) throws -> Data? {
        var query = baseQuery(service: service, account: account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        return try interpretRead(status: status, result: result)
    }

    /// 새 항목만 만든다. 이미 있으면 덮어쓰지 않고 `errSecDuplicateItem` 을 던진다.
    public static func add(_ data: Data, service: String, account: String) throws {
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock,
        ]
        let status = SecItemAdd(baseQuery(service: service, account: account).merging(attributes) { $1 } as CFDictionary, nil)
        guard status == errSecSuccess else { throw Failure(status: status) }
    }

    /// 있으면 값을 바꾸고, 없으면 새로 만든다.
    public static func write(_ data: Data, service: String, account: String) throws {
        let query = baseQuery(service: service, account: account)
        let update: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock,
        ]
        var status = SecItemUpdate(query as CFDictionary, update as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(query.merging(update) { $1 } as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw Failure(status: status) }
    }

    public static func delete(service: String, account: String) {
        SecItemDelete(baseQuery(service: service, account: account) as CFDictionary)
    }
}
