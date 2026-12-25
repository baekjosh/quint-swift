import Foundation

/// Direct pure-Swift UTF-8 RFC 8259 JSON parser tailored for ADR-015 ITF traces and values.
///
/// Avoids exception-driven `Codable` container probing and Darwin/Linux `NSNumber` bridging
/// differences, guaranteeing fast decoding and a closed `ITFDecodingError` refusal vocabulary.
struct ITFJSONParser {
    private static let maxNestingDepth = 256

    private let bytes: UnsafeBufferPointer<UInt8>
    private var index: Int = 0
    private var depth: Int = 0

    static func decodeTrace(from data: Data) throws -> ITFTrace {
        try data.withUnsafeBytes { raw in
            let buffer = raw.bindMemory(to: UInt8.self)
            var parser = ITFJSONParser(bytes: buffer)
            let trace = try parser.parseTrace()
            try parser.expectEndOfInput()
            return trace
        }
    }

    static func decodeValue(from data: Data) throws -> ITFValue {
        try data.withUnsafeBytes { raw in
            let buffer = raw.bindMemory(to: UInt8.self)
            var parser = ITFJSONParser(bytes: buffer)
            let value = try parser.parseITFValue()
            try parser.expectEndOfInput()
            return value
        }
    }

    // MARK: - Top-level ITFTrace

    private mutating func parseTrace() throws -> ITFTrace {
        skipWhitespace()
        guard consumeIf(0x7B) else { // '{'
            throw ITFDecodingError.malformed("ITF trace root must be a JSON object")
        }
        try enterNesting()
        defer { depth -= 1 }

        var meta: [String: ITFMetaValue]?
        var params: [String]?
        var vars: [String]?
        var states: [[String: ITFValue]]?
        var loop: Int?

        skipWhitespace()
        if !consumeIf(0x7D) { // '}'
            while true {
                let key = try parseString()
                try expectByte(0x3A, message: "expected ':' after trace key \"\(key)\"")
                skipWhitespace()

                switch key {
                case "#meta":
                    if try consumeNullIfPresent() {
                        meta = nil
                    } else {
                        meta = try parseMetaObject()
                    }
                case "params":
                    if try consumeNullIfPresent() {
                        params = nil
                    } else {
                        params = try parseStringArray(field: "params")
                    }
                case "vars":
                    vars = try parseStringArray(field: "vars")
                case "states":
                    states = try parseStates()
                case "loop":
                    if try consumeNullIfPresent() {
                        loop = nil
                    } else {
                        loop = try parseExactInt(field: "loop")
                    }
                default:
                    try skipJSONValue()
                }

                skipWhitespace()
                if consumeIf(0x7D) { break }
                try expectByte(0x2C, message: "expected ',' or '}' in trace object")
                skipWhitespace()
            }
        }

        guard let vars else {
            throw ITFDecodingError.malformed("missing required \"vars\" field")
        }
        guard let states else {
            throw ITFDecodingError.malformed("missing required \"states\" field")
        }
        return try ITFTrace(meta: meta, params: params, vars: vars, states: states, loop: loop)
    }

    private mutating func parseStates() throws -> [[String: ITFValue]] {
        skipWhitespace()
        guard consumeIf(0x5B) else { // '['
            throw ITFDecodingError.malformed("states must be an array of state objects")
        }
        try enterNesting()
        defer { depth -= 1 }

        var states: [[String: ITFValue]] = []
        var keyCountHint = 8
        skipWhitespace()
        if consumeIf(0x5D) { return states }

        while true {
            skipWhitespace()
            guard consumeIf(0x7B) else { // '{'
                throw ITFDecodingError.malformed("each entry in states must be a JSON object")
            }
            try enterNesting()
            var values: [String: ITFValue] = [:]
            values.reserveCapacity(keyCountHint)
            skipWhitespace()
            if !consumeIf(0x7D) {
                while true {
                    let key = try parseString()
                    try expectByte(0x3A, message: "expected ':' after state key \"\(key)\"")
                    if key == "#meta" {
                        try skipJSONValue()
                    } else {
                        values[key] = try parseITFValue()
                    }
                    skipWhitespace()
                    if consumeIf(0x7D) { break }
                    try expectByte(0x2C, message: "expected ',' or '}' in state object")
                    skipWhitespace()
                }
            }
            depth -= 1
            keyCountHint = max(keyCountHint, values.count)
            states.append(values)

            skipWhitespace()
            if consumeIf(0x5D) { break }
            try expectByte(0x2C, message: "expected ',' or ']' in states array")
        }
        return states
    }

