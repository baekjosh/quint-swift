import Foundation

/// Replays ITF fixtures through a `QuintDriver` (the Swift port of the Quint Connect runner).
public enum QuintReplay {
    /// Replays every fixture. Each trace stops at its first failure; a run that replays zero traces
    /// is itself a failure (no vacuous pass).
    ///
    /// Pass `reproduceCommand` to override the command printed in failure diagnostics; when omitted
    /// or `nil`, defaults to `QuintReplay.reproduceCommand(module:seed:)`.
    public static func run<D: QuintDriver>(
        _ driver: D.Type,
        fixtures: [ITFTraceFixture],
        reproduceCommand: ((String, UInt64?) -> String)? = nil
    ) -> QuintReplayReport {
        let formatReproduce = reproduceCommand ?? Self.reproduceCommand(module:seed:)
        var tracesReplayed = 0
        var stepsReplayed = 0
        var failures: [QuintReplayFailure] = []
        var seenFiles: Set<String> = []

        for fixture in fixtures {
            let isNamedFile = !fixture.file.isEmpty && fixture.file != ITFTraceFixture.inMemoryFileLabel
            if isNamedFile, !seenFiles.insert(fixture.file).inserted {
                failures.append(
                    QuintReplayFailure(
                        file: fixture.file,
                        seed: fixture.seed,
                        stateIndex: 0,
                        actionTaken: "",
                        expected: "unique fixture file names",
                        actual: "duplicate fixture entry \(fixture.file)",
                        reproduce: formatReproduce(D.module, fixture.seed)
                    )
                )
                continue
            }
            let outcome = replay(D.self, fixture: fixture, formatReproduce: formatReproduce)
            if outcome.started {
                tracesReplayed += 1
            }
            stepsReplayed += outcome.steps
            if let failure = outcome.failure {
                failures.append(failure)
            } else if outcome.started, outcome.steps == 0 {
                failures.append(
                    QuintReplayFailure(
                        file: fixture.file,
                        seed: fixture.seed,
                        stateIndex: 0,
                        actionTaken: "",
                        expected: "at least one replayed transition",
                        actual: "zero transitions replayed",
                        reproduce: formatReproduce(D.module, fixture.seed)
                    )
                )
            }
        }

        if tracesReplayed == 0, failures.isEmpty {
            failures.append(
                QuintReplayFailure(
                    file: "",
                    seed: nil,
                    stateIndex: 0,
                    actionTaken: "",
                    expected: "at least one replayed trace",
                    actual: "zero traces replayed from \(fixtures.count) fixture(s)",
                    reproduce: formatReproduce(D.module, nil)
                )
            )
        }
        return QuintReplayReport(
            tracesReplayed: tracesReplayed,
            stepsReplayed: stepsReplayed,
            failures: failures
        )
    }

    /// Default Quint CLI command that regenerates the trace for `module` and `seed`.
    public static func reproduceCommand(module: String, seed: UInt64?) -> String {
        if let seed {
            return "quint run --mbt --seed \(seed) \(module).qnt"
        }
        return "quint run --mbt \(module).qnt"
    }

    private static func replay<D: QuintDriver>(
        _: D.Type,
        fixture: ITFTraceFixture,
        formatReproduce: (String, UInt64?) -> String
    ) -> (started: Bool, steps: Int, failure: QuintReplayFailure?) {
        func failure(_ index: Int, _ action: String, expected: String, actual: String) -> QuintReplayFailure {
            QuintReplayFailure(
                file: fixture.file,
                seed: fixture.seed,
                stateIndex: index,
                actionTaken: action,
                expected: expected,
                actual: actual,
                reproduce: formatReproduce(D.module, fixture.seed)
            )
        }

        let steps: [QuintStep]
        do {
            steps = try fixture.trace.steps()
        } catch {
            return (false, 0, failure(0, "", expected: "decodable mbt steps", actual: "\(error)"))
        }
        guard let initial = steps.first else {
            return (false, 0, failure(0, "", expected: "at least one state", actual: "empty trace"))
        }

        var driver: D
        do {
            driver = try D(initial: initial)
            if let mismatch = try compare(driver, with: initial) {
                return (true, 0, failure(0, initial.actionTaken, expected: mismatch.expected, actual: mismatch.actual))
            }
        } catch {
            return (true, 0, failure(0, initial.actionTaken, expected: "driver accepts the initial state", actual: "\(error)"))
        }

        var applied = 0
        for step in steps.dropFirst() {
            if step.actionTaken.isEmpty, !D.supportsStateDiffInference {
                let refusal = QuintDriverError.anonymousAction(step.index)
                return (true, applied, failure(step.index, "", expected: "a named action", actual: "\(refusal)"))
            }
            do {
                try driver.apply(step)
                if let mismatch = try compare(driver, with: step) {
                    return (true, applied, failure(step.index, step.actionTaken, expected: mismatch.expected, actual: mismatch.actual))
                }
            } catch {
                return (true, applied, failure(step.index, step.actionTaken, expected: "driver applies the step", actual: "\(error)"))
            }
            applied += 1
        }
        return (true, applied, nil)
    }

