import Foundation
import XCTest
@testable import QuintSwift

/// Verifies Apalache ADR-015 ITF decoding, SHA-256 manifest loading, and `QuintReplay` invariants.
/// Fixtures are read from the repository working tree via `#filePath`.
final class ITFDecodingTests: XCTestCase {
    private static let fixtureExportRoot = "Tests/QuintSwiftTests/Fixtures"

    // MARK: - Decoding

    func testDecodesEveryADR015Form() throws {
        let trace = try decodeFixture("kit-adr015-example.itf.json")

        XCTAssertEqual(trace.meta?["format"], .string("ITF"))
        XCTAssertEqual(trace.meta?["source"], .string("Kit.qnt"))
        XCTAssertEqual(trace.meta?["timestamp"], .int(1_730_851_200_000))
        XCTAssertEqual(trace.loop, 1)
        XCTAssertEqual(trace.states.count, 2)
        XCTAssertEqual(trace.vars.count, 17)

        let first = try XCTUnwrap(trace.states.first)
        XCTAssertEqual(Set(first.keys), Set(trace.vars), "per-state #meta must be dropped")
        XCTAssertEqual(first["flag"], .bool(true))
        XCTAssertEqual(first["small"], .int(42))
        XCTAssertEqual(first["negative"], .int(-17))
        XCTAssertEqual(first["minimum"], .int(Int64.min))
        XCTAssertEqual(first["maximum"], .int(Int64.max))
        XCTAssertEqual(first["plain"], .int(9_007_199_254_740_991))
        XCTAssertEqual(first["negativePlain"], .int(-9_007_199_254_740_991))
        XCTAssertEqual(first["name"], .string("sample"))
        XCTAssertEqual(first["items"], .list([.int(1), .int(2)]))
        XCTAssertEqual(first["pair"], .tuple([.int(1), .string("one")]))
        XCTAssertEqual(first["members"], .set([.string("a"), .string("b")]))
        XCTAssertEqual(first["emptySet"], .set([]))
        XCTAssertEqual(
            first["table"],
            .map([
                ITFMapEntry(key: .string("a"), value: .int(1)),
                ITFMapEntry(key: .string("b"), value: .int(2)),
            ])
        )
        XCTAssertEqual(first["emptyMap"], .map([]))
        XCTAssertEqual(first["record"], .record(["count": .int(3), "label": .string("x")]))
        XCTAssertEqual(
            first["choice"],
            .variant(tag: "Active", value: .record(["remaining": .int(60), "issuer": .string("user")]))
        )
        XCTAssertEqual(
            first["nested"],
            .variant(tag: "Some", value: .variant(tag: "Paused", value: .tuple([])))
        )

        let second = try XCTUnwrap(trace.states.last)
        XCTAssertEqual(Set(second.keys), Set(trace.vars))
        XCTAssertEqual(second["flag"], .bool(false))
        XCTAssertEqual(second["plain"], .int(0))
        XCTAssertEqual(second["negativePlain"], .int(-1))
        XCTAssertEqual(second["items"], .list([]))
        XCTAssertEqual(second["choice"], .variant(tag: "Idle", value: .tuple([])))
        XCTAssertEqual(second["nested"], .variant(tag: "None", value: .tuple([])))
    }

    func testRefusesNonIntegerOrOutOfRangePlainNumber() throws {
        XCTAssertEqual(
            try decodeValues("[9007199254740991, -9007199254740991, 0, 7]"),
            [.int(9_007_199_254_740_991), .int(-9_007_199_254_740_991), .int(0), .int(7)]
        )
        for literal in ["9007199254740992", "-9007199254740992", "1.5", "1e300", "18446744073709551616"] {
            XCTAssertThrowsError(try decodeValues("[\(literal)]"), "plain number \(literal)") { error in
                guard case .nonBigintNumber(_)? = error as? ITFDecodingError else {
                    return XCTFail("plain number \(literal) must throw nonBigintNumber, got \(error)")
                }
            }
        }
        XCTAssertThrowsError(try decodeFixture("kit-plain-number-out-of-range.itf.json")) { error in
            guard case .nonBigintNumber(_)? = error as? ITFDecodingError else {
                return XCTFail("expected nonBigintNumber, got \(error)")
            }
        }
    }