    private mutating func parseStringArray(field: String) throws -> [String] {
        skipWhitespace()
        guard consumeIf(0x5B) else {
            throw ITFDecodingError.malformed("\(field) must be an array of strings")
        }
        try enterNesting()
        defer { depth -= 1 }

        var result: [String] = []
        skipWhitespace()
        if consumeIf(0x5D) { return result }

        while true {
            skipWhitespace()
            guard peek() == 0x22 else {
                throw ITFDecodingError.malformed("\(field) must contain only strings")
            }
            result.append(try parseString())
            skipWhitespace()
            if consumeIf(0x5D) { break }
            try expectByte(0x2C, message: "expected ',' or ']' in \(field)")
        }
        return result
    }

    private mutating func parseExactInt(field: String) throws -> Int {
        skipWhitespace()
        guard let byte = peek(), byte == 0x2D || (byte >= 0x30 && byte <= 0x39) else {
            throw ITFDecodingError.malformed("\(field) must be an integer")
        }
        let (raw, isFloating) = try parseNumberToken()
        guard !isFloating, let value = Int(raw) else {
            throw ITFDecodingError.malformed("\(field) must be an integer, got \(raw)")
        }
        return value
    }

    // MARK: - ITFValue

    private mutating func parseITFValue() throws -> ITFValue {
        skipWhitespace()
        guard let byte = peek() else {
            throw ITFDecodingError.malformed("unexpected end of JSON input")
        }
        switch byte {
        case 0x7B: // '{'
            return try parseITFObject()
        case 0x5B: // '['
            return .list(try parseITFArray())
        case 0x22: // '"'
            return .string(try parseString())
        case 0x74: // 't'
            try expectLiteral("true")
            return .bool(true)
        case 0x66: // 'f'
            try expectLiteral("false")
            return .bool(false)
        case 0x6E: // 'n'
            try expectLiteral("null")
            throw ITFDecodingError.malformed("null is not an ITF value")
        case 0x2D, 0x30...0x39:
            let (raw, isFloating) = try parseNumberToken()
            if isFloating {
                throw ITFDecodingError.nonBigintNumber(raw)
            }
            guard let integer = Int64(raw),
                  integer >= -ITFValue.maximumPlainIntegerMagnitude,
                  integer <= ITFValue.maximumPlainIntegerMagnitude
            else {
                throw ITFDecodingError.nonBigintNumber(raw)
            }
            return .int(integer)
        default:
            throw ITFDecodingError.malformed("unexpected byte 0x\(String(byte, radix: 16))")
        }
    }

