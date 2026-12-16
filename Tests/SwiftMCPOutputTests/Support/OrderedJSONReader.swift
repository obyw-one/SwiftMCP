import Foundation
import ToonFormat

// MARK: - OrderedJSONReader

/// Reads JSON into a ``TOONValue`` and KEEPS THE ORDER OF THE KEYS.
///
/// Test support, and it has to exist: TOON § 2 makes the order of an object's keys part of the output, and
/// neither of Foundation's readers can report it. `JSONSerialization` answers an `NSDictionary`;
/// `JSONDecoder` leaves `KeyedDecodingContainer.allKeys` in an undefined order — measured on this toolchain,
/// `{"zeta","alpha","mid","beta","a","Z"}` came back as `mid, Z, zeta, alpha, a, beta`. A fixture read
/// through either would be encoded with its lines in the wrong order and the conformance run would fail for a
/// reason that is not the renderer's.
///
/// The reader unescapes on its own and never calls into `ToonFormat`. Sharing a routine with the code under
/// test is how a fault in both ends up agreeing, and a conformance oracle that agrees with its subject proves
/// nothing.
///
/// The number grammar is JSON's, not Swift's: `Int64(_:)` and `Double(_:)` both accept more than JSON does
/// (`007`, `+5`, `.5`, `1.`), and an oracle must not be looser than the format it reads.
enum OrderedJSONReader {

    struct ParseError: Error, CustomStringConvertible {
        let message: String
        let offset: Int

        var description: String { "\(message) at scalar offset \(offset)" }
    }

    static func read(_ data: Data) throws -> TOONValue {
        guard let text = String(data: data, encoding: .utf8) else {
            throw ParseError(message: "the input is not UTF-8", offset: 0)
        }
        return try read(text)
    }

    static func read(_ text: String) throws -> TOONValue {
        var scanner = Scanner(scalars: Array(text.unicodeScalars))
        let value = try scanner.value()
        scanner.skipWhitespace()
        guard scanner.isAtEnd else {
            throw ParseError(message: "trailing content", offset: scanner.offset)
        }
        return value
    }

    // MARK: - Scanner

    private struct Scanner {

        /// Deepest nesting followed. The scanner recurses, so a file of nothing but open brackets would take
        /// the test process down with a stack overflow; the limit turns that into an error. The fixtures nest
        /// about five deep.
        static let depthLimit = 256

        let scalars: [Unicode.Scalar]
        var offset = 0
        private var depth = 0

        var isAtEnd: Bool { offset >= scalars.count }

        private var head: Unicode.Scalar? { offset < scalars.count ? scalars[offset] : nil }

        mutating func skipWhitespace() {
            while let scalar = head, scalar == " " || scalar == "\t" || scalar == "\n" || scalar == "\r" {
                offset += 1
            }
        }

        mutating func value() throws -> TOONValue {
            skipWhitespace()
            guard let scalar = head else {
                throw ParseError(message: "unexpected end of input", offset: offset)
            }
            switch scalar {
            case "{", "[":
                guard depth < Self.depthLimit else {
                    throw ParseError(message: "nesting too deep", offset: offset)
                }
                depth += 1
                defer { depth -= 1 }
                return scalar == "{" ? try object() : try array()
            case "\"":
                return .string(try string())
            case "t":
                try literal("true")
                return .bool(true)
            case "f":
                try literal("false")
                return .bool(false)
            case "n":
                try literal("null")
                return .null
            default:
                return try number()
            }
        }

        private mutating func literal(_ word: String) throws {
            for expected in word.unicodeScalars {
                guard head == expected else {
                    throw ParseError(message: "expected '\(word)'", offset: offset)
                }
                offset += 1
            }
        }

        private mutating func object() throws -> TOONValue {
            offset += 1
            var object = TOONObject()
            skipWhitespace()
            if head == "}" {
                offset += 1
                return .object(object)
            }
            while true {
                skipWhitespace()
                guard head == "\"" else { throw ParseError(message: "expected a key", offset: offset) }
                let key = try string()
                skipWhitespace()
                guard head == ":" else { throw ParseError(message: "expected ':'", offset: offset) }
                offset += 1
                object[key] = try value()
                skipWhitespace()
                switch head {
                case ",":
                    offset += 1
                case "}":
                    offset += 1
                    return .object(object)
                default:
                    throw ParseError(message: "expected ',' or '}'", offset: offset)
                }
            }
        }

        private mutating func array() throws -> TOONValue {
            offset += 1
            var items: [TOONValue] = []
            skipWhitespace()
            if head == "]" {
                offset += 1
                return .array(items)
            }
            while true {
                items.append(try value())
                skipWhitespace()
                switch head {
                case ",":
                    offset += 1
                case "]":
                    offset += 1
                    return .array(items)
                default:
                    throw ParseError(message: "expected ',' or ']'", offset: offset)
                }
            }
        }

