//
//  JSONValueParser.swift
//  Bittern
//
//  Reads JSON into `JSONValue`. `JSONDecoder` has to try each type in turn
//  and throw an error for every one that doesn't fit, which for a chart's
//  thousands of numbers takes longer than the network does; looking at a
//  value's first byte says what it is.
//

import Foundation

extension JSONValue {
    /// Parses a whole JSON document. Anything but exactly one valid value is
    /// an error.
    nonisolated init(parsing text: String) throws {
        var parser = JSONValueParser(bytes: Array(text.utf8))
        self = try parser.document()
    }
}

private nonisolated struct JSONValueParser {
    let bytes: [UInt8]
    private var index = 0

    /// Deeper than any message, and shallow enough for the stack.
    private static let maximumDepth = 128

    /// The powers of ten a `Double` holds exactly.
    private static let powersOfTen: [Double] = [
        1, 1e1, 1e2, 1e3, 1e4, 1e5, 1e6, 1e7, 1e8, 1e9, 1e10, 1e11,
        1e12, 1e13, 1e14, 1e15, 1e16, 1e17, 1e18, 1e19, 1e20, 1e21, 1e22
    ]

    init(bytes: [UInt8]) {
        self.bytes = bytes
    }

    mutating func document() throws -> JSONValue {
        let value = try value(depth: 0)
        skipWhitespace()
        guard index == bytes.count else { throw TradingViewError.malformedFrame }
        return value
    }

    private var next: UInt8? {
        index < bytes.count ? bytes[index] : nil
    }

    private mutating func skipWhitespace() {
        while let next, next == 0x20 || next == 0x0A || next == 0x0D || next == 0x09 {
            index += 1
        }
    }

    /// Moves past `byte` if it comes next.
    private mutating func skip(_ byte: UInt8) -> Bool {
        guard next == byte else { return false }
        index += 1
        return true
    }

    private mutating func expect(_ byte: UInt8) throws {
        guard skip(byte) else { throw TradingViewError.malformedFrame }
    }

    private mutating func value(depth: Int) throws -> JSONValue {
        guard depth < Self.maximumDepth else { throw TradingViewError.malformedFrame }
        skipWhitespace()
        switch next {
        case UInt8(ascii: "{"): return .object(try object(depth: depth))
        case UInt8(ascii: "["): return .array(try array(depth: depth))
        case UInt8(ascii: "\""): return .string(try string())
        case UInt8(ascii: "t"): return try literal("true", .bool(true))
        case UInt8(ascii: "f"): return try literal("false", .bool(false))
        case UInt8(ascii: "n"): return try literal("null", .null)
        default: return .number(try number())
        }
    }

    private mutating func literal(_ text: StaticString, _ value: JSONValue) throws -> JSONValue {
        let end = index + text.utf8CodeUnitCount
        guard end <= bytes.count,
              bytes[index..<end].elementsEqual(UnsafeBufferPointer(start: text.utf8Start, count: text.utf8CodeUnitCount))
        else {
            throw TradingViewError.malformedFrame
        }
        index = end
        return value
    }

    private mutating func object(depth: Int) throws -> [String: JSONValue] {
        try expect(UInt8(ascii: "{"))
        var members: [String: JSONValue] = [:]
        skipWhitespace()
        if skip(UInt8(ascii: "}")) { return members }
        while true {
            skipWhitespace()
            let key = try string()
            skipWhitespace()
            try expect(UInt8(ascii: ":"))
            let member = try value(depth: depth + 1)
            // The first of two with one name, as `JSONDecoder` keeps.
            if members[key] == nil { members[key] = member }
            skipWhitespace()
            if skip(UInt8(ascii: "}")) { return members }
            try expect(UInt8(ascii: ","))
        }
    }

    private mutating func array(depth: Int) throws -> [JSONValue] {
        try expect(UInt8(ascii: "["))
        var elements: [JSONValue] = []
        skipWhitespace()
        if skip(UInt8(ascii: "]")) { return elements }
        while true {
            elements.append(try value(depth: depth + 1))
            skipWhitespace()
            if skip(UInt8(ascii: "]")) { return elements }
            try expect(UInt8(ascii: ","))
        }
    }

    // MARK: - Strings

    private mutating func string() throws -> String {
        try expect(UInt8(ascii: "\""))
        let start = index
        while let next {
            switch next {
            case UInt8(ascii: "\""):
                defer { index += 1 }
                return String(decoding: bytes[start..<index], as: UTF8.self)
            case UInt8(ascii: "\\"):
                return try escapedString(from: start)
            case 0..<0x20:
                throw TradingViewError.malformedFrame
            default:
                index += 1
            }
        }
        throw TradingViewError.malformedFrame
    }

    /// The rest of a string whose first escape is at `index`.
    private mutating func escapedString(from start: Int) throws -> String {
        var text = Array(bytes[start..<index])
        while let next {
            index += 1
            switch next {
            case UInt8(ascii: "\""):
                return String(decoding: text, as: UTF8.self)
            case UInt8(ascii: "\\"):
                guard let escape = self.next else { throw TradingViewError.malformedFrame }
                index += 1
                switch escape {
                case UInt8(ascii: "\""), UInt8(ascii: "\\"), UInt8(ascii: "/"): text.append(escape)
                case UInt8(ascii: "b"): text.append(0x08)
                case UInt8(ascii: "f"): text.append(0x0C)
                case UInt8(ascii: "n"): text.append(0x0A)
                case UInt8(ascii: "r"): text.append(0x0D)
                case UInt8(ascii: "t"): text.append(0x09)
                case UInt8(ascii: "u"): text.append(contentsOf: Array(String(try escapedScalar()).utf8))
                default: throw TradingViewError.malformedFrame
                }
            case 0..<0x20:
                throw TradingViewError.malformedFrame
            default:
                text.append(next)
            }
        }
        throw TradingViewError.malformedFrame
    }

    /// The character after `\u`: four hex digits, or two such escapes for one
    /// outside the first 65,536.
    private mutating func escapedScalar() throws -> Unicode.Scalar {
        let first = try hexDigits()
        if let scalar = Unicode.Scalar(first) { return scalar }
        guard (0xD800..<0xDC00).contains(first) else { throw TradingViewError.malformedFrame }
        try expect(UInt8(ascii: "\\"))
        try expect(UInt8(ascii: "u"))
        let second = try hexDigits()
        guard (0xDC00..<0xE000).contains(second),
              let scalar = Unicode.Scalar(0x10000 + (first - 0xD800) << 10 + (second - 0xDC00))
        else {
            throw TradingViewError.malformedFrame
        }
        return scalar
    }

    private mutating func hexDigits() throws -> UInt32 {
        var value: UInt32 = 0
        for _ in 0..<4 {
            guard let digit = next.flatMap({ Character(Unicode.Scalar($0)).hexDigitValue }) else {
                throw TradingViewError.malformedFrame
            }
            value = value << 4 | UInt32(digit)
            index += 1
        }
        return value
    }

    // MARK: - Numbers

    private mutating func number() throws -> Double {
        let start = index
        let isNegative = skip(UInt8(ascii: "-"))
        var mantissa: UInt64 = 0
        var digitCount = 0
        var fractionDigits = 0

        let isZero = next == UInt8(ascii: "0")
        try digits(into: &mantissa, count: &digitCount)
        // JSON has no leading zeros.
        guard !isZero || digitCount == 1 else { throw TradingViewError.malformedFrame }
        if skip(UInt8(ascii: ".")) {
            let whole = digitCount
            try digits(into: &mantissa, count: &digitCount)
            fractionDigits = digitCount - whole
        }
        var hasExponent = false
        if skip(UInt8(ascii: "e")) || skip(UInt8(ascii: "E")) {
            hasExponent = true
            if !skip(UInt8(ascii: "-")) { _ = skip(UInt8(ascii: "+")) }
            var exponent: UInt64 = 0
            var count = 0
            try digits(into: &exponent, count: &count)
        }

        // Both sides of the division are exact, so its one rounding gives
        // the nearest `Double`, as the general conversion would.
        if !hasExponent, digitCount <= 18, mantissa <= 1 << 53, fractionDigits < Self.powersOfTen.count {
            let magnitude = Double(mantissa) / Self.powersOfTen[fractionDigits]
            return isNegative ? -magnitude : magnitude
        }
        guard let value = Double(String(decoding: bytes[start..<index], as: UTF8.self)), value.isFinite else {
            throw TradingViewError.malformedFrame
        }
        return value
    }

    /// Reads at least one digit. `value` is only right up to 18 digits.
    private mutating func digits(into value: inout UInt64, count: inout Int) throws {
        let start = index
        while let next, (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(next) {
            value = value &* 10 &+ UInt64(next - UInt8(ascii: "0"))
            index += 1
        }
        guard index > start else { throw TradingViewError.malformedFrame }
        count += index - start
    }
}
