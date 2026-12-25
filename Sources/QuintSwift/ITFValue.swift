import Foundation

/// One value of an Informal Trace Format (ITF) trace, as specified by Apalache ADR-015.
///
/// Integers are `{"#bigint": "[-][0-9]+"}`; ADR-015 also allows plain JSON integers, which are
/// accepted only inside the exactly representable range `[-(2^53 - 1), 2^53 - 1]`. Lists are JSON
/// arrays, tuples/sets/maps use `#tup`/`#set`/`#map`, variants are `{"tag", "value"}` and every
/// other object is a record.
public enum ITFValue: Equatable, Hashable, Decodable, Sendable, CustomStringConvertible {
    case bool(Bool)
    case int(Int64)
    case string(String)
    case list([ITFValue])
    case tuple([ITFValue])
    case set([ITFValue])
    case map([ITFMapEntry])
    case record([String: ITFValue])
    indirect case variant(tag: String, value: ITFValue)

    /// Largest magnitude a plain JSON number may carry and still be an exact integer (`2^53 - 1`).
    public static let maximumPlainIntegerMagnitude: Int64 = 9_007_199_254_740_991

    /// Decodes a single ITF value directly from UTF-8 JSON `data` without exception-driven probing.
    public static func decode(from data: Data) throws -> ITFValue {
        try ITFJSONParser.decodeValue(from: data)
    }

    // MARK: - Typed accessors

    public var boolValue: Bool? {
        guard case .bool(let value) = self else { return nil }
        return value
    }

    public var intValue: Int64? {
        guard case .int(let value) = self else { return nil }
        return value
    }

    public var stringValue: String? {
        guard case .string(let value) = self else { return nil }
        return value
    }

    public var listValue: [ITFValue]? {
        guard case .list(let value) = self else { return nil }
        return value
    }

    public var tupleValue: [ITFValue]? {
        guard case .tuple(let value) = self else { return nil }
        return value
    }

    public var setValue: [ITFValue]? {
        guard case .set(let value) = self else { return nil }
        return value
    }

    public var mapValue: [ITFMapEntry]? {
        guard case .map(let value) = self else { return nil }
        return value
    }

    public var recordValue: [String: ITFValue]? {
        guard case .record(let value) = self else { return nil }
        return value
    }

    public var variantValue: (tag: String, value: ITFValue)? {
        guard case .variant(let tag, let value) = self else { return nil }
        return (tag, value)
    }

    /// Returns the field value for `key` when this value is a `.record`, otherwise `nil`.
    public subscript(_ key: String) -> ITFValue? {
        guard case .record(let fields) = self else { return nil }
        return fields[key]
    }

    // MARK: - Decodable

    public init(from decoder: any Decoder) throws {
        // Objects dominate ITF traces (records, bigints, sets, maps), so probe them first.
        if let object = try? decoder.container(keyedBy: ITFCodingKey.self) {
            self = try Self.decodeObject(object)
            return
        }
        if var array = try? decoder.unkeyedContainer() {
            self = .list(try Self.decodeElements(&array))
            return
        }
        let single = try decoder.singleValueContainer()
        if single.decodeNil() {
            throw ITFDecodingError.malformed("null is not an ITF value")
        }
        if let string = try? single.decode(String.self) {
            self = .string(string)
            return
        }
        if let bool = try? single.decode(Bool.self) {
            self = .bool(bool)
            return
        }
        if let integer = try? single.decode(Int64.self) {
            guard integer >= -Self.maximumPlainIntegerMagnitude,
                  integer <= Self.maximumPlainIntegerMagnitude
            else {
                throw ITFDecodingError.nonBigintNumber(String(integer))
            }
            self = .int(integer)
            return
        }
        do {
            let number = try single.decode(Double.self)
            throw ITFDecodingError.nonBigintNumber(String(number))
        } catch let error as ITFDecodingError {
            throw error
        } catch {
            throw ITFDecodingError.nonBigintNumber(String(describing: error))
        }
    }