    func testBigintOverflowThrows() throws {
        XCTAssertEqual(
            try decodeValues(
                ##"[{"#bigint":"-9223372036854775808"},{"#bigint":"9223372036854775807"},{"#bigint":"-5"}]"##
            ),
            [.int(Int64.min), .int(Int64.max), .int(-5)]
        )
        assertDecodingError(
            try decodeFixture("kit-bigint-overflow.itf.json"),
            .integerOutOfRange("9223372036854775808")
        )
        assertDecodingError(
            try decodeValues(##"[{"#bigint":"-9223372036854775809"}]"##),
            .integerOutOfRange("-9223372036854775809")
        )
    }

    func testRefusesMalformedForms() {
        for json in [
            "[null]",
            ##"[{"#unknown":1}]"##,
            ##"[{"#bigint":"1","extra":2}]"##,
            ##"[{"#bigint":"+5"}]"##,
            ##"[{"#bigint":""}]"##,
            ##"[{"#bigint":"12a"}]"##,
            ##"[{"#map":[["onlyKey"]]}]"##,
        ] {
            XCTAssertThrowsError(try decodeValues(json), "expected malformed for \(json)") { error in
                guard case .malformed(_)? = error as? ITFDecodingError else {
                    return XCTFail("expected malformed for \(json), got \(error)")
                }
            }
        }
    }

    func testDuplicateMapKeyThrows() throws {
        assertDecodingError(try decodeFixture("kit-duplicate-map-key.itf.json"), .duplicateMapKey(.int(1)))
        assertDecodingError(
            try decodeValues(##"[{"#map":[[{"k":"a"},1],[{"k":"a"},2]]}]"##),
            .duplicateMapKey(.record(["k": .string("a")]))
        )
        XCTAssertEqual(
            try decodeValues(##"[{"#map":[[{"#bigint":"1"},"a"],["1","b"]]}]"##),
            [
                .map([
                    ITFMapEntry(key: .int(1), value: .string("a")),
                    ITFMapEntry(key: .string("1"), value: .string("b")),
                ]),
            ]
        )
    }

    func testMissingVariableThrows() throws {
        assertDecodingError(
            try decodeFixture("kit-missing-var.itf.json"),
            .missingVariable("phase", stateIndex: 1)
        )
    }

    func testUnserializableThrows() throws {
        assertDecodingError(try decodeFixture("kit-unserializable.itf.json"), .unserializable)
    }

    func testStepExposesActionTakenAndNondetPicks() throws {
        let steps = try decodeFixture("kit-mbt-two-steps.itf.json").steps()

        XCTAssertEqual(steps.map(\.index), [0, 1, 2])
        XCTAssertEqual(steps.map(\.actionTaken), ["init", "Increment", "Add"])
        XCTAssertEqual(steps.map(\.state), [["count": .int(0)], ["count": .int(1)], ["count": .int(4)]])

        // `None` is a present pick holding nil; `Some(None)` is the None variant value.
        let pickedNone: ITFValue?? = .some(nil)
        let pickedThree: ITFValue?? = .some(.int(3))
        let pickedSomeNone: ITFValue?? = .some(.variant(tag: "None", value: .tuple([])))
        XCTAssertEqual(Set(steps[1].nondetPicks.keys), ["amount", "limit"])
        XCTAssertEqual(steps[1].nondetPicks["amount"], pickedNone)
        XCTAssertEqual(steps[2].nondetPicks["amount"], pickedThree)
        XCTAssertEqual(steps[2].nondetPicks["limit"], pickedSomeNone)
        XCTAssertFalse(steps[2].nondetPicks.keys.contains("absent"))

        // Witness traces carry no mbt keys: anonymous steps with no picks.
        let witness = try decodeFixture("kit-adr015-example.itf.json").steps()
        XCTAssertEqual(witness.map(\.actionTaken), ["", ""])
        XCTAssertTrue(witness.allSatisfy { $0.nondetPicks.isEmpty })
        XCTAssertEqual(witness.first?.state["small"], .int(42))
    }

    func testLargeTraceDecodesWithinTwoSeconds() throws {
        let (data, stateCount) = Self.syntheticTrace(byteLimit: 524_288)
        XCTAssertGreaterThan(data.count, 512 * 1_024 - 1_024)
        XCTAssertLessThanOrEqual(data.count, 524_288)

        var decoded: ITFTrace?
        let elapsed = try ContinuousClock().measure {
            decoded = try JSONDecoder().decode(ITFTrace.self, from: data)
        }
        let trace = try XCTUnwrap(decoded)

        XCTAssertLessThan(elapsed, .seconds(2), "512 KiB trace took \(elapsed)")
        XCTAssertEqual(trace.states.count, stateCount)
        XCTAssertEqual(trace.states.last?["count"], .int(Int64(stateCount - 1)))
        XCTAssertEqual(
            trace.states.last?["phase"],
            .variant(tag: "Running", value: .record(["remaining": .int(Int64(stateCount - 1))]))
        )
    }

    // MARK: - Single-file & In-memory Loaders

    func testSingleFileAndInMemoryLoaders() throws {
        let url = fixturesDirectory.appendingPathComponent("kit-mbt-two-steps.itf.json")
        let fromURLDefaultSeed = try ITFTraceFixture.load(url: url)
        XCTAssertEqual(fromURLDefaultSeed.file, "kit-mbt-two-steps.itf.json")
        XCTAssertNil(fromURLDefaultSeed.seed)
        XCTAssertEqual(fromURLDefaultSeed.trace.states.count, 3)

        let fromURLWithSeed = try ITFTraceFixture.load(url: url, seed: 99)
        XCTAssertEqual(fromURLWithSeed.file, "kit-mbt-two-steps.itf.json")
        XCTAssertEqual(fromURLWithSeed.seed, 99)
        XCTAssertEqual(fromURLWithSeed.trace, fromURLDefaultSeed.trace)

        let rawData = try Data(contentsOf: url)
        let fromDataDefaults = try ITFTraceFixture.load(data: rawData)
        XCTAssertEqual(fromDataDefaults.file, "<memory>")
        XCTAssertNil(fromDataDefaults.seed)
        XCTAssertEqual(fromDataDefaults.trace, fromURLDefaultSeed.trace)

        let fromDataNamed = try ITFTraceFixture.load(data: rawData, file: "inline.itf.json", seed: 12)
        XCTAssertEqual(fromDataNamed.file, "inline.itf.json")
        XCTAssertEqual(fromDataNamed.seed, 12)

        let report = QuintReplay.run(CounterDriver.self, fixtures: [fromDataNamed])
        XCTAssertTrue(report.passed, report.summary)
        XCTAssertEqual(report.tracesReplayed, 1)
        XCTAssertEqual(report.stepsReplayed, 2)

        let invalidData = Data(##"{"vars":["count"],"states":[{"count":{"#bigint":"9223372036854775808"}}]}"##.utf8)
        assertDecodingError(
            try ITFTraceFixture.load(data: invalidData),
            .integerOutOfRange("9223372036854775808")
        )
    }

    // MARK: - Replay

    func testReplayFailsOnZeroTraces() throws {
        let report = QuintReplay.run(CounterDriver.self, fixtures: [])
        XCTAssertFalse(report.passed)
        XCTAssertEqual(report.tracesReplayed, 0)
        XCTAssertEqual(report.stepsReplayed, 0)
        XCTAssertEqual(report.failures.count, 1)
        XCTAssertEqual(report.failures.first?.reproduce, "quint run --mbt Counter.qnt")

        // A fixture directory whose manifest lists zero files refuses to load.
        let root = try makeTemporaryRoot()
        try writeManifest(root: root, module: "Counter", slice: "counter", files: [])
        XCTAssertThrowsError(
            try ITFTraceFixture.load(module: "Counter", slice: "counter", root: root)
        ) { error in
            XCTAssertEqual(error as? ITFFixtureError, .noTraces(manifest: "Counter-counter.manifest.json"))
        }
    }

    func testReplayRefusesDuplicateFixturesAndZeroTransitionTraces() throws {
        let trace = try decodeFixture("kit-mbt-two-steps.itf.json")
        let duplicate = ITFTraceFixture(file: "Counter-counter-seed-7-0.itf.json", seed: 7, trace: trace)

        let dupReport = QuintReplay.run(CounterDriver.self, fixtures: [duplicate, duplicate])
        XCTAssertFalse(dupReport.passed)
        XCTAssertEqual(dupReport.tracesReplayed, 1)
        XCTAssertEqual(dupReport.failures.count, 1)
        XCTAssertEqual(dupReport.failures.first?.actual, "duplicate fixture entry Counter-counter-seed-7-0.itf.json")

        let singleState = try ITFTrace(
            meta: trace.meta,
            vars: trace.vars,
            states: [try XCTUnwrap(trace.states.first)],
            loop: nil
        )
        let zeroStepReport = QuintReplay.run(
            CounterDriver.self,
            fixtures: [ITFTraceFixture(file: "single-state.itf.json", seed: 5, trace: singleState)]
        )
        XCTAssertFalse(zeroStepReport.passed)
        XCTAssertEqual(zeroStepReport.tracesReplayed, 1)
        XCTAssertEqual(zeroStepReport.stepsReplayed, 0)
        XCTAssertEqual(zeroStepReport.failures.first?.actual, "zero transitions replayed")
    }

    func testReplayReportsAnonymousAction() throws {
        let fixture = ITFTraceFixture(
            file: "Counter-counter-seed-11-0.itf.json",
            seed: 11,
            trace: try decodeFixture("kit-anonymous-action.itf.json")
        )

        let report = QuintReplay.run(CounterDriver.self, fixtures: [fixture])
        XCTAssertFalse(report.passed)
        XCTAssertEqual(report.tracesReplayed, 1)
        XCTAssertEqual(report.stepsReplayed, 0)
        let failure = try XCTUnwrap(report.failures.first)
        XCTAssertEqual(report.failures.count, 1)
        XCTAssertEqual(failure.file, "Counter-counter-seed-11-0.itf.json")
        XCTAssertEqual(failure.seed, 11)
        XCTAssertEqual(failure.stateIndex, 1)
        XCTAssertEqual(failure.actionTaken, "")
        XCTAssertEqual(failure.actual, String(describing: QuintDriverError.anonymousAction(1)))
        XCTAssertEqual(failure.reproduce, "quint run --mbt --seed 11 Counter.qnt")

        // A driver that declares state-diff inference replays the same trace.
        let inferred = QuintReplay.run(InferringCounterDriver.self, fixtures: [fixture])
        XCTAssertTrue(inferred.passed, inferred.summary)
        XCTAssertEqual(inferred.tracesReplayed, 1)
        XCTAssertEqual(inferred.stepsReplayed, 2)
    }

    func testReplayDiffPrintsDefaultAndCustomReproduceCommand() throws {
        let trace = try decodeFixture("kit-mbt-two-steps.itf.json")
        let file = "Counter-counter-seed-7-0.itf.json"

        let clean = QuintReplay.run(
            CounterDriver.self,
            fixtures: [ITFTraceFixture(file: file, seed: 7, trace: trace)]
        )
        XCTAssertTrue(clean.passed, clean.summary)
        XCTAssertEqual(clean.tracesReplayed, 1)
        XCTAssertEqual(clean.stepsReplayed, 2)

        // The model now says Add(3) from 1 reaches 5; the Swift counter reaches 4.
        var states = trace.states
        states[2]["count"] = .int(5)
        let diverged = try ITFTrace(meta: trace.meta, vars: trace.vars, states: states, loop: trace.loop)
        let divergedFixture = ITFTraceFixture(file: file, seed: 7, trace: diverged)

        let report = QuintReplay.run(CounterDriver.self, fixtures: [divergedFixture])
        XCTAssertFalse(report.passed)
        XCTAssertEqual(report.stepsReplayed, 1)
        let failure = try XCTUnwrap(report.failures.first)
        XCTAssertEqual(failure.file, file)
        XCTAssertEqual(failure.seed, 7)
        XCTAssertEqual(failure.stateIndex, 2)
        XCTAssertEqual(failure.actionTaken, "Add")
        XCTAssertEqual(failure.expected, "5")
        XCTAssertEqual(failure.actual, "4")
        let defaultReproduce = "quint run --mbt --seed 7 Counter.qnt"
        XCTAssertEqual(failure.reproduce, defaultReproduce)
        XCTAssertTrue(failure.description.contains(defaultReproduce), failure.description)
        XCTAssertTrue(failure.description.contains(file), failure.description)
        XCTAssertTrue(report.summary.contains(defaultReproduce), report.summary)

        // Passing `nil` explicitly falls back to the default command.
        let explicitNilReport = QuintReplay.run(CounterDriver.self, fixtures: [divergedFixture], reproduceCommand: nil)
        XCTAssertEqual(explicitNilReport.failures.first?.reproduce, defaultReproduce)

        // A custom closure overrides the reproduce command in every failure diagnostic.
        let customReport = QuintReplay.run(CounterDriver.self, fixtures: [divergedFixture]) { module, seed in
            "make mbt MODULE=\(module) SEED=\(seed.map(String.init) ?? "random")"
        }
        let customFailure = try XCTUnwrap(customReport.failures.first)
        XCTAssertEqual(customFailure.reproduce, "make mbt MODULE=Counter SEED=7")
        XCTAssertTrue(customFailure.description.contains("make mbt MODULE=Counter SEED=7"))

        // Without a seed, the default command omits `--seed`.
        let unseededReport = QuintReplay.run(
            CounterDriver.self,
            fixtures: [ITFTraceFixture(file: "unseeded.itf.json", seed: nil, trace: diverged)]
        )
        XCTAssertEqual(unseededReport.failures.first?.reproduce, "quint run --mbt Counter.qnt")
    }

    func testManifestHashMismatchIdentityAndFileNameRefusal() throws {
        XCTAssertThrowsError(
            try ITFTraceFixture.load(
                module: "Kit",
                slice: "manifest-mismatch",
                root: repositoryRoot,
                exportRoot: Self.fixtureExportRoot
            )
        ) { error in
            XCTAssertEqual(
                error as? ITFFixtureError,
                .hashMismatch(file: "Kit-manifest-mismatch-seed-1-0.itf.json")
            )
        }

        // A manifest recorded over the exact bytes loads and replays; editing a byte afterwards refuses.
        let root = try makeTemporaryRoot()
        let name = "Counter-counter-seed-3-0.itf.json"
        let bytes = try Data(contentsOf: fixturesDirectory.appendingPathComponent("kit-mbt-two-steps.itf.json"))
        let traceURL = sliceDirectory(root: root, module: "Counter", slice: "counter").appendingPathComponent(name)
        try FileManager.default.createDirectory(
            at: traceURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try bytes.write(to: traceURL)
        try writeManifest(root: root, module: "Counter", slice: "counter", files: [(name, bytes)])

        // Default `exportRoot` is `"Traces"`.
        let fixtures = try ITFTraceFixture.load(module: "Counter", slice: "counter", root: root)
        XCTAssertEqual(fixtures.map(\.file), [name])
        XCTAssertEqual(fixtures.map(\.seed), [3])
        XCTAssertEqual(fixtures.first?.trace.states.count, 3)
        let report = QuintReplay.run(CounterDriver.self, fixtures: fixtures)
        XCTAssertTrue(report.passed, report.summary)

        // Mutating a single byte refuses with hashMismatch.
        try (bytes + Data(" ".utf8)).write(to: traceURL)
        XCTAssertThrowsError(
            try ITFTraceFixture.load(module: "Counter", slice: "counter", root: root)
        ) { error in
            XCTAssertEqual(error as? ITFFixtureError, .hashMismatch(file: name))
        }

        // Wrong module/slice inside manifest refuses with manifestIdentityMismatch.
        try writeManifest(
            root: root,
            module: "Other",
            slice: "counter",
            directoryModule: "Counter",
            directorySlice: "counter",
            files: [(name, bytes)]
        )
        XCTAssertThrowsError(
            try ITFTraceFixture.load(module: "Counter", slice: "counter", root: root)
        ) { error in
            XCTAssertEqual(
                error as? ITFFixtureError,
                .manifestIdentityMismatch(expected: "Counter/counter", actual: "Other/counter")
            )
        }

        // Unexpected filename (including traversal attempts) refuses with unexpectedFileName.
        try writeManifest(
            root: root,
            module: "Counter",
            slice: "counter",
            files: [("../escape.itf.json", bytes)]
        )
        XCTAssertThrowsError(
            try ITFTraceFixture.load(module: "Counter", slice: "counter", root: root)
        ) { error in
            XCTAssertEqual(error as? ITFFixtureError, .unexpectedFileName("../escape.itf.json"))
        }
    }
}

// MARK: - Support

extension ITFDecodingTests {
    private var repositoryRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // QuintSwiftTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // repo root
    }

    private var fixturesDirectory: URL {
        repositoryRoot.appendingPathComponent(Self.fixtureExportRoot, isDirectory: true)
    }

    private func decodeFixture(_ name: String) throws -> ITFTrace {
        let data = try Data(contentsOf: fixturesDirectory.appendingPathComponent(name))
        return try JSONDecoder().decode(ITFTrace.self, from: data)
    }

    private func decodeValues(_ json: String) throws -> [ITFValue] {
        try JSONDecoder().decode([ITFValue].self, from: Data(json.utf8))
    }

    private func assertDecodingError<T>(
        _ expression: @autoclosure () throws -> T,
        _ expected: ITFDecodingError,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        XCTAssertThrowsError(try expression(), file: file, line: line) { error in
            XCTAssertEqual(error as? ITFDecodingError, expected, file: file, line: line)
        }
    }

    private func makeTemporaryRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("QuintSwiftTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: root)
        }
        return root
    }

    private func sliceDirectory(root: URL, module: String, slice: String) -> URL {
        root.appendingPathComponent(ITFTraceFixture.defaultExportRoot, isDirectory: true)
            .appendingPathComponent(module, isDirectory: true)
            .appendingPathComponent(slice, isDirectory: true)
    }

    /// Writes a trace manifest whose file entries record the SHA-256 and size of the given bytes.
    private func writeManifest(
        root: URL,
        module: String,
        slice: String,
        directoryModule: String? = nil,
        directorySlice: String? = nil,
        files: [(name: String, bytes: Data)]
    ) throws {
        let targetModule = directoryModule ?? module
        let targetSlice = directorySlice ?? slice
        let entries: [[String: Any]] = files.map { file in
            [
                "name": file.name,
                "sha256": SHA256Digest.hex(of: file.bytes),
                "bytes": file.bytes.count,
            ]
        }
        let manifest: [String: Any] = [
            "module": module,
            "slice": slice,
            "quintVersion": "0.33.0",
            "seeds": [3],
            "nTraces": files.count,
            "maxSteps": 2,
            "files": entries,
        ]
        let directory = sliceDirectory(root: root, module: targetModule, slice: targetSlice)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: manifest, options: [.sortedKeys])
            .write(to: directory.appendingPathComponent("\(targetModule)-\(targetSlice).manifest.json"))
    }

    /// A deterministic trace of `count`, `log`, `table` and `phase` states that fills `byteLimit`
    /// as closely as whole states allow. Returns the bytes and the number of states.
    private static func syntheticTrace(byteLimit: Int) -> (Data, Int) {
        let header = ##"{"#meta":{"format":"ITF","source":"Counter.qnt"},"vars":["count","log","table","phase","mbt::actionTaken","mbt::nondetPicks"],"states":["##
        let footer = "]}"
        var body = ""
        var count = 0
        while true {
            let value = ##"{"#bigint":"\##(count)"}"##
            let action = count == 0 ? "init" : "Increment"
            var state = ##"{"count":\##(value),"log":[\##(value),"entry-\##(count)"],"##
            state += ##""table":{"#map":[["k",\##(value)]]},"##
            state += ##""phase":{"tag":"Running","value":{"remaining":\##(value)}},"##
            state += ##""mbt::actionTaken":"\##(action)","##
            state += ##""mbt::nondetPicks":{"amount":{"tag":"None","value":{"#tup":[]}}}}"##
            let separator = count == 0 ? "" : ","
            let used = header.utf8.count + body.utf8.count + footer.utf8.count
            guard used + separator.utf8.count + state.utf8.count <= byteLimit else { break }
            body += separator
            body += state
            count += 1
        }
        return (Data((header + body + footer).utf8), count)
    }
}

// MARK: - Toy drivers

/// Swift system under test: a counter starting at zero that understands `Increment` and `Add(amount)`.
private struct CounterDriver: QuintDriver {
    static let module = "Counter"
    static let slice = "counter"

    private var count: Int64 = 0

    init(initial: QuintStep) throws {}

    mutating func apply(_ step: QuintStep) throws {
        switch step.actionTaken {
        case "Increment":
            count += 1
        case "Add":
            guard let pick = step.nondetPicks["amount"], let value = pick else {
                throw QuintDriverError.unmappedValue("amount", .variant(tag: "None", value: .tuple([])))
            }
            guard case .int(let amount) = value else {
                throw QuintDriverError.unmappedValue("amount", value)
            }
            count += amount
        default:
            throw QuintDriverError.unknownAction(step.actionTaken)
        }
    }

    func projection() -> Int64 { count }

    static func projection(of step: QuintStep) throws -> Int64 {
        guard case .int(let count)? = step.state["count"] else {
            throw QuintDriverError.unmappedValue("count", step.state["count"] ?? .record([:]))
        }
        return count
    }
}

/// Replays witness-style steps (no action name) by inferring `Increment` from a +1 state diff.
private struct InferringCounterDriver: QuintDriver {
    static let module = "Counter"
    static let slice = "counter"
    static let supportsStateDiffInference = true

    private var base: CounterDriver

    init(initial: QuintStep) throws {
        base = try CounterDriver(initial: initial)
    }

    mutating func apply(_ step: QuintStep) throws {
        guard step.actionTaken.isEmpty else {
            try base.apply(step)
            return
        }
        let target = try Self.projection(of: step)
        guard target == base.projection() + 1 else {
            throw QuintDriverError.unmappedValue("count", .int(target))
        }
        try base.apply(
            QuintStep(index: step.index, actionTaken: "Increment", nondetPicks: step.nondetPicks, state: step.state)
        )
    }

    func projection() -> Int64 { base.projection() }

    static func projection(of step: QuintStep) throws -> Int64 {
        try CounterDriver.projection(of: step)
    }
}