    private static func compare<D: QuintDriver>(
        _ driver: D,
        with step: QuintStep
    ) throws -> (expected: String, actual: String)? {
        let expected = try D.projection(of: step)
        let actual = driver.projection()
        guard expected != actual else { return nil }
        return (String(describing: expected), String(describing: actual))
    }
}

/// Summary of one `QuintReplay.run(_:fixtures:reproduceCommand:)` execution.
public struct QuintReplayReport: Equatable, Sendable {
    /// Number of traces whose initial state was decoded and passed to the driver.
    public let tracesReplayed: Int
    /// Total number of post-initial transitions applied and verified across all traces.
    public let stepsReplayed: Int
    /// First failure encountered per failing trace (or a single anti-vacuity failure).
    public let failures: [QuintReplayFailure]

    public init(tracesReplayed: Int, stepsReplayed: Int, failures: [QuintReplayFailure]) {
        self.tracesReplayed = tracesReplayed
        self.stepsReplayed = stepsReplayed
        self.failures = failures
    }

    /// True only when at least one trace was replayed, each trace replayed at least one
    /// transition, and nothing failed.
    public var passed: Bool { tracesReplayed > 0 && stepsReplayed >= tracesReplayed && failures.isEmpty }

    /// Human-readable report suitable for XCTest and Swift Testing failure diagnostics.
    public var summary: String {
        let header = "\(tracesReplayed) trace(s), \(stepsReplayed) step(s) replayed, \(failures.count) failure(s)"
        return ([header] + failures.map(\.description)).joined(separator: "\n\n")
    }
}

/// One trace-replay failure with its exact state index, action name, projection diff, and
/// reproduction command.
public struct QuintReplayFailure: Equatable, Sendable, CustomStringConvertible {
    /// Fixture file name or label (empty when zero traces were supplied).
    public let file: String
    /// RNG seed associated with the failing fixture, if known.
    public let seed: UInt64?
    /// Zero-based state index at which replay stopped.
    public let stateIndex: Int
    /// Value of `mbt::actionTaken` at `stateIndex` (empty if anonymous).
    public let actionTaken: String
    /// Expected model projection or invariant description.
    public let expected: String
    /// Actual driver projection or refusal error description.
    public let actual: String
    /// Command that reproduces the failing trace.
    public let reproduce: String

    public init(
        file: String,
        seed: UInt64?,
        stateIndex: Int,
        actionTaken: String,
        expected: String,
        actual: String,
        reproduce: String
    ) {
        self.file = file
        self.seed = seed
        self.stateIndex = stateIndex
        self.actionTaken = actionTaken
        self.expected = expected
        self.actual = actual
        self.reproduce = reproduce
    }

    public var description: String {
        let seedText = seed.map { "\($0)" } ?? "none"
        let actionText = actionTaken.isEmpty ? "<anonymous>" : actionTaken
        return """
        \(file.isEmpty ? "<no trace>" : file) seed \(seedText) state \(stateIndex) action \(actionText)
        - expected: \(expected)
        + actual:   \(actual)
        Reproduce this error with `\(reproduce)`
        """
    }
}