    private mutating func parseITFObject() throws -> ITFValue {
        index += 1 // consume '{'
        try enterNesting()
        defer { depth -= 1 }

        skipWhitespace()
        if consumeIf(0x7D) { return .record([:]) }

        let firstKey = try parseString()
        try expectByte(0x3A, message: "expected ':' after key \"\(firstKey)\"")

        if firstKey.hasPrefix("#") {
            if firstKey == "#unserializable" {
                try skipJSONValue()
                throw ITFDecodingError.unserializable
            }
            let value: ITFValue
            switch firstKey {
            case "#bigint":
                skipWhitespace()
                guard peek() == 0x22 else {
                    throw ITFDecodingError.malformed("#bigint value must be a string")
                }
                value = .int(try ITFValue.decodeBigint(try parseString()))
            case "#tup":
                skipWhitespace()
                guard peek() == 0x5B else {
                    throw ITFDecodingError.malformed("#tup value must be an array")
                }
                value = .tuple(try parseITFArray())
            case "#set":
                skipWhitespace()
                guard peek() == 0x5B else {
                    throw ITFDecodingError.malformed("#set value must be an array")
                }
                value = .set(try parseITFArray())
            case "#map":
                skipWhitespace()
                guard peek() == 0x5B else {
                    throw ITFDecodingError.malformed("#map value must be an array")
                }
                value = .map(try parseITFMap())
            default:
                throw ITFDecodingError.malformed("unknown ITF form \(firstKey)")
            }

            skipWhitespace()
            if consumeIf(0x7D) { return value }
            try expectByte(0x2C, message: "expected ',' or '}' in \(firstKey) object")
            // Check remaining keys so `#unserializable` keeps precedence if present.
            while true {
                skipWhitespace()
                let extraKey = try parseString()
                try expectByte(0x3A, message: "expected ':' after key \"\(extraKey)\"")
                try skipJSONValue()
                if extraKey == "#unserializable" {
                    throw ITFDecodingError.unserializable
                }
                skipWhitespace()
                if consumeIf(0x7D) { break }
                try expectByte(0x2C, message: "expected ',' or '}' in object")
            }
            throw ITFDecodingError.malformed("\(firstKey) object carries extra keys")
        }

        let firstValue = try parseITFValue()
        skipWhitespace()
        if consumeIf(0x7D) {
            return .record([firstKey: firstValue])
        }

        // Fast path for the canonical ADR-015 variant form `{"tag": "...", "value": ...}`.
        if firstKey == "tag", case .string(let tag) = firstValue {
            try expectByte(0x2C, message: "expected ',' or '}' in object")
            skipWhitespace()
            let secondKey = try parseString()
            try expectByte(0x3A, message: "expected ':' after key \"\(secondKey)\"")
            if secondKey == "#unserializable" {
                try skipJSONValue()
                throw ITFDecodingError.unserializable
            }
            if secondKey.hasPrefix("#") {
                throw ITFDecodingError.malformed("\(secondKey) object carries extra keys")
            }
            let secondValue = try parseITFValue()
            skipWhitespace()
            if consumeIf(0x7D) {
                if secondKey == "value" {
                    return .variant(tag: tag, value: secondValue)
                }
                var fields: [String: ITFValue] = [:]
                fields.reserveCapacity(2)
                fields[firstKey] = firstValue
                fields[secondKey] = secondValue
                return .record(fields)
            }
            var fields: [String: ITFValue] = [:]
            fields.reserveCapacity(4)
            fields[firstKey] = firstValue
            fields[secondKey] = secondValue
            while true {
                try expectByte(0x2C, message: "expected ',' or '}' in object")
                skipWhitespace()
                let key = try parseString()
                try expectByte(0x3A, message: "expected ':' after key \"\(key)\"")
                if key == "#unserializable" {
                    try skipJSONValue()
                    throw ITFDecodingError.unserializable
                }
                if key.hasPrefix("#") {
                    throw ITFDecodingError.malformed("\(key) object carries extra keys")
                }
                fields[key] = try parseITFValue()
                skipWhitespace()
                if consumeIf(0x7D) { break }
            }
            if fields.count == 2,
               case .string(let finalTag)? = fields["tag"],
               let finalValue = fields["value"] {
                return .variant(tag: finalTag, value: finalValue)
            }
            return .record(fields)
        }

        var fields: [String: ITFValue] = [firstKey: firstValue]

        while true {
            try expectByte(0x2C, message: "expected ',' or '}' in object")
            skipWhitespace()
            let key = try parseString()
            try expectByte(0x3A, message: "expected ':' after key \"\(key)\"")
            if key == "#unserializable" {
                try skipJSONValue()
                throw ITFDecodingError.unserializable
            }
            if key.hasPrefix("#") {
                throw ITFDecodingError.malformed("\(key) object carries extra keys")
            }
            fields[key] = try parseITFValue()
            skipWhitespace()
            if consumeIf(0x7D) { break }
        }

        if fields.count == 2,
           case .string(let tag)? = fields["tag"],
           let value = fields["value"] {
            return .variant(tag: tag, value: value)
        }
        return .record(fields)
    }

    private mutating func parseITFArray() throws -> [ITFValue] {
        index += 1 // consume '['
        try enterNesting()
        defer { depth -= 1 }

        var elements: [ITFValue] = []
        skipWhitespace()
        if consumeIf(0x5D) { return elements }

        while true {
            elements.append(try parseITFValue())
            skipWhitespace()
            if consumeIf(0x5D) { break }
            try expectByte(0x2C, message: "expected ',' or ']' in array")
        }
        return elements
    }

