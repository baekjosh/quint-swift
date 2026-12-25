import Foundation

/// An ITF trace: `{ "#meta"?, "params"?, "vars", "states", "loop"? }` (Apalache ADR-015).
///
/// `meta` is the top-level `#meta` object; a per-state `#meta` key is dropped. Every state must
/// define every declared variable, otherwise decoding throws `ITFDecodingError.missingVariable`.
public struct ITFTrace: Equatable, Decodable, Sendable {
    public let meta: [String: ITFValue]?
    public let vars: [String]
    public let states: [[String: ITFValue]]
    public let loop: Int?

    public init(
        meta: [String: ITFValue]?,
        vars: [String],
        states: [[String: ITFValue]],
        loop: Int?
    ) throws {
        try Self.requireEveryVariable(vars, in: states)
        self.meta = meta
        self.vars = vars
        self.states = states
        self.loop = loop
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: ITFCodingKey.self)
        let metaKey = ITFCodingKey(stringValue: "#meta")
        let varsKey = ITFCodingKey(stringValue: "vars")
        let statesKey = ITFCodingKey(stringValue: "states")
        let loopKey = ITFCodingKey(stringValue: "loop")

        let meta = try container.decodeIfPresent([String: ITFValue].self, forKey: metaKey)
        let vars = try container.decode([String].self, forKey: varsKey)
        var stateList = try container.nestedUnkeyedContainer(forKey: statesKey)
        var states: [[String: ITFValue]] = []
        if let count = stateList.count {
            states.reserveCapacity(count)
        }
        while !stateList.isAtEnd {
            let state = try stateList.nestedContainer(keyedBy: ITFCodingKey.self)
            var values: [String: ITFValue] = [:]
            values.reserveCapacity(state.allKeys.count)
            for key in state.allKeys where key.stringValue != "#meta" {
                values[key.stringValue] = try state.decode(ITFValue.self, forKey: key)
            }
            states.append(values)
        }
        let loop = try container.decodeIfPresent(Int.self, forKey: loopKey)
        try self.init(meta: meta, vars: vars, states: states, loop: loop)
    }

    private static func requireEveryVariable(
        _ vars: [String],
        in states: [[String: ITFValue]]
    ) throws {
        for (index, state) in states.enumerated() {
            if let missing = vars.first(where: { state[$0] == nil }) {
                throw ITFDecodingError.missingVariable(missing, stateIndex: index)
            }
        }
    }
}