    private static func decodeObject(
        _ object: KeyedDecodingContainer<ITFCodingKey>
    ) throws -> ITFValue {
        let keys = object.allKeys
        var reserved: ITFCodingKey?
        var tagKey: ITFCodingKey?
        var valueKey: ITFCodingKey?

        for key in keys {
            let name = key.stringValue
            if name == "#unserializable" {
                throw ITFDecodingError.unserializable
            }
            if reserved == nil, name.hasPrefix("#") {
                reserved = key
            } else if name == "tag" {
                tagKey = key
            } else if name == "value" {
                valueKey = key
            }
        }

        if let reserved {
            guard keys.count == 1 else {
                throw ITFDecodingError.malformed(
                    "\(reserved.stringValue) object carries extra keys at \(path(object.codingPath))"
                )
            }
            switch reserved.stringValue {
            case "#bigint":
                let literal: String
                do {
                    literal = try object.decode(String.self, forKey: reserved)
                } catch {
                    throw ITFDecodingError.malformed(
                        "#bigint value must be a string at \(path(object.codingPath))"
                    )
                }
                return .int(try decodeBigint(literal))
            case "#tup":
                var elements = try nestedArray(in: object, forKey: reserved)
                return .tuple(try decodeElements(&elements))
            case "#set":
                var elements = try nestedArray(in: object, forKey: reserved)
                return .set(try decodeElements(&elements))
            case "#map":
                var entries = try nestedArray(in: object, forKey: reserved)
                return .map(try decodeMapEntries(&entries))
            default:
                throw ITFDecodingError.malformed(
                    "unknown ITF form \(reserved.stringValue) at \(path(object.codingPath))"
                )
            }
        }

        if keys.count == 2,
           let tagKey,
           let valueKey,
           let tag = try? object.decode(String.self, forKey: tagKey) {
            return .variant(tag: tag, value: try object.decode(ITFValue.self, forKey: valueKey))
        }
        var fields: [String: ITFValue] = [:]
        fields.reserveCapacity(keys.count)
        for key in keys {
            fields[key.stringValue] = try object.decode(ITFValue.self, forKey: key)
        }
        return .record(fields)
    }

    private static func nestedArray(
        in object: KeyedDecodingContainer<ITFCodingKey>,
        forKey key: ITFCodingKey
    ) throws -> any UnkeyedDecodingContainer {
        do {
            return try object.nestedUnkeyedContainer(forKey: key)
        } catch {
            throw ITFDecodingError.malformed(
                "\(key.stringValue) value must be an array at \(path(object.codingPath))"
            )
        }
    }

    private static func decodeElements(_ container: inout any UnkeyedDecodingContainer) throws -> [ITFValue] {
        var elements: [ITFValue] = []
        if let count = container.count {
            elements.reserveCapacity(count)
        }
        while !container.isAtEnd {
            elements.append(try container.decode(ITFValue.self))
        }
        return elements
    }

    private static func decodeMapEntries(
        _ container: inout any UnkeyedDecodingContainer
    ) throws -> [ITFMapEntry] {
        var entries: [ITFMapEntry] = []
        var seenKeys: Set<ITFValue> = []
        if let count = container.count {
            entries.reserveCapacity(count)
            seenKeys.reserveCapacity(count)
        }
        while !container.isAtEnd {
            var pair: any UnkeyedDecodingContainer
            do {
                pair = try container.nestedUnkeyedContainer()
            } catch {
                throw ITFDecodingError.malformed(
                    "#map entry must be a 2-element array at \(path(container.codingPath))"
                )
            }
            let elements = try decodeElements(&pair)
            guard elements.count == 2 else {
                throw ITFDecodingError.malformed(
                    "#map entry has \(elements.count) elements at \(path(container.codingPath))"
                )
            }
            let key = elements[0]
            guard seenKeys.insert(key).inserted else {
                throw ITFDecodingError.duplicateMapKey(key)
            }
            entries.append(ITFMapEntry(key: key, value: elements[1]))
        }
        return entries
    }