    private mutating func parseITFMap() throws -> [ITFMapEntry] {
        index += 1 // consume '['
        try enterNesting()
        defer { depth -= 1 }

        var entries: [ITFMapEntry] = []
        var seenKeys: Set<ITFValue>?
        skipWhitespace()
        if consumeIf(0x5D) { return entries }

        while true {
            skipWhitespace()
            guard peek() == 0x5B else {
                throw ITFDecodingError.malformed("#map entry must be a 2-element array")
            }
            let elements = try parseITFArray()
            guard elements.count == 2 else {
                throw ITFDecodingError.malformed("#map entry has \(elements.count) elements")
            }
            let key = elements[0]
            if entries.count == 1 {
                var set: Set<ITFValue> = [entries[0].key]
                guard set.insert(key).inserted else {
                    throw ITFDecodingError.duplicateMapKey(key)
                }
                seenKeys = set
            } else if entries.count > 1 {
                guard seenKeys!.insert(key).inserted else {
                    throw ITFDecodingError.duplicateMapKey(key)
                }
            }
            entries.append(ITFMapEntry(key: key, value: elements[1]))

            skipWhitespace()
            if consumeIf(0x5D) { break }
            try expectByte(0x2C, message: "expected ',' or ']' in #map")
        }
        return entries
    }

    // MARK: - Arbitrary JSON (#meta)

    private mutating func parseMetaObject() throws -> [String: ITFMetaValue] {
        skipWhitespace()
        guard consumeIf(0x7B) else {
            throw ITFDecodingError.malformed("#meta must be a JSON object")
        }
        try enterNesting()
        defer { depth -= 1 }

        var fields: [String: ITFMetaValue] = [:]
        skipWhitespace()
        if consumeIf(0x7D) { return fields }

        while true {
            let key = try parseString()
            try expectByte(0x3A, message: "expected ':' after #meta key \"\(key)\"")
            fields[key] = try parseMetaValue()
            skipWhitespace()
            if consumeIf(0x7D) { break }
            try expectByte(0x2C, message: "expected ',' or '}' in #meta")
            skipWhitespace()
        }
        return fields
    }

    private mutating func parseMetaValue() throws -> ITFMetaValue {
        skipWhitespace()
        guard let byte = peek() else {
            throw ITFDecodingError.malformed("unexpected end of JSON input in #meta")
        }
        switch byte {
        case 0x7B: // '{'
            return .object(try parseMetaObject())
        case 0x5B: // '['
            index += 1
            try enterNesting()
            defer { depth -= 1 }
            var elements: [ITFMetaValue] = []
            skipWhitespace()
            if consumeIf(0x5D) { return .array(elements) }
            while true {
                elements.append(try parseMetaValue())
                skipWhitespace()
                if consumeIf(0x5D) { break }
                try expectByte(0x2C, message: "expected ',' or ']' in #meta array")
            }
            return .array(elements)
        case 0x22: // '"'
            return .string(try parseString())
        case 0x74: // 't'
            try expectLiteral("true")
            return .bool(true)
        case 0x66: // 'f'
            try expectLiteral("false")
            return .bool(false)
        case 0x6E: // 'n'
            try expectLiteral("null")
            return .null
        case 0x2D, 0x30...0x39:
            let (raw, isFloating) = try parseNumberToken()
            if !isFloating, let integer = Int64(raw) {
                return .int(integer)
            }
            guard let double = Double(raw), double.isFinite else {
                throw ITFDecodingError.malformed("#meta number \(raw) does not fit in Double")
            }
            return .double(double)
        default:
            throw ITFDecodingError.malformed("unexpected byte in #meta")
        }
    }

    private mutating func skipJSONValue() throws {
        skipWhitespace()
        guard let byte = peek() else {
            throw ITFDecodingError.malformed("unexpected end of JSON input")
        }
        switch byte {
        case 0x7B: // '{'
            index += 1
            try enterNesting()
            defer { depth -= 1 }
            skipWhitespace()
            if consumeIf(0x7D) { return }
            while true {
                _ = try parseString()
                try expectByte(0x3A, message: "expected ':' in object")
                try skipJSONValue()
                skipWhitespace()
                if consumeIf(0x7D) { break }
                try expectByte(0x2C, message: "expected ',' or '}' in object")
                skipWhitespace()
            }
        case 0x5B: // '['
            index += 1
            try enterNesting()
            defer { depth -= 1 }
            skipWhitespace()
            if consumeIf(0x5D) { return }
            while true {
                try skipJSONValue()
                skipWhitespace()
                if consumeIf(0x5D) { break }
                try expectByte(0x2C, message: "expected ',' or ']' in array")
            }
        case 0x22: // '"'
            _ = try parseString()
        case 0x74: // 't'
            try expectLiteral("true")
        case 0x66: // 'f'
            try expectLiteral("false")
        case 0x6E: // 'n'
            try expectLiteral("null")
        case 0x2D, 0x30...0x39:
            _ = try parseNumberToken()
        default:
            throw ITFDecodingError.malformed("unexpected byte 0x\(String(byte, radix: 16))")
        }
    }

