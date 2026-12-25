import Foundation

/// Arbitrary JSON value carried inside an ITF trace's top-level `#meta` object (Apalache ADR-015).
public enum ITFMetaValue: Equatable, Hashable, Decodable, Sendable, CustomStringConvertible {
    case null
    case bool(Bool)
    case int(Int64)
    case double(Double)
    case string(String)
    case array([ITFMetaValue])
    case object([String: ITFMetaValue])

    public var boolValue: Bool? {
        guard case .bool(let value) = self else { return nil }
        return value
    }

    public var intValue: Int64? {
        guard case .int(let value) = self else { return nil }
        return value
    }

    public var doubleValue: Double? {
        switch self {
        case .double(let value):
            return value
        case .int(let value):
            return Double(value)
        default:
            return nil
        }
    }

    public var stringValue: String? {
        guard case .string(let value) = self else { return nil }
        return value
    }

    public var arrayValue: [ITFMetaValue]? {
        guard case .array(let value) = self else { return nil }
        return value
    }

    public var objectValue: [String: ITFMetaValue]? {
        guard case .object(let value) = self else { return nil }
        return value
    }

    public subscript(_ key: String) -> ITFMetaValue? {
        guard case .object(let fields) = self else { return nil }
        return fields[key]
    }

    public init(from decoder: any Decoder) throws {
        if let object = try? decoder.container(keyedBy: ITFCodingKey.self) {
            var fields: [String: ITFMetaValue] = [:]
            fields.reserveCapacity(object.allKeys.count)
            for key in object.allKeys {
                fields[key.stringValue] = try object.decode(ITFMetaValue.self, forKey: key)
            }
            self = .object(fields)
            return
        }
        if var array = try? decoder.unkeyedContainer() {
            var elements: [ITFMetaValue] = []
            if let count = array.count {
                elements.reserveCapacity(count)
            }
            while !array.isAtEnd {
                elements.append(try array.decode(ITFMetaValue.self))
            }
            self = .array(elements)
            return
        }
        let single = try decoder.singleValueContainer()
        if single.decodeNil() {
            self = .null
            return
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
            self = .int(integer)
            return
        }
        if let number = try? single.decode(Double.self) {
            self = .double(number)
            return
        }
        throw ITFDecodingError.malformed("unrecognized JSON value in #meta")
    }

    public var description: String {
        switch self {
        case .null:
            return "null"
        case .bool(let value):
            return value ? "true" : "false"
        case .int(let value):
            return String(value)
        case .double(let value):
            return String(value)
        case .string(let value):
            return String(reflecting: value)
        case .array(let elements):
            return "[\(elements.map(\.description).joined(separator: ", "))]"
        case .object(let fields):
            if fields.isEmpty { return "{}" }
            let pairs = fields.keys.sorted().map { key in
                "\(String(reflecting: key)): \(fields[key]!)"
            }
            return "{ \(pairs.joined(separator: ", ")) }"
        }
    }
}
