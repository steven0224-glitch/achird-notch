import AppKit
import XCTest
@testable import AchirdCore

/// 취소된 전송처럼 nil URL 과 오류를 함께 넘기는 수신기. Swift 선언으로는 nil 을 넘길 수 없어 런타임에 구현을 단다.
private final class NilURLReceiver: NSFilePromiseReceiver {
    static func install() {
        let body: @convention(block) (AnyObject, NSURL, NSDictionary, OperationQueue,
                                      @escaping @convention(block) (NSURL?, NSError?) -> Void) -> Void = { _, _, _, queue, reader in
            nonisolated(unsafe) let reader = reader
            queue.addOperation { reader(nil, NSError(domain: NSCocoaErrorDomain, code: NSUserCancelledError)) }
        }
        class_addMethod(NilURLReceiver.self,
                        #selector(NSFilePromiseReceiver.receivePromisedFiles(atDestination:options:operationQueue:reader:)),
                        imp_implementationWithBlock(body), "v@:@@@@?")
    }
}

@MainActor
final class ShelfPromiseNilURLTests: XCTestCase {
    func testCancelledPromiseWithNilURLDoesNotCrash() async {
        let dir = FileManager.default.temporaryDirectory.appending(path: "achird-promise-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        NilURLReceiver.install()
        let store = ShelfStore(directory: dir, keepCopies: { false })
        let outcome = await withCheckedContinuation { done in
            ShelfDrop.receivePromises([NilURLReceiver()], into: store) { done.resume(returning: $0) }
        }
        XCTAssertEqual(outcome, ShelfDrop.PromiseOutcome(added: 0, failed: 0, cancelled: 1))
    }
}
