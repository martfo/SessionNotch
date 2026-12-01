import Foundation

/// A strict JSON parser that keeps the byte span of every value, so the installer can edit a settings file in
/// place and leave every other byte as it was (AC1.7-11). It also compares two documents with key order.
public struct JNode: Sendable {
    public enum Kind: Sendable, Equatable { case object, array, string, number, bool, null }
    public var kind: Kind
    /// Byte offsets in the document: [start, end).
    public var start: Int
    public var end: Int
    /// Object members in file order: key, offset of the key's opening quote, value.
    public var members: [(key: String, keyStart: Int, value: JNode)] = []
    public var elements: [JNode] = []
    /// The decoded string (strings) or the raw token (numbers, bools, null).
    public var text: String = ""

    public subscript(key: String) -> JNode? { members.first { $0.key == key }?.value }
}

public struct JSONTextError: Error, CustomStringConvertible {
    public let offset: Int
    public let reason: String
    public var description: String { "not valid JSON at byte \(offset): \(reason)" }
}

public enum JSONText {
    public static func parse(_ data: Data) throws -> JNode {
        var p = Parser(bytes: [UInt8](data))
        p.skipWS()
        let v = try p.value(depth: 0)
        p.skipWS()
        guard p.i == p.bytes.count else { throw JSONTextError(offset: p.i, reason: "extra data after the root value") }
        return v
    }

    /// Deep equality with array order and object key order (AC1.7-11 a, b).
    public static func equal(_ a: JNode, _ b: JNode) -> Bool {
        guard a.kind == b.kind else { return false }
        switch a.kind {
        case .object:
            guard a.members.count == b.members.count else { return false }
            return zip(a.members, b.members).allSatisfy { $0.key == $1.key && equal($0.value, $1.value) }
        case .array:
            guard a.elements.count == b.elements.count else { return false }
            return zip(a.elements, b.elements).allSatisfy { equal($0, $1) }
        case .number:
            return a.text == b.text || Double(a.text) == Double(b.text)
        default:
            return a.text == b.text
        }
    }

    /// JSON string literal for `s` (escapes quote, backslash and control characters; slashes stay).
    public static func quote(_ s: String) -> String {
        var out = "\""
        for u in s.unicodeScalars {
            switch u {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            default:
                if u.value < 0x20 { out += String(format: "\\u%04x", u.value) } else { out.unicodeScalars.append(u) }
            }
        }
        return out + "\""
    }

    struct Parser {
        let bytes: [UInt8]
        var i = 0

        mutating func skipWS() {
            while i < bytes.count, [0x20, 0x09, 0x0A, 0x0D].contains(bytes[i]) { i += 1 }
        }

        func fail(_ r: String) -> JSONTextError { JSONTextError(offset: i, reason: r) }

        mutating func value(depth: Int) throws -> JNode {
            guard depth < 200 else { throw fail("nested too deep") }
            guard i < bytes.count else { throw fail("unexpected end") }
            switch bytes[i] {
            case UInt8(ascii: "{"): return try object(depth: depth)
            case UInt8(ascii: "["): return try array(depth: depth)
            case UInt8(ascii: "\""):
                let s = i
                let str = try string()
                return JNode(kind: .string, start: s, end: i, text: str)
            case UInt8(ascii: "t"): return try literal("true", .bool)
            case UInt8(ascii: "f"): return try literal("false", .bool)
            case UInt8(ascii: "n"): return try literal("null", .null)
            default: return try number()
            }
        }

        mutating func literal(_ word: String, _ kind: JNode.Kind) throws -> JNode {
            let w = Array(word.utf8)
            guard i + w.count <= bytes.count, Array(bytes[i..<i + w.count]) == w else { throw fail("bad literal") }
            let s = i
            i += w.count
            return JNode(kind: kind, start: s, end: i, text: word)
        }