        private mutating func string() throws -> String {
            offset += 1
            var out = String.UnicodeScalarView()
            while true {
                guard let scalar = head else {
                    throw ParseError(message: "unterminated string", offset: offset)
                }
                offset += 1
                switch scalar {
                case "\"":
                    return String(out)
                case "\\":
                    out.append(try escape())
                default:
                    guard scalar.value >= 0x20 else {
                        throw ParseError(message: "a control scalar needs an escape", offset: offset - 1)
                    }
                    out.append(scalar)
                }
            }
        }

        /// JSON's eight one-scalar escapes. The solidus is escapable but not required to be, which is why
        /// `/` appears on both sides.
        private static let oneScalarEscapes: [Unicode.Scalar: Unicode.Scalar] = [
            "\"": "\"",
            "\\": "\\",
            // swiftlint:disable:next hardcoded_path_construction
            "/": "/",
            "b": Unicode.Scalar(0x08)!,
            "f": Unicode.Scalar(0x0C)!,
            "n": "\n",
            "r": "\r",
            "t": "\t",
        ]

        private mutating func escape() throws -> Unicode.Scalar {
            guard let marker = head else {
                throw ParseError(message: "unterminated escape", offset: offset)
            }
            offset += 1
            if marker == "u" { return try codePoint() }
            guard let scalar = Self.oneScalarEscapes[marker] else {
                throw ParseError(message: "unknown escape '\\\(marker)'", offset: offset)
            }
            return scalar
        }

        /// `\uXXXX`, joining a surrogate pair. JSON writes an astral scalar as two escapes; a `Unicode.Scalar`
        /// cannot hold half of one, so the pair is joined here rather than surfaced.
        private mutating func codePoint() throws -> Unicode.Scalar {
            let high = try hexQuad()
            guard high >= 0xD800, high <= 0xDBFF else {
                guard let scalar = Unicode.Scalar(high) else {
                    throw ParseError(message: "invalid code point", offset: offset)
                }
                return scalar
            }
            guard head == "\\", offset + 1 < scalars.count, scalars[offset + 1] == "u" else {
                throw ParseError(message: "expected a low surrogate", offset: offset)
            }
            offset += 2
            let low = try hexQuad()
            guard low >= 0xDC00, low <= 0xDFFF else {
                throw ParseError(message: "invalid low surrogate", offset: offset)
            }
            guard let scalar = Unicode.Scalar(0x10000 + ((high - 0xD800) << 10) + (low - 0xDC00)) else {
                throw ParseError(message: "invalid surrogate pair", offset: offset)
            }
            return scalar
        }

        private mutating func hexQuad() throws -> UInt32 {
            var value: UInt32 = 0
            for _ in 0..<4 {
                guard let scalar = head, let digit = scalar.hexValue else {
                    throw ParseError(message: "expected a hexadecimal digit", offset: offset)
                }
                value = value << 4 | UInt32(digit)
                offset += 1
            }
            return value
        }

        /// JSON's number grammar, not Swift's. `Int64(_:)` and `Double(_:)` both accept more than JSON does
        /// — `007`, `+5`, `.5`, `1.` — and an oracle must not be looser than the format it reads.
        private mutating func number() throws -> TOONValue {
            let start = offset
            if head == "-" { offset += 1 }
            try integerPart()
            let fraction = try fractionPart()
            let exponent = try exponentPart()

            let token = String(String.UnicodeScalarView(scalars[start..<offset]))
            if !fraction, !exponent, let integer = Int64(token) { return .int(integer) }
            guard let number = Double(token), number.isFinite else {
                throw ParseError(message: "the number '\(token)' does not fit", offset: start)
            }
            return .double(number)
        }

        /// A single zero, or a digit from 1 to 9 and then any digits.
        private mutating func integerPart() throws {
            guard let first = head, first.isDigit else {
                throw ParseError(message: "expected a digit", offset: offset)
            }
            offset += 1
            guard first != "0" else { return }
            takeDigits()
        }

        private mutating func fractionPart() throws -> Bool {
            guard head == "." else { return false }
            offset += 1
            try requireDigit(after: "the point")
            return true
        }

        private mutating func exponentPart() throws -> Bool {
            guard head == "e" || head == "E" else { return false }
            offset += 1
            if head == "+" || head == "-" { offset += 1 }
            try requireDigit(after: "the exponent marker")
            return true
        }

        private mutating func requireDigit(after part: String) throws {
            guard head?.isDigit == true else {
                throw ParseError(message: "expected a digit after \(part)", offset: offset)
            }
            takeDigits()
        }

        private mutating func takeDigits() {
            while head?.isDigit == true { offset += 1 }
        }
    }
}

// MARK: - Scalar classification

extension Unicode.Scalar {

    fileprivate var isDigit: Bool { self >= "0" && self <= "9" }

    fileprivate var hexValue: Int? {
        switch self {
        case "0"..."9": Int(value - 0x30)
        case "a"..."f": Int(value - 0x61) + 10
        case "A"..."F": Int(value - 0x41) + 10
        default: nil
        }
    }
}
