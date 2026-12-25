import Foundation

/// One value of an Informal Trace Format (ITF) trace, as specified by Apalache ADR-015.
///
/// Integers are `{"#bigint": "[-][0-9]+"}`; ADR-015 also allows plain JSON integers, which are
/// accepted only inside the exactly representable range `[-(2^53 - 1), 2^53 - 1]`. Lists are JSON
/// arrays, tuples/sets/maps use `#tup`/`#set`/`#map`, variants are `{"tag", "value"}` and every
/// other object is a record.
public enum ITFValue: Equatable, Decodable, Sendable {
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
        if let number = try? single.decode(Double.self) {
            throw ITFDecodingError.nonBigintNumber(String(number))
        }
        throw ITFDecodingError.malformed("unrecognized JSON value at \(Self.path(decoder.codingPath))")
    }

    private static func decodeObject(
        _ object: KeyedDecodingContainer<ITFCodingKey>
    ) throws -> ITFValue {
        let keys = object.allKeys
        if keys.contains(where: { $0.stringValue == "#unserializable" }) {
            throw ITFDecodingError.unserializable
        }
        if let reserved = keys.first(where: { $0.stringValue.hasPrefix("#") }) {
            guard keys.count == 1 else {
                throw ITFDecodingError.malformed(
                    "\(reserved.stringValue) object carries extra keys at \(path(object.codingPath))"
                )
            }
            switch reserved.stringValue {
            case "#bigint":
                return .int(try decodeBigint(object.decode(String.self, forKey: reserved)))
            case "#tup":
                var elements = try object.nestedUnkeyedContainer(forKey: reserved)
                return .tuple(try decodeElements(&elements))
            case "#set":
                var elements = try object.nestedUnkeyedContainer(forKey: reserved)
                return .set(try decodeElements(&elements))
            case "#map":
                var entries = try object.nestedUnkeyedContainer(forKey: reserved)
                return .map(try decodeMapEntries(&entries))
            default:
                throw ITFDecodingError.malformed(
                    "unknown ITF form \(reserved.stringValue) at \(path(object.codingPath))"
                )
            }
        }
        if keys.count == 2,
           let tagKey = keys.first(where: { $0.stringValue == "tag" }),
           let valueKey = keys.first(where: { $0.stringValue == "value" }),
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
        while !container.isAtEnd {
            var pair = try container.nestedUnkeyedContainer()
            let elements = try decodeElements(&pair)
            guard elements.count == 2 else {
                throw ITFDecodingError.malformed(
                    "#map entry has \(elements.count) elements at \(path(container.codingPath))"
                )
            }
            let key = elements[0]
            if entries.contains(where: { $0.key == key }) {
                throw ITFDecodingError.duplicateMapKey(key)
            }
            entries.append(ITFMapEntry(key: key, value: elements[1]))
        }
        return entries
    }

    private static func decodeBigint(_ literal: String) throws -> Int64 {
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
}

/// One `[key, value]` pair of an ITF `#map`. Keys are unique within a map.
public struct ITFMapEntry: Equatable, Sendable {
    public let key: ITFValue
    public let value: ITFValue

    public init(key: ITFValue, value: ITFValue) {
        self.key = key
        self.value = value
    }
}

/// Closed refusal vocabulary of the ITF decoder.
public enum ITFDecodingError: Error, Equatable, Sendable {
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