    static func decodeBigint(_ literal: String) throws -> Int64 {
        let digits = literal.hasPrefix("-") ? literal.dropFirst() : Substring(literal)
        guard !digits.isEmpty, digits.utf8.allSatisfy({ $0 >= 0x30 && $0 <= 0x39 }) else {
            throw ITFDecodingError.malformed("#bigint \"\(literal)\" is not [-][0-9]+")
        }
        guard let value = Int64(literal) else {
            throw ITFDecodingError.integerOutOfRange(literal)
        }
        return value
    }

    private static func path(_ codingPath: [any CodingKey]) -> String {
        codingPath.isEmpty ? "<root>" : codingPath.map(\.stringValue).joined(separator: ".")
    }

    // MARK: - CustomStringConvertible

    public var description: String {
        switch self {
        case .bool(let value):
            return value ? "true" : "false"
        case .int(let value):
            return String(value)
        case .string(let value):
            return String(reflecting: value)
        case .list(let elements):
            return "[\(elements.map(\.description).joined(separator: ", "))]"
        case .tuple(let elements):
            return "(\(elements.map(\.description).joined(separator: ", ")))"
        case .set(let elements):
            return "Set(\(elements.map(\.description).joined(separator: ", ")))"
        case .map(let entries):
            return "Map(\(entries.map(\.description).joined(separator: ", ")))"
        case .record(let fields):
            if fields.isEmpty { return "{}" }
            let pairs = fields.keys.sorted().map { "\($0): \(fields[$0]!)" }
            return "{ \(pairs.joined(separator: ", ")) }"
        case .variant(let tag, let value):
            if value == .tuple([]) {
                return tag
            }
            return "\(tag)(\(value))"
        }
    }
}

/// One `[key, value]` pair of an ITF `#map`. Keys are unique within a map.
public struct ITFMapEntry: Equatable, Hashable, Sendable, CustomStringConvertible {
    public let key: ITFValue
    public let value: ITFValue

    public init(key: ITFValue, value: ITFValue) {
        self.key = key
        self.value = value
    }

    public var description: String {
        "\(key) -> \(value)"
    }
}

/// Closed refusal vocabulary of the ITF decoder.
public enum ITFDecodingError: Error, Equatable, Sendable, CustomStringConvertible, LocalizedError {
    /// A `#bigint` literal that does not fit in `Int64`.
    case integerOutOfRange(String)
    /// A plain JSON number that is fractional or outside `[-(2^53 - 1), 2^53 - 1]`.
    case nonBigintNumber(String)
    /// `{"#unserializable": ...}`: the model emitted a value ITF cannot carry.
    case unserializable
    /// A `#map` listing the same key twice.
    case duplicateMapKey(ITFValue)
    /// A state that does not define one of the trace's declared `vars`.
    case missingVariable(String, stateIndex: Int)
    /// Any other shape outside ADR-015 (`null`, unknown `#` form, malformed map entry or bigint).
    case malformed(String)

    public var description: String {
        switch self {
        case .integerOutOfRange(let literal):
            return "#bigint \"\(literal)\" does not fit in Int64"
        case .nonBigintNumber(let literal):
            return "plain JSON number \(literal) must be an exact integer in [-(2^53 - 1), 2^53 - 1]"
        case .unserializable:
            return "encountered #unserializable ITF value"
        case .duplicateMapKey(let key):
            return "duplicate #map key: \(key)"
        case .missingVariable(let name, let stateIndex):
            return "state \(stateIndex) is missing declared variable \"\(name)\""
        case .malformed(let detail):
            return "malformed ITF: \(detail)"
        }
    }

    public var errorDescription: String? { description }
}

struct ITFCodingKey: CodingKey {
    let stringValue: String
    let intValue: Int?

    init(stringValue: String) {
        self.stringValue = stringValue
        self.intValue = nil
    }

    init?(intValue: Int) {
        self.stringValue = String(intValue)
        self.intValue = intValue
    }
}
