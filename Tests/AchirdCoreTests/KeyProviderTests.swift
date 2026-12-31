import CryptoKit
import Security
import XCTest
@testable import AchirdCore

/// 진짜 Keychain 대신 쓰는 메모리 가짜. 읽기·추가 횟수를 센다.
private final class FakeKeychain: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Data?
    private var readError: Error?
    private var addError: Error?
    private var sneak: Data?
    private(set) var reads = 0
    private(set) var adds = 0

    init(stored: Data? = nil, readError: Error? = nil, addError: Error? = nil, sneakInOnAdd: Data? = nil) {
        self.stored = stored
        self.readError = readError
        self.addError = addError
        sneak = sneakInOnAdd
    }

    func read() throws -> Data? {
        try lock.withLock {
            reads += 1
            if let readError { throw readError }
            return stored
        }
    }

    /// `sneakInOnAdd` 가 있으면 다른 프로세스가 그 사이에 먼저 만든 것처럼 중복 오류로 답한다.
    func add(_ data: Data) throws {
        try lock.withLock {
            adds += 1
            if let sneak { stored = sneak; throw KeychainStore.Failure(status: errSecDuplicateItem) }
            if let addError { throw addError }
            stored = data
        }
    }

    var current: Data? { lock.withLock { stored } }

    func provider() -> KeychainKeyProvider {
        KeychainKeyProvider(read: { _, _ in try self.read() }, add: { data, _, _ in try self.add(data) })
    }
}

private func bytes(_ key: SymmetricKey) -> Data { key.withUnsafeBytes { Data($0) } }

final class KeyProviderTests: XCTestCase {
    func testCreatesOnceThenReuses() throws {
        let kc = FakeKeychain()
        let p = kc.provider()
        let first = bytes(try p.key())
        let second = bytes(try p.key())
        XCTAssertEqual(first.count, 32)
        XCTAssertEqual(first, second)
        XCTAssertEqual(kc.adds, 1)
        XCTAssertEqual(kc.current, first)
    }

    func testExistingKeyIsReturnedWithoutWriting() throws {
        let existing = Data(repeating: 5, count: 32)
        let kc = FakeKeychain(stored: existing)
        XCTAssertEqual(bytes(try kc.provider().key()), existing)
        XCTAssertEqual(kc.adds, 0)
    }

    func testReadErrorThrowsAndNeverWrites() {
        for status in [errSecInteractionNotAllowed, errSecAuthFailed, errSecUserCanceled, errSecNotAvailable] {
            let kc = FakeKeychain(stored: Data(repeating: 5, count: 32), readError: KeychainStore.Failure(status: status))
            XCTAssertThrowsError(try kc.provider().key()) { error in
                XCTAssertEqual((error as? KeychainStore.Failure)?.status, status)
            }
            XCTAssertEqual(kc.adds, 0, "읽지 못했다고 새 키를 만들면 기존 기록이 영영 열리지 않는다")
            XCTAssertEqual(kc.current, Data(repeating: 5, count: 32), "기존 키는 그대로")
        }
    }

    func testDuplicateOnAddReadsTheWinnersKey() throws {
        let winner = Data(repeating: 9, count: 32)
        let kc = FakeKeychain(sneakInOnAdd: winner)
        XCTAssertEqual(bytes(try kc.provider().key()), winner, "먼저 만들어진 키를 쓴다")
        XCTAssertEqual(kc.adds, 1)
        XCTAssertEqual(kc.reads, 2, "중복이면 다시 읽는다")
        XCTAssertEqual(kc.current, winner)
    }

    func testMalformedStoredKeyThrowsAndIsNotOverwritten() {
        let kc = FakeKeychain(stored: Data([1, 2, 3]))
        XCTAssertThrowsError(try kc.provider().key())
        XCTAssertEqual(kc.adds, 0)
        XCTAssertEqual(kc.current, Data([1, 2, 3]))
    }

    func testAddFailurePropagates() {
        let kc = FakeKeychain(addError: KeychainStore.Failure(status: errSecInteractionNotAllowed))
        XCTAssertThrowsError(try kc.provider().key()) { error in
            XCTAssertEqual((error as? KeychainStore.Failure)?.status, errSecInteractionNotAllowed)
        }
        XCTAssertEqual(kc.adds, 1)
    }

    func testServiceAndAccount() {
        let p = KeychainKeyProvider()
        XCTAssertEqual(p.service, "local.achird.notch")
        XCTAssertEqual(p.account, "clipboard-key")
    }

    // MARK: KeychainStore 상태 해석(진짜 Keychain 을 부르지 않는 순수 함수)

    func testReadStatusMapping() throws {
        let data = Data([1, 2, 3])
        XCTAssertEqual(try KeychainStore.interpretRead(status: errSecSuccess, result: data as CFData), data)
        XCTAssertNil(try KeychainStore.interpretRead(status: errSecItemNotFound, result: nil), "없음만 nil")
        for status in [errSecInteractionNotAllowed, errSecAuthFailed, errSecUserCanceled, errSecNotAvailable, errSecDecode] {
            XCTAssertThrowsError(try KeychainStore.interpretRead(status: status, result: nil)) { error in
                XCTAssertEqual((error as? KeychainStore.Failure)?.status, status)
            }
        }
        XCTAssertThrowsError(try KeychainStore.interpretRead(status: errSecSuccess, result: nil), "성공인데 데이터가 없으면 오류")
    }
}
