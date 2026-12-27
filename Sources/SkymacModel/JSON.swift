import Foundation

/// A JSON value. Foundation's reader mixes up true and 1 and is lenient in places, so skymac reads the lines of a model itself.
enum JSON: Equatable, Sendable {
    case null
    case bool(Bool)
    case int(Int)
    case double(Double)
    case string(String)
    case array([JSON])
    case object([String: JSON])

    subscript(_ key: String) -> JSON? { if case .object(let fields) = self { fields[key] } else { nil } }
    var object: [String: JSON]? { if case .object(let fields) = self { fields } else { nil } }
    var array: [JSON]? { if case .array(let items) = self { items } else { nil } }
    var string: String? { if case .string(let text) = self { text } else { nil } }
    var bool: Bool? { if case .bool(let flag) = self { flag } else { nil } }
    var int: Int? { if case .int(let value) = self { value } else { nil } }
    /// True is not a number.
    var number: Double? {
        switch self {
        case .int(let value): Double(value)
        case .double(let value): value.isFinite ? value : nil
        default: nil
        }
    }

    /// One value and nothing after it. NaN is no JSON, and half of a surrogate pair is no text.
    static func read(_ data: Data) throws -> JSON {
        var reader = Reader(bytes: Array(data))
        guard String(validating: reader.bytes, as: UTF8.self) != nil else { throw Invalid() }
        let value = try reader.value(depth: 0)
        guard reader.peek() == nil else { throw Invalid() }
        return value
    }

    struct Invalid: Error {}

    private struct Reader {
        let bytes: [UInt8]
        var at = 0

        /// The next byte that is not a space.
        mutating func peek() -> UInt8? {
            while at < bytes.count, [32, 9, 10, 13].contains(bytes[at]) { at += 1 }
            return at < bytes.count ? bytes[at] : nil
        }

        mutating func take(_ byte: UInt8) -> Bool {
            guard peek() == byte else { return false }
            at += 1
            return true
        }

        mutating func value(depth: Int) throws -> JSON {
            guard depth < 100, let first = peek() else { throw Invalid() }
            switch first {
            case UInt8(ascii: "{"):
                at += 1
                var fields: [String: JSON] = [:]
                if take(UInt8(ascii: "}")) { return .object(fields) }
                repeat {
                    guard peek() == UInt8(ascii: "\"") else { throw Invalid() }
                    let key = try text()
                    guard take(UInt8(ascii: ":")) else { throw Invalid() }
                    fields[key] = try value(depth: depth + 1)
                } while take(UInt8(ascii: ","))
                guard take(UInt8(ascii: "}")) else { throw Invalid() }
                return .object(fields)
            case UInt8(ascii: "["):
                at += 1
                var items: [JSON] = []
                if take(UInt8(ascii: "]")) { return .array(items) }
                repeat { items.append(try value(depth: depth + 1)) } while take(UInt8(ascii: ","))
                guard take(UInt8(ascii: "]")) else { throw Invalid() }
                return .array(items)
            case UInt8(ascii: "\""): return .string(try text())
            case UInt8(ascii: "t"): return try word("true", .bool(true))
            case UInt8(ascii: "f"): return try word("false", .bool(false))
            case UInt8(ascii: "n"): return try word("null", .null)
            default: return try number()
            }
        }

        mutating func word(_ word: String, _ value: JSON) throws -> JSON {
            guard bytes[at...].starts(with: word.utf8) else { throw Invalid() }
            at += word.utf8.count
            return value
        }

        mutating func number() throws -> JSON {
            let start = at
            while at < bytes.count, "+-.eE0123456789".utf8.contains(bytes[at]) { at += 1 }
            let text = String(decoding: bytes[start..<at], as: UTF8.self)
            guard text.wholeMatch(of: /-?(0|[1-9][0-9]*)(\.[0-9]+)?([eE][+\-]?[0-9]+)?/) != nil else { throw Invalid() }
            if let value = Int(text) { return .int(value) }
            guard let value = Double(text) else { throw Invalid() }
            return .double(value)
        }

