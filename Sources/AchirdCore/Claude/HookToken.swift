import Foundation
import Security

public enum ClaudeEndpoint {
    public static let port: UInt16 = 52733
    public static let tokenHeader = "X-Achird-Token"
    /// 훅 명령과 mod 가 읽는 토큰 파일. OneDrive 로 동기화되는 경로에 두지 않는다.
    public static var tokenURL: URL {
        URL.applicationSupportDirectory.appending(path: "achird notch/hook-token", directoryHint: .notDirectory)
    }
}

public enum HookTokenError: Error, Equatable, Sendable {
    case randomFailed(OSStatus)
    case writeFailed(String)
    case symlink(String)
}

public enum HookToken {
    /// 파일이 있으면 읽어 공백을 떼고 돌려주며 권한이 0600 이 아니면 고친다. 없거나 비어 있거나 UTF-8 이 아니면 32바이트 난수 hex 를 새로 쓴다.
    /// 폴더는 새로 만들든 이미 있든 0700 으로 맞춘다. 파일은 0600 임시 파일에 써서 옮기므로 0644 로 잠깐 열려 있는 구간이 없다.
    public static func loadOrCreate(at url: URL, fileManager fm: FileManager = .default) throws -> String {
        let dir = url.deletingLastPathComponent()
        if !fm.fileExists(atPath: dir.path) {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
        try rejectSymlink(dir, fm)
        // 1단계가 이미 쓰는 0755 폴더도 0700 으로 좁힌다.
        if try mode(dir, fm) != 0o700 { try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path) }

        if let token = try readExisting(url, fm) { return token }

        let token = try randomHex(bytes: 32)
        let tmp = dir.appendingPathComponent(".hook-token.\(UUID().uuidString)")
        guard fm.createFile(atPath: tmp.path, contents: Data(token.utf8), attributes: [.posixPermissions: 0o600]) else {
            throw HookTokenError.writeFailed(tmp.path)
        }
        do {
            try fm.moveItem(at: tmp, to: url)
        } catch {
            try? fm.removeItem(at: tmp)
            // 다른 프로세스가 먼저 만들었으면 그 값을 쓴다.
            if let token = try readExisting(url, fm) { return token }
            throw error
        }
        return token
    }

    private static func readExisting(_ url: URL, _ fm: FileManager) throws -> String? {
        try rejectSymlink(url, fm)
        guard fm.fileExists(atPath: url.path) else { return nil }
        // UTF-8 이 아닌 깨진 파일은 빈 파일처럼 새로 만든다. 던지면 서버가 뜨지 않는다. 읽기 오류는 그대로 던진다.
        let text = String(data: try Data(contentsOf: url), encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if text.isEmpty {
            try fm.removeItem(at: url)
            return nil
        }
        if try mode(url, fm) != 0o600 { try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path) }
        return text
    }

    private static func rejectSymlink(_ url: URL, _ fm: FileManager) throws {
        guard let attrs = try? fm.attributesOfItem(atPath: url.path) else { return }
        if attrs[.type] as? FileAttributeType == .typeSymbolicLink { throw HookTokenError.symlink(url.path) }
    }

    private static func mode(_ url: URL, _ fm: FileManager) throws -> Int? {
        (try fm.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber)?.intValue
    }

    private static func randomHex(bytes count: Int) throws -> String {
        var bytes = [UInt8](repeating: 0, count: count)
        let status = SecRandomCopyBytes(kSecRandomDefault, count, &bytes)
        guard status == errSecSuccess else { throw HookTokenError.randomFailed(status) }
        return bytes.map { String(format: "%02x", $0) }.joined()
    }
}
