import Foundation

/// One state of a Quint `--mbt` trace, split into the action that produced it, the nondeterministic
/// picks that action made, and the model state variables.
///
/// `actionTaken` comes from `mbt::actionTaken` (empty when absent, as in witness traces). Each
/// `mbt::nondetPicks` entry is a Quint `Option`: `None` becomes a present key holding `nil`;
/// `Some(v)` becomes `v` (so `Some(None)` is the `None` variant value, not `nil`).
public struct QuintStep: Equatable, Sendable {
    public static let actionTakenVariable = "mbt::actionTaken"
    public static let nondetPicksVariable = "mbt::nondetPicks"

    public let index: Int
    public let actionTaken: String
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
                case .variant(tag: "None", value: _):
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
}

extension ITFTrace {
    /// The trace's states as replay steps, in order.
    public func steps() throws -> [QuintStep] {
        try states.enumerated().map { index, state in
            try QuintStep(index: index, itfState: state)
        }
    }
}
