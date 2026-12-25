import Foundation

/// An ITF trace: `{ "#meta"?, "params"?, "vars", "states", "loop"? }` (Apalache ADR-015).
///
/// `meta` is the top-level `#meta` object (arbitrary JSON); per-state `#meta` keys are dropped.
/// Every state must define every declared variable, otherwise decoding throws
/// `ITFDecodingError.missingVariable`. When `loop` is present, it must be a valid state index
/// (`0 <= loop < states.count`).
public struct ITFTrace: Equatable, Decodable, Sendable {
    /// Optional top-level `#meta` JSON object.
    public let meta: [String: ITFMetaValue]?
    /// Optional declared constant parameter names (`params`).
    public let params: [String]?
    /// State variable names declared by the trace.
    public let vars: [String]
    /// Sequence of model states, each mapping variable names to decoded `ITFValue`s.
    public let states: [[String: ITFValue]]
    /// Optional lasso loop target state index (`0 <= loop < states.count`).
    public let loop: Int?

    /// Decodes an ITF trace directly from UTF-8 JSON `data` using the fast non-throwing parser.
    public static func decode(from data: Data) throws -> ITFTrace {
        try ITFJSONParser.decodeTrace(from: data)
    }

    public init(
        meta: [String: ITFMetaValue]? = nil,
        params: [String]? = nil,
        vars: [String],
        states: [[String: ITFValue]],
        loop: Int? = nil
    ) throws {
        try Self.requireEveryVariable(vars, in: states)
        if let loop {
            guard loop >= 0, loop < states.count else {
                throw ITFDecodingError.malformed(
                    "loop index \(loop) is out of bounds for \(states.count) state(s)"
                )
            }
        }
        self.meta = meta
        self.params = params
        self.vars = vars
        self.states = states
        self.loop = loop
    }

    public init(from decoder: any Decoder) throws {
        let container: KeyedDecodingContainer<ITFCodingKey>
        do {
            container = try decoder.container(keyedBy: ITFCodingKey.self)
        } catch {
            throw ITFDecodingError.malformed("ITF trace root must be a JSON object")
        }
        let metaKey = ITFCodingKey(stringValue: "#meta")
        let paramsKey = ITFCodingKey(stringValue: "params")
        let varsKey = ITFCodingKey(stringValue: "vars")
        let statesKey = ITFCodingKey(stringValue: "states")
        let loopKey = ITFCodingKey(stringValue: "loop")

        let meta: [String: ITFMetaValue]?
        do {
            meta = try container.decodeIfPresent([String: ITFMetaValue].self, forKey: metaKey)
        } catch let error as ITFDecodingError {
            throw error
        } catch {
            throw ITFDecodingError.malformed("#meta must be a JSON object")
        }

        let params: [String]?
        do {
            params = try container.decodeIfPresent([String].self, forKey: paramsKey)
        } catch {
            throw ITFDecodingError.malformed("params must be an array of strings")
        }

        let vars: [String]
        do {
            vars = try container.decode([String].self, forKey: varsKey)
        } catch {
            throw ITFDecodingError.malformed("vars must be an array of strings")
        }

        var stateList: any UnkeyedDecodingContainer
        do {
            stateList = try container.nestedUnkeyedContainer(forKey: statesKey)
        } catch {
            throw ITFDecodingError.malformed("states must be an array of state objects")
        }

        var states: [[String: ITFValue]] = []
        if let count = stateList.count {
            states.reserveCapacity(count)
        }
        while !stateList.isAtEnd {
            let state: KeyedDecodingContainer<ITFCodingKey>
            do {
                state = try stateList.nestedContainer(keyedBy: ITFCodingKey.self)
            } catch {
                throw ITFDecodingError.malformed("each entry in states must be a JSON object")
            }
            var values: [String: ITFValue] = [:]
            values.reserveCapacity(state.allKeys.count)
            for key in state.allKeys where key.stringValue != "#meta" {
                values[key.stringValue] = try state.decode(ITFValue.self, forKey: key)
            }
            states.append(values)
        }

        let loop: Int?
        do {
            loop = try container.decodeIfPresent(Int.self, forKey: loopKey)
        } catch {
            throw ITFDecodingError.malformed("loop must be an integer")
        }

        try self.init(meta: meta, params: params, vars: vars, states: states, loop: loop)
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
