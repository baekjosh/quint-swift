import Foundation

/// One state of a Quint `--mbt` trace, split into the action that produced it, the nondeterministic
/// picks that action made, and the model state variables.
///
/// `actionTaken` comes from `mbt::actionTaken` (empty when absent, as in witness traces). Each
/// `mbt::nondetPicks` entry is a Quint `Option`: `None` (with unit payload `{"#tup": []}`) becomes
/// a present key holding `nil`; `Some(v)` becomes `v` (so `Some(None)` is the `None` variant value,
/// not `nil`).
public struct QuintStep: Equatable, Sendable {
    public static let actionTakenVariable = "mbt::actionTaken"
    public static let nondetPicksVariable = "mbt::nondetPicks"

    /// Zero-based position of this state within the trace.
    public let index: Int
    /// Name of the Quint action that produced this state, or empty for anonymous/witness states.
    public let actionTaken: String
    /// Nondeterministic picks declared by the Quint spec (`nil` value means `None`, absent key means
    /// undeclared).
    public let nondetPicks: [String: ITFValue?]
    /// Model state variables; the `mbt::` bookkeeping variables are exposed as fields instead.
    public let state: [String: ITFValue]

    public init(
        index: Int,
        actionTaken: String,
        nondetPicks: [String: ITFValue?],
        state: [String: ITFValue]
    ) {
        self.index = index
        self.actionTaken = actionTaken
        self.nondetPicks = nondetPicks
        self.state = state
    }

    /// Builds the step for state `index` of an ITF trace.
    public init(index: Int, itfState: [String: ITFValue]) throws {
        var state = itfState
        let actionValue = state.removeValue(forKey: Self.actionTakenVariable)
        let picksValue = state.removeValue(forKey: Self.nondetPicksVariable)

        let actionTaken: String
        switch actionValue {
        case nil:
            actionTaken = ""
        case .string(let name)?:
            actionTaken = name
        case let other?:
            throw ITFDecodingError.malformed(
                "\(Self.actionTakenVariable) at state \(index) is not a string: \(other)"
            )
        }

        var nondetPicks: [String: ITFValue?] = [:]
        switch picksValue {
        case nil:
            break
        case .record(let picks)?:
            nondetPicks.reserveCapacity(picks.count)
            for (name, pick) in picks {
                switch pick {
                case .variant(tag: "Some", value: let value):
                    nondetPicks[name] = .some(value)
                case .variant(tag: "None", value: .tuple([])):
                    nondetPicks[name] = .some(nil)
                default:
                    throw ITFDecodingError.malformed(
                        "\(Self.nondetPicksVariable).\(name) at state \(index) is not an Option: \(pick)"
                    )
                }
            }
        case let other?:
            throw ITFDecodingError.malformed(
                "\(Self.nondetPicksVariable) at state \(index) is not a record: \(other)"
            )
        }

        self.init(index: index, actionTaken: actionTaken, nondetPicks: nondetPicks, state: state)
    }

    // MARK: - Typed state variable helpers

    /// Returns the raw `ITFValue` of state variable `name`, or throws `QuintDriverError.missingVariable`.
    public func requireValue(_ name: String) throws -> ITFValue {
        guard let value = state[name] else {
            throw QuintDriverError.missingVariable(name)
        }
        return value
    }

    /// Returns state variable `name` as an `Int64`, throwing `missingVariable` or `unmappedValue`.
    public func requireInt(_ name: String) throws -> Int64 {
        let value = try requireValue(name)
        guard case .int(let intValue) = value else {
            throw QuintDriverError.unmappedValue(name, value)
        }
        return intValue
    }

    /// Returns state variable `name` as a `Bool`, throwing `missingVariable` or `unmappedValue`.
    public func requireBool(_ name: String) throws -> Bool {
        let value = try requireValue(name)
        guard case .bool(let boolValue) = value else {
            throw QuintDriverError.unmappedValue(name, value)
        }
        return boolValue
    }

    /// Returns state variable `name` as a `String`, throwing `missingVariable` or `unmappedValue`.
    public func requireString(_ name: String) throws -> String {
        let value = try requireValue(name)
        guard case .string(let stringValue) = value else {
            throw QuintDriverError.unmappedValue(name, value)
        }
        return stringValue
    }

    // MARK: - Typed nondet pick helpers

    /// Returns the picked value for `name` (`nil` when Quint recorded `None`), or throws
    /// `QuintDriverError.missingPick` if `name` is not declared in `mbt::nondetPicks`.
    public func optionalPick(_ name: String) throws -> ITFValue? {
        guard let pick = nondetPicks[name] else {
            throw QuintDriverError.missingPick(name)
        }
        return pick
    }

    /// Returns the `Some(value)` picked for `name`, or throws `QuintDriverError.missingPick` if
    /// `name` is absent or `None`.
    public func requirePick(_ name: String) throws -> ITFValue {
        guard let value = try optionalPick(name) else {
            throw QuintDriverError.missingPick(name)
        }
        return value
    }

    /// Returns the `Some(int)` picked for `name`, throwing `missingPick` or `unmappedValue`.
    public func requireIntPick(_ name: String) throws -> Int64 {
        let value = try requirePick(name)
        guard case .int(let intValue) = value else {
            throw QuintDriverError.unmappedValue(name, value)
        }
        return intValue
    }

    /// Returns the `Some(bool)` picked for `name`, throwing `missingPick` or `unmappedValue`.
    public func requireBoolPick(_ name: String) throws -> Bool {
        let value = try requirePick(name)
        guard case .bool(let boolValue) = value else {
            throw QuintDriverError.unmappedValue(name, value)
        }
        return boolValue
    }

    /// Returns the `Some(string)` picked for `name`, throwing `missingPick` or `unmappedValue`.
    public func requireStringPick(_ name: String) throws -> String {
        let value = try requirePick(name)
        guard case .string(let stringValue) = value else {
            throw QuintDriverError.unmappedValue(name, value)
        }
        return stringValue
    }
}

extension ITFTrace {
    /// The trace's states as replay steps, in order.
    public func steps() throws -> [QuintStep] {
        try states.enumerated().map { index, state in
            try QuintStep(index: index, itfState: state)
        }
    }
}