        /// From the opening quote to the closing one.
        mutating func text() throws -> String {
            at += 1
            var out: [UInt8] = []
            while at < bytes.count {
                let byte = bytes[at]
                at += 1
                if byte == UInt8(ascii: "\"") { return String(decoding: out, as: UTF8.self) }
                guard byte >= 32 else { throw Invalid() }
                guard byte == UInt8(ascii: "\\") else {
                    out.append(byte)
                    continue
                }
                guard at < bytes.count else { throw Invalid() }
                at += 1
                switch bytes[at - 1] {
                case UInt8(ascii: "\""): out.append(34)
                case UInt8(ascii: "\\"): out.append(92)
                case UInt8(ascii: "/"): out.append(47)
                case UInt8(ascii: "b"): out.append(8)
                case UInt8(ascii: "f"): out.append(12)
                case UInt8(ascii: "n"): out.append(10)
                case UInt8(ascii: "r"): out.append(13)
                case UInt8(ascii: "t"): out.append(9)
                case UInt8(ascii: "u"):
                    var code = try hex()
                    if 0xD800..<0xDC00 ~= code {
                        guard take(exactly: UInt8(ascii: "\\")), take(exactly: UInt8(ascii: "u")) else { throw Invalid() }
                        let low = try hex()
                        guard 0xDC00..<0xE000 ~= low else { throw Invalid() }
                        code = 0x10000 + (code - 0xD800) << 10 + (low - 0xDC00)
                    }
                    guard let scalar = Unicode.Scalar(code) else { throw Invalid() }
                    out += String(scalar).utf8
                default: throw Invalid()
                }
            }
            throw Invalid()
        }

        /// Without skipping spaces.
        mutating func take(exactly byte: UInt8) -> Bool {
            guard at < bytes.count, bytes[at] == byte else { return false }
            at += 1
            return true
        }

        mutating func hex() throws -> UInt32 {
            guard at + 4 <= bytes.count, bytes[at..<at + 4].allSatisfy({ Character(Unicode.Scalar($0)).isHexDigit }),
                let value = UInt32(String(decoding: bytes[at..<at + 4], as: UTF8.self), radix: 16)
            else { throw Invalid() }
            at += 4
            return value
        }
    }

    /// Compact, with the keys in order.
    var data: Data {
        var out = ""
        write(&out)
        return Data(out.utf8)
    }

    private func write(_ out: inout String) {
        switch self {
        case .null: out += "null"
        case .bool(let flag): out += flag ? "true" : "false"
        case .int(let value): out += String(value)
        case .double(let value): out += value.isFinite ? String(value) : "null"
        case .string(let text): Self.quote(text, &out)
        case .array(let items):
            out += "["
            for (index, item) in items.enumerated() {
                if index > 0 { out += "," }
                item.write(&out)
            }
            out += "]"
        case .object(let fields):
            out += "{"
            for (index, key) in fields.keys.sorted().enumerated() {
                if index > 0 { out += "," }
                Self.quote(key, &out)
                out += ":"
                fields[key]!.write(&out)
            }
            out += "}"
        }
    }

    private static func quote(_ text: String, _ out: inout String) {
        let backslash = "\\"
        out += "\""
        for scalar in text.unicodeScalars {
            if scalar == "\"" || scalar == "\\" {
                out += backslash
                out.unicodeScalars.append(scalar)
            } else if scalar.value < 32 {
                out += backslash + "u" + String(format: "%04x", scalar.value)
            } else {
                out.unicodeScalars.append(scalar)
            }
        }
        out += "\""
    }
}

extension JSON: ExpressibleByStringLiteral, ExpressibleByIntegerLiteral, ExpressibleByDictionaryLiteral, ExpressibleByArrayLiteral {
    init(stringLiteral value: String) { self = .string(value) }
    init(integerLiteral value: Int) { self = .int(value) }
    init(dictionaryLiteral elements: (String, JSON)...) { self = .object(Dictionary(elements) { _, last in last }) }
    init(arrayLiteral elements: JSON...) { self = .array(elements) }
}
