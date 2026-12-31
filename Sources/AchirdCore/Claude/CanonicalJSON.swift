import CryptoKit
import Foundation

/// 훅 페이로드의 `tool_input` 처럼 모양을 미리 알 수 없는 JSON.
/// 모르는 키를 그대로 들고 있다가 `updatedInput` 으로 되돌려 주고, 같은 요청인지 가리는 해시를 만드는 데 쓴다.
// shortcut: 숫자는 Double 로만 들고 있어 2^53 을 넘는 정수는 정밀도를 잃는다. 도구 입력에는 그런 값이 없으니 필요해지면 Int 케이스를 추가한다.
public indirect enum JSONValue: Sendable, Equatable, Codable {
    case object([String: JSONValue])
    case array([JSONValue])
    case string(String)
    case number(Double)
    case bool(Bool)
    case null

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() {
            self = .null
        } else if let v = try? c.decode(Bool.self) {
            self = .bool(v)
        } else if let v = try? c.decode(Double.self) {
            self = .number(v)
        } else if let v = try? c.decode(String.self) {
            self = .string(v)
        } else if let v = try? c.decode([JSONValue].self) {
            self = .array(v)
        } else {
            self = .object(try c.decode([String: JSONValue].self))
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .object(let v): try c.encode(v)
        case .array(let v): try c.encode(v)
        case .string(let v): try c.encode(v)
        case .number(let v): try c.encode(v)
        case .bool(let v): try c.encode(v)
        case .null: try c.encodeNil()
        }
    }

    /// 객체일 때만 값을 돌려준다.
    public subscript(key: String) -> JSONValue? {
        if case .object(let o) = self { return o[key] }
        return nil
    }

    public var string: String? {
        if case .string(let s) = self { return s }
        return nil
    }

    public var array: [JSONValue]? {
        if case .array(let a) = self { return a }
        return nil
    }

    public var bool: Bool? {
        if case .bool(let b) = self { return b }
        return nil
    }

    public var double: Double? {
        if case .number(let d) = self { return d }
        return nil
    }

    /// 정수로 떨어지는 숫자만.
    public var int: Int? {
        if case .number(let d) = self { return Int(exactly: d) }
        return nil
    }

    /// 키 정렬, 공백 없음, 정수로 떨어지는 숫자는 소수점 없이. 같은 내용이면 항상 같은 문자열이다.
    public func canonicalString() -> String {
        switch self {
        case .null: return "null"
        case .bool(let b): return b ? "true" : "false"
        case .number(let d): return Self.canonicalNumber(d)
        case .string(let s): return Self.quote(s)
        case .array(let a): return "[" + a.map { $0.canonicalString() }.joined(separator: ",") + "]"
        case .object(let o):
            return "{" + o.sorted { $0.key < $1.key }.map { Self.quote($0.key) + ":" + $0.value.canonicalString() }.joined(separator: ",") + "}"
        }
    }

    /// 정규 문자열의 SHA256(소문자 hex 64자).
    public var stableHash: String {
        let digits = Array("0123456789abcdef".utf8)
        let hex = SHA256.hash(data: Data(canonicalString().utf8)).flatMap { [digits[Int($0 >> 4)], digits[Int($0 & 15)]] }
        return String(decoding: hex, as: UTF8.self)
    }

    private static func canonicalNumber(_ d: Double) -> String {
        guard d.isFinite else { return "null" }
        if d == d.rounded(), abs(d) < 1e15 { return String(Int64(d)) }
        return "\(d)"
    }

    private static func quote(_ s: String) -> String {
        var out = "\""
        for u in s.unicodeScalars {
            switch u {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            case _ where u.value < 0x20: out += String(format: "\\u%04x", u.value)
            default: out.unicodeScalars.append(u)
            }
        }
        return out + "\""
    }
}
