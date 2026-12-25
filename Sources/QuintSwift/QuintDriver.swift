import Foundation

/// Binds one Quint module's MBT slice to the Swift implementation under test.
///
/// `QuintReplay.run` builds the driver from a trace's first state, applies every later step, and
/// after each step compares `projection()` (what Swift computed) with `projection(of:)` (what the
/// model says the state is). Drivers report closed `QuintDriverError`s for steps they cannot map.
public protocol QuintDriver {
    associatedtype Projection: Equatable

    /// Quint module name (for example, `"BankAccount"` for `BankAccount.qnt`).
    static var module: String { get }
    /// MBT slice or scenario name used when organizing manifest-backed trace fixtures.
    /// Defaults to `"default"`.
    static var slice: String { get }
    /// Whether the driver can replay steps without `mbt::actionTaken` (witness traces) by
    /// inferring the event from the state diff. Defaults to `false`.
    static var supportsStateDiffInference: Bool { get }

    init(initial: QuintStep) throws
    mutating func apply(_ step: QuintStep) throws
    func projection() -> Projection
    static func projection(of step: QuintStep) throws -> Projection
}

extension QuintDriver {
    public static var slice: String { "default" }
    public static var supportsStateDiffInference: Bool { false }
}

/// Closed refusal vocabulary for drivers and the replay loop.
public enum QuintDriverError: Error, Equatable, Sendable, CustomStringConvertible, LocalizedError {
    /// `mbt::actionTaken` names an action the driver does not map.
    case unknownAction(String)
    /// The step at this state index has no action name and the driver cannot infer one.
    case anonymousAction(Int)
    /// A required model state variable is absent from the step.
    case missingVariable(String)
    /// A required nondeterministic pick is absent or `None` for the step.
    case missingPick(String)
    /// A state variable (or nondet pick) holds a value the driver cannot map.
    case unmappedValue(String, ITFValue)

    public var description: String {
        switch self {
        case .unknownAction(let name):
            return "unknown action \"\(name)\""
        case .anonymousAction(let stateIndex):
            return "anonymous action at state \(stateIndex) (driver does not enable state-diff inference)"
        case .missingVariable(let name):
            return "missing state variable \"\(name)\""
        case .missingPick(let name):
            return "missing nondet pick \"\(name)\""
        case .unmappedValue(let name, let value):
            return "unmapped value for \"\(name)\": \(value)"
        }
    }

    public var errorDescription: String? { description }
}