    // MARK: - Primitives

    private mutating func parseString() throws -> String {
        skipWhitespace()
        guard consumeIf(0x22) else {
            throw ITFDecodingError.malformed("expected JSON string")
        }
        let start = index
        while index < bytes.count {
            let byte = bytes[index]
            if byte == 0x22 { // '"'
                let slice = UnsafeBufferPointer(rebasing: bytes[start..<index])
                index += 1
                return String(decoding: slice, as: UTF8.self)
            }
            if byte == 0x5C { // '\'
                return try parseEscapedString(prefixStart: start)
            }
            if byte < 0x20 {
                throw ITFDecodingError.malformed("unescaped control character in JSON string")
            }
            index += 1
        }
        throw ITFDecodingError.malformed("unterminated JSON string")
    }

    private mutating func parseEscapedString(prefixStart: Int) throws -> String {
        var output: [UInt8] = []
        output.reserveCapacity(index - prefixStart + 16)
        output.append(contentsOf: bytes[prefixStart..<index])

        while index < bytes.count {
            let byte = bytes[index]
            if byte == 0x22 { // '"'
                index += 1
                return String(decoding: output, as: UTF8.self)
            }
            if byte < 0x20 {
                throw ITFDecodingError.malformed("unescaped control character in JSON string")
            }
            if byte != 0x5C {
                output.append(byte)
                index += 1
                continue
            }

            index += 1 // skip '\'
            guard index < bytes.count else {
                throw ITFDecodingError.malformed("unterminated escape sequence in JSON string")
            }
            let escaped = bytes[index]
            index += 1
            switch escaped {
            case 0x22: output.append(0x22) // \"
            case 0x5C: output.append(0x5C) // \\
            case 0x2F: output.append(0x2F) // \/
            case 0x62: output.append(0x08) // \b
            case 0x66: output.append(0x0C) // \f
            case 0x6E: output.append(0x0A) // \n
            case 0x72: output.append(0x0D) // \r
            case 0x74: output.append(0x09) // \t
            case 0x75: // \uXXXX
                let unit = try parseHex4()
                let scalar: Unicode.Scalar
                if (0xD800...0xDBFF).contains(unit) {
                    guard index + 1 < bytes.count,
                          bytes[index] == 0x5C,
                          bytes[index + 1] == 0x75
                    else {
                        throw ITFDecodingError.malformed("unpaired high UTF-16 surrogate")
                    }
                    index += 2
                    let low = try parseHex4()
                    guard (0xDC00...0xDFFF).contains(low) else {
                        throw ITFDecodingError.malformed("invalid low UTF-16 surrogate")
                    }
                    let codePoint = 0x10000 + ((unit - 0xD800) << 10) + (low - 0xDC00)
                    guard let combined = Unicode.Scalar(codePoint) else {
                        throw ITFDecodingError.malformed("invalid Unicode scalar")
                    }
                    scalar = combined
                } else if (0xDC00...0xDFFF).contains(unit) {
                    throw ITFDecodingError.malformed("unpaired low UTF-16 surrogate")
                } else if let direct = Unicode.Scalar(unit) {
                    scalar = direct
                } else {
                    throw ITFDecodingError.malformed("invalid Unicode scalar")
                }
                output.append(contentsOf: scalar.utf8)
            default:
                throw ITFDecodingError.malformed("invalid JSON escape sequence")
            }
        }
        throw ITFDecodingError.malformed("unterminated JSON string")
    }

