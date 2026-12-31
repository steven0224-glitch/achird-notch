import XCTest
@testable import AchirdCore

final class RelaunchTests: XCTestCase {
    /// .app 번들이면 `open` 으로 연다. 경로는 스크립트에 끼워 넣지 않고 위치 인자로 넘긴다(이름의 공백·따옴표 안전).
    func testAppBundleReopensWithOpen() throws {
        let args = try XCTUnwrap(Relaunch.shellArguments(pid: 123, bundleURL: URL(fileURLWithPath: "/Users/me/Applications/achird notch.app"),
                                                          executableURL: URL(fileURLWithPath: "/x/AchirdNotch")))
        XCTAssertEqual(args, ["-c", Relaunch.waitThenRun, "sh", "123", "/usr/bin/open", "/Users/me/Applications/achird notch.app"])
        XCTAssertFalse(Relaunch.waitThenRun.contains("achird"))
    }

    /// 번들이 아니면(`swift run`) 실행 파일을 바로 다시 띄운다. 둘 다 없으면 다시 시작하지 않는다.
    func testBareExecutableRunsItself() {
        XCTAssertEqual(Relaunch.shellArguments(pid: 7, bundleURL: URL(fileURLWithPath: "/repo/.build/debug"),
                                               executableURL: URL(fileURLWithPath: "/repo/.build/debug/AchirdNotch")),
                       ["-c", Relaunch.waitThenRun, "sh", "7", "/repo/.build/debug/AchirdNotch"])
        XCTAssertNil(Relaunch.shellArguments(pid: 7, bundleURL: URL(fileURLWithPath: "/repo/.build/debug"), executableURL: nil))
    }

    /// 스크립트: 그 pid 가 끝날 때까지 기다린 뒤 나머지 인자를 실행한다(앱 대신 echo).
    func testScriptWaitsForTheProcessThenRunsTarget() throws {
        let sleeper = Process()
        sleeper.executableURL = URL(fileURLWithPath: "/bin/sleep")
        sleeper.arguments = ["0.4"]
        try sleeper.run()
        let started = Date()
        let output = try runScript(pid: sleeper.processIdentifier, target: ["/bin/echo", "re launched"])
        XCTAssertEqual(output, "re launched\n")
        XCTAssertGreaterThanOrEqual(Date().timeIntervalSince(started), 0.3)
    }

    /// 이미 끝난 pid 면 기다리지 않는다.
    func testScriptRunsAtOnceForAnExitedProcess() throws {
        let done = Process()
        done.executableURL = URL(fileURLWithPath: "/usr/bin/true")
        try done.run()
        done.waitUntilExit()
        let started = Date()
        XCTAssertEqual(try runScript(pid: done.processIdentifier, target: ["/bin/echo", "ok"]), "ok\n")
        XCTAssertLessThan(Date().timeIntervalSince(started), 2)
    }

    private func runScript(pid: Int32, target: [String]) throws -> String {
        let p = Process()
        let pipe = Pipe()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", Relaunch.waitThenRun, "sh", String(pid)] + target
        p.standardOutput = pipe
        try p.run()
        p.waitUntilExit()
        return String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    }
}