        mutating func number() throws -> JNode {
            let s = i
            if i < bytes.count, bytes[i] == UInt8(ascii: "-") { i += 1 }
            let digits = { (b: UInt8) in b >= 0x30 && b <= 0x39 }
            guard i < bytes.count, digits(bytes[i]) else { throw fail("bad value") }
            if bytes[i] == 0x30 { i += 1 } else { while i < bytes.count, digits(bytes[i]) { i += 1 } }
            if i < bytes.count, bytes[i] == UInt8(ascii: ".") {
                i += 1
                guard i < bytes.count, digits(bytes[i]) else { throw fail("bad number") }
                while i < bytes.count, digits(bytes[i]) { i += 1 }
            }
            if i < bytes.count, bytes[i] == UInt8(ascii: "e") || bytes[i] == UInt8(ascii: "E") {
                i += 1
                if i < bytes.count, bytes[i] == UInt8(ascii: "+") || bytes[i] == UInt8(ascii: "-") { i += 1 }
                guard i < bytes.count, digits(bytes[i]) else { throw fail("bad number") }
                while i < bytes.count, digits(bytes[i]) { i += 1 }
            }
            return JNode(kind: .number, start: s, end: i, text: String(decoding: bytes[s..<i], as: UTF8.self))
        }

        mutating func string() throws -> String {
            i += 1   // opening quote
            var out = [UInt8]()
            while true {
                guard i < bytes.count else { throw fail("unterminated string") }
                let b = bytes[i]
                if b == UInt8(ascii: "\"") { i += 1; break }
                if b < 0x20 { throw fail("control character in string") }
                if b == UInt8(ascii: "\\") {
                    i += 1
                    guard i < bytes.count else { throw fail("bad escape") }
                    let e = bytes[i]
                    i += 1
                    switch e {
                    case UInt8(ascii: "\""): out.append(0x22)
                    case UInt8(ascii: "\\"): out.append(0x5C)
                    case UInt8(ascii: "/"): out.append(0x2F)
                    case UInt8(ascii: "b"): out.append(0x08)
                    case UInt8(ascii: "f"): out.append(0x0C)
                    case UInt8(ascii: "n"): out.append(0x0A)
                    case UInt8(ascii: "r"): out.append(0x0D)
                    case UInt8(ascii: "t"): out.append(0x09)
                    case UInt8(ascii: "u"):
                        var cp = try hex4()
                        if (0xD800...0xDBFF).contains(cp), i + 1 < bytes.count, bytes[i] == 0x5C, bytes[i + 1] == UInt8(ascii: "u") {
                            i += 2
                            let lo = try hex4()
                            cp = 0x10000 + ((cp - 0xD800) << 10) + (lo - 0xDC00)
                        }
                        out += Array(String(UnicodeScalar(cp).map(Character.init) ?? "\u{FFFD}").utf8)
                    default: throw fail("bad escape")
                    }
                } else {
                    out.append(b)
                    i += 1
                }
            }
            guard let s = String(bytes: out, encoding: .utf8) else { throw fail("string is not UTF-8") }
            return s
        }

        mutating func hex4() throws -> UInt32 {
            guard i + 4 <= bytes.count, let v = UInt32(String(decoding: bytes[i..<i + 4], as: UTF8.self), radix: 16)
            else { throw fail("bad \\u escape") }
            i += 4
            return v
        }

        mutating func object(depth: Int) throws -> JNode {
            var node = JNode(kind: .object, start: i, end: i)
            i += 1
            skipWS()
            if i < bytes.count, bytes[i] == UInt8(ascii: "}") { i += 1; node.end = i; return node }
            while true {
                skipWS()
                guard i < bytes.count, bytes[i] == UInt8(ascii: "\"") else { throw fail("expected a key") }
                let ks = i
                let key = try string()
                skipWS()
                guard i < bytes.count, bytes[i] == UInt8(ascii: ":") else { throw fail("expected ':'") }
                i += 1
                skipWS()
                let v = try value(depth: depth + 1)
                node.members.append((key, ks, v))
                skipWS()
                guard i < bytes.count else { throw fail("unterminated object") }
                if bytes[i] == UInt8(ascii: ",") { i += 1; continue }
                if bytes[i] == UInt8(ascii: "}") { i += 1; break }
                throw fail("expected ',' or '}'")
            }
            node.end = i
            return node
        }

        mutating func array(depth: Int) throws -> JNode {
            var node = JNode(kind: .array, start: i, end: i)
            i += 1
            skipWS()
            if i < bytes.count, bytes[i] == UInt8(ascii: "]") { i += 1; node.end = i; return node }
            while true {
                skipWS()
                node.elements.append(try value(depth: depth + 1))
                skipWS()
                guard i < bytes.count else { throw fail("unterminated array") }
                if bytes[i] == UInt8(ascii: ",") { i += 1; continue }
                if bytes[i] == UInt8(ascii: "]") { i += 1; break }
                throw fail("expected ',' or ']'")
            }
            node.end = i
            return node
        }
    }
}