    private mutating func parseHex4() throws -> UInt32 {
        guard index + 4 <= bytes.count else {
            throw ITFDecodingError.malformed("truncated \\u escape sequence")
        }
        var result: UInt32 = 0
        for _ in 0..<4 {
            let byte = bytes[index]
            index += 1
            let nibble: UInt32
            switch byte {
            case 0x30...0x39: nibble = UInt32(byte - 0x30)
            case 0x41...0x46: nibble = UInt32(byte - 0x41 + 10)
            case 0x61...0x66: nibble = UInt32(byte - 0x61 + 10)
            default:
                throw ITFDecodingError.malformed("invalid hex digit in \\u escape sequence")
            }
            result = (result << 4) | nibble
        }
        return result
    }

    private mutating func parseNumberToken() throws -> (raw: String, isFloating: Bool) {
        let start = index
        if index < bytes.count, bytes[index] == 0x2D { // '-'
            index += 1
        }
        guard index < bytes.count else {
            throw ITFDecodingError.malformed("invalid JSON number")
        }
        if bytes[index] == 0x30 { // '0'
            index += 1
            if index < bytes.count, bytes[index] >= 0x30, bytes[index] <= 0x39 {
                throw ITFDecodingError.malformed("leading zero in JSON number")
            }
        } else if bytes[index] >= 0x31 && bytes[index] <= 0x39 {
            index += 1
            while index < bytes.count, bytes[index] >= 0x30, bytes[index] <= 0x39 {
                index += 1
            }
        } else {
            throw ITFDecodingError.malformed("invalid JSON number")
        }

        var isFloating = false
        if index < bytes.count, bytes[index] == 0x2E { // '.'
            isFloating = true
            index += 1
            guard index < bytes.count, bytes[index] >= 0x30, bytes[index] <= 0x39 else {
                throw ITFDecodingError.malformed("missing fraction digits in JSON number")
            }
            while index < bytes.count, bytes[index] >= 0x30, bytes[index] <= 0x39 {
                index += 1
            }
        }
        if index < bytes.count, bytes[index] == 0x65 || bytes[index] == 0x45 { // 'e' / 'E'
            isFloating = true
            index += 1
            if index < bytes.count, bytes[index] == 0x2B || bytes[index] == 0x2D {
                index += 1
            }
            guard index < bytes.count, bytes[index] >= 0x30, bytes[index] <= 0x39 else {
                throw ITFDecodingError.malformed("missing exponent digits in JSON number")
            }
            while index < bytes.count, bytes[index] >= 0x30, bytes[index] <= 0x39 {
                index += 1
            }
        }

        let slice = UnsafeBufferPointer(rebasing: bytes[start..<index])
        return (String(decoding: slice, as: UTF8.self), isFloating)
    }

    // MARK: - Helpers

    private mutating func enterNesting() throws {
        depth += 1
        guard depth <= Self.maxNestingDepth else {
            throw ITFDecodingError.malformed("maximum JSON nesting depth exceeded")
        }
    }

    @inline(__always)
    private mutating func skipWhitespace() {
        while index < bytes.count {
            switch bytes[index] {
            case 0x20, 0x09, 0x0A, 0x0D:
                index += 1
            default:
                return
            }
        }
    }

    @inline(__always)
    private func peek() -> UInt8? {
        index < bytes.count ? bytes[index] : nil
    }

    @inline(__always)
    private mutating func consumeIf(_ expected: UInt8) -> Bool {
        guard index < bytes.count, bytes[index] == expected else { return false }
        index += 1
        return true
    }

    private mutating func consumeNullIfPresent() throws -> Bool {
        guard peek() == 0x6E else { return false }
        try expectLiteral("null")
        return true
    }

    private mutating func expectByte(_ expected: UInt8, message: String) throws {
        skipWhitespace()
        guard consumeIf(expected) else {
            throw ITFDecodingError.malformed(message)
        }
    }

    private mutating func expectLiteral(_ literal: StaticString) throws {
        let count = literal.utf8CodeUnitCount
        guard index + count <= bytes.count else {
            throw ITFDecodingError.malformed("expected \"\(literal)\"")
        }
        let start = index
        let matched = literal.withUTF8Buffer { expected -> Bool in
            for offset in 0..<count where bytes[start + offset] != expected[offset] {
                return false
            }
            return true
        }
        guard matched else {
            throw ITFDecodingError.malformed("expected \"\(literal)\"")
        }
        index += count
    }

    private mutating func expectEndOfInput() throws {
        skipWhitespace()
        guard index == bytes.count else {
            throw ITFDecodingError.malformed("unexpected trailing JSON content")
        }
    }
}
