import Foundation
import XCTest
@testable import QuintSwift

/// Verifies Apalache ADR-015 ITF decoding, SHA-256 manifest loading, and `QuintReplay` invariants.
final class ITFDecodingTests: XCTestCase {

    // MARK: - Decoding

    func testDecodesEveryADR015Form() throws {
        let trace = try decodeFixture("kit-adr015-example.itf.json")
        let viaJSONDecoder = try decodeFixtureViaJSONDecoder("kit-adr015-example.itf.json")
        XCTAssertEqual(trace, viaJSONDecoder)

        XCTAssertEqual(trace.meta?["format"], .string("ITF"))
        XCTAssertEqual(trace.meta?["source"], .string("Kit.qnt"))
        XCTAssertEqual(trace.meta?["timestamp"], .int(1_730_851_200_000))
        XCTAssertEqual(trace.params, [])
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

    func testArbitraryMetaParamsAndLoopValidation() throws {
        let json = ##"""
        {
          "#meta": {
            "format": "ITF",
            "score": 0.42,
            "note": null,
            "nested": { "#custom": [true, null, 3.14, "ok\n\uD83D\uDE80"] }
          },
          "params": ["MAX_BALANCE", "FEE"],
          "vars": ["count"],
          "states": [
            { "#meta": { "index": 0, "weight": 0.5, "extra": null }, "count": { "#bigint": "0" } },
            { "#meta": { "index": 1 }, "count": { "#bigint": "1" } }
          ],
          "loop": 0
        }
        """##
        let data = Data(json.utf8)
        let fast = try ITFTrace.decode(from: data)
        let codable = try JSONDecoder().decode(ITFTrace.self, from: data)
        XCTAssertEqual(fast, codable)

        XCTAssertEqual(fast.params, ["MAX_BALANCE", "FEE"])
        XCTAssertEqual(fast.loop, 0)
        XCTAssertEqual(fast.meta?["score"], .double(0.42))
        XCTAssertEqual(fast.meta?["note"], .null)
        XCTAssertEqual(
            fast.meta?["nested"]?["#custom"],
            .array([.bool(true), .null, .double(3.14), .string("ok\n🚀")])
        )

        // Loop bounds checks: negative, >= states.count, and loop on empty states all refuse.
        for badTrace in [
            ##"{"vars":["x"],"states":[{"x":1}],"loop":-1}"##,
            ##"{"vars":["x"],"states":[{"x":1}],"loop":1}"##,
            ##"{"vars":["x"],"states":[],"loop":0}"##,
        ] {
            let badData = Data(badTrace.utf8)
            XCTAssertThrowsError(try ITFTrace.decode(from: badData)) { error in
                guard case .malformed(_)? = error as? ITFDecodingError else {
                    return XCTFail("expected malformed for \(badTrace), got \(error)")
                }
            }
            XCTAssertThrowsError(try JSONDecoder().decode(ITFTrace.self, from: badData)) { error in
                guard case .malformed(_)? = error as? ITFDecodingError else {
                    return XCTFail("expected malformed via JSONDecoder for \(badTrace), got \(error)")
                }
            }
        }
    }

    func testRefusesNonIntegerOrOutOfRangePlainNumber() throws {
        XCTAssertEqual(
            try decodeValues("[9007199254740991, -9007199254740991, 0, 7]"),
            [.int(9_007_199_254_740_991), .int(-9_007_199_254_740_991), .int(0), .int(7)]
        )
        for literal in [
            "9007199254740992",
            "-9007199254740992",
            "1.5",
            "1e300",
            "1e400",
            "18446744073709551616",
        ] {
            XCTAssertThrowsError(try ITFValue.decode(from: Data(literal.utf8)), "fast plain number \(literal)") { error in
                guard case .nonBigintNumber(_)? = error as? ITFDecodingError else {
                    return XCTFail("fast plain number \(literal) must throw nonBigintNumber, got \(error)")
                }
            }
            XCTAssertThrowsError(try decodeValues("[\(literal)]"), "codable plain number \(literal)") { error in
                guard case .nonBigintNumber(_)? = error as? ITFDecodingError else {
                    return XCTFail("codable plain number \(literal) must throw nonBigintNumber, got \(error)")
                }
            }
        }
        // Direct parser also catches fractional zero like `1.0`.
        XCTAssertThrowsError(try ITFValue.decode(from: Data("1.0".utf8))) { error in
            XCTAssertEqual(error as? ITFDecodingError, .nonBigintNumber("1.0"))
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
            try ITFValue.decode(from: Data(##"{"#bigint":"-9223372036854775809"}"##.utf8)),
            .integerOutOfRange("-9223372036854775809")
        )
        assertDecodingError(
            try decodeValues(##"[{"#bigint":"-9223372036854775809"}]"##),
            .integerOutOfRange("-9223372036854775809")
        )
    }

    func testRefusesMalformedFormsAsClosedITFDecodingError() {
        let cases = [
            "null",
            ##"{"#unknown":1}"##,
            ##"{"#bigint":"1","extra":2}"##,
            ##"{"#bigint":"+5"}"##,
            ##"{"#bigint":""}"##,
            ##"{"#bigint":"12a"}"##,
            ##"{"#bigint":42}"##,
            ##"{"#bigint":null}"##,
            ##"{"#tup":"nope"}"##,
            ##"{"#set":1}"##,
            ##"{"#map":{}}"##,
            ##"{"#map":[123]}"##,
            ##"{"#map":[["onlyKey"]]}"##,
        ]
        for json in cases {
            XCTAssertThrowsError(try ITFValue.decode(from: Data(json.utf8)), "fast malformed \(json)") { error in
                guard case .malformed(_)? = error as? ITFDecodingError else {
                    return XCTFail("fast expected ITFDecodingError.malformed for \(json), got \(error)")
                }
            }
            XCTAssertThrowsError(try decodeValues("[\(json)]"), "codable malformed \(json)") { error in
                guard case .malformed(_)? = error as? ITFDecodingError else {
                    return XCTFail("codable expected ITFDecodingError.malformed for \(json), got \(error)")
                }
            }
        }

        // Direct parser rejects trailing garbage, unpaired surrogates, and excessive nesting.
        for badSyntax in [
            "true false",
            "\"\\uD800\"",
            String(repeating: "[", count: 300) + String(repeating: "]", count: 300),
        ] {
            XCTAssertThrowsError(try ITFValue.decode(from: Data(badSyntax.utf8))) { error in
                guard case .malformed(_)? = error as? ITFDecodingError else {
                    return XCTFail("expected malformed for \(badSyntax), got \(error)")
                }
            }
        }
    }

    func testDuplicateMapKeyThrowsAndHandlesLargeMapsInLinearTime() throws {
        assertDecodingError(try decodeFixture("kit-duplicate-map-key.itf.json"), .duplicateMapKey(.int(1)))
        assertDecodingError(
            try decodeFixtureViaJSONDecoder("kit-duplicate-map-key.itf.json"),
            .duplicateMapKey(.int(1))
        )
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

        // 1,000 structured keys verify Hashable + O(n) Set-based dedup.
        let pairs = (0..<1_000).map { i in
            ##"[{"id":{"#bigint":"\##(i)"}},{"#bigint":"\##(i)"}]"##
        }
        let uniqueMapJSON = ##"{"#map":["## + pairs.joined(separator: ",") + "]}"
        let decoded = try ITFValue.decode(from: Data(uniqueMapJSON.utf8))
        XCTAssertEqual(decoded.mapValue?.count, 1_000)

        let duplicateAtEndJSON = ##"{"#map":["## + (pairs + [pairs[0]]).joined(separator: ",") + "]}"
        assertDecodingError(
            try ITFValue.decode(from: Data(duplicateAtEndJSON.utf8)),
            .duplicateMapKey(.record(["id": .int(0)]))
        )
    }

    func testMissingVariableThrows() throws {
        assertDecodingError(
            try decodeFixture("kit-missing-var.itf.json"),
            .missingVariable("phase", stateIndex: 1)
        )
        assertDecodingError(
            try decodeFixtureViaJSONDecoder("kit-missing-var.itf.json"),
            .missingVariable("phase", stateIndex: 1)
        )
    }

    func testUnserializableThrows() throws {
        assertDecodingError(try decodeFixture("kit-unserializable.itf.json"), .unserializable)
        assertDecodingError(try decodeFixtureViaJSONDecoder("kit-unserializable.itf.json"), .unserializable)
    }

    func testValueAccessorsHashableAndErrorDescriptions() throws {
        let record: ITFValue = .record([
            "flag": .bool(true),
            "count": .int(7),
            "label": .string("ok"),
            "items": .list([.int(1)]),
            "pair": .tuple([.int(1), .string("a")]),
            "members": .set([.string("x")]),
            "table": .map([ITFMapEntry(key: .string("k"), value: .int(2))]),
            "choice": .variant(tag: "Some", value: .int(9)),
        ])

        XCTAssertEqual(record["flag"]?.boolValue, true)
        XCTAssertEqual(record["count"]?.intValue, 7)
        XCTAssertEqual(record["label"]?.stringValue, "ok")
        XCTAssertEqual(record["items"]?.listValue, [.int(1)])
        XCTAssertEqual(record["pair"]?.tupleValue, [.int(1), .string("a")])
        XCTAssertEqual(record["members"]?.setValue, [.string("x")])
        XCTAssertEqual(record["table"]?.mapValue, [ITFMapEntry(key: .string("k"), value: .int(2))])
        XCTAssertEqual(record.recordValue?.count, 8)
        XCTAssertEqual(record["choice"]?.variantValue?.tag, "Some")
        XCTAssertEqual(record["choice"]?.variantValue?.value, .int(9))
        XCTAssertNil(record["missing"])
        XCTAssertNil(ITFValue.int(1)["key"])

        // Hashable conformance works in Sets and Dictionaries.
        let valueSet: Set<ITFValue> = [record, record, .int(7)]
        XCTAssertEqual(valueSet.count, 2)

        // Human-readable CustomStringConvertible & LocalizedError on all error enums.
        let decodingErr = ITFDecodingError.missingVariable("phase", stateIndex: 1)
        XCTAssertEqual(decodingErr.errorDescription, decodingErr.description)
        XCTAssertTrue(decodingErr.description.contains("phase"))

        let fixtureErr = ITFFixtureError.invalidPathComponent(label: "module", value: "../bad")
        XCTAssertEqual(fixtureErr.errorDescription, fixtureErr.description)
        XCTAssertTrue(fixtureErr.description.contains("module"))

        let driverErr = QuintDriverError.missingPick("depositAmount")
        XCTAssertEqual(driverErr.errorDescription, driverErr.description)
        XCTAssertTrue(driverErr.description.contains("depositAmount"))
    }

    func testStepExposesActionTakenNondetPicksAndTypedHelpers() throws {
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

        // Typed state & pick helpers.
        XCTAssertEqual(try steps[2].requireInt("count"), 4)
        XCTAssertEqual(try steps[2].requireIntPick("amount"), 3)
        XCTAssertNil(try steps[1].optionalPick("amount"))
        XCTAssertEqual(try steps[2].optionalPick("amount"), .int(3))

        XCTAssertThrowsError(try steps[2].requireInt("missingVar")) { error in
            XCTAssertEqual(error as? QuintDriverError, .missingVariable("missingVar"))
        }
        XCTAssertThrowsError(try steps[2].requireBool("count")) { error in
            XCTAssertEqual(error as? QuintDriverError, .unmappedValue("count", .int(4)))
        }
        XCTAssertThrowsError(try steps[1].requirePick("amount")) { error in
            XCTAssertEqual(error as? QuintDriverError, .missingPick("amount"))
        }
        XCTAssertThrowsError(try steps[2].optionalPick("absent")) { error in
            XCTAssertEqual(error as? QuintDriverError, .missingPick("absent"))
        }
        XCTAssertThrowsError(try steps[2].requireStringPick("amount")) { error in
            XCTAssertEqual(error as? QuintDriverError, .unmappedValue("amount", .int(3)))
        }

        // Non-unit `None` payload is rejected as malformed.
        let badNoneState: [String: ITFValue] = [
            "count": .int(0),
            "mbt::actionTaken": .string("Add"),
            "mbt::nondetPicks": .record([
                "amount": .variant(tag: "None", value: .int(1)),
            ]),
        ]
        XCTAssertThrowsError(try QuintStep(index: 0, itfState: badNoneState)) { error in
            guard case .malformed(_)? = error as? ITFDecodingError else {
                return XCTFail("expected malformed for non-unit None pick, got \(error)")
            }
        }

        // Witness traces carry no mbt keys: anonymous steps with no picks.
        let witness = try decodeFixture("kit-adr015-example.itf.json").steps()
        XCTAssertEqual(witness.map(\.actionTaken), ["", ""])
        XCTAssertTrue(witness.allSatisfy { $0.nondetPicks.isEmpty })
        XCTAssertEqual(witness.first?.state["small"], .int(42))
    }

    func testLargeTraceDecodesFast() throws {
        let (data, stateCount) = Self.syntheticTrace(byteLimit: 524_288)
        XCTAssertGreaterThan(data.count, 512 * 1_024 - 1_024)
        XCTAssertLessThanOrEqual(data.count, 524_288)

        var fastDecoded: ITFTrace?
        let fastElapsed = try ContinuousClock().measure {
            fastDecoded = try ITFTrace.decode(from: data)
        }
        let trace = try XCTUnwrap(fastDecoded)
        XCTAssertLessThan(fastElapsed, .seconds(2), "512 KiB fast decode took \(fastElapsed)")
        XCTAssertEqual(trace.states.count, stateCount)
        XCTAssertEqual(trace.states.last?["count"], .int(Int64(stateCount - 1)))
        XCTAssertEqual(
            trace.states.last?["phase"],
            .variant(tag: "Running", value: .record(["remaining": .int(Int64(stateCount - 1))]))
        )
    }

    func testFastParserMatchesJSONDecoderOnSyntheticTrace() throws {
        let (data, stateCount) = Self.syntheticTrace(byteLimit: 65_536)
        let fast = try ITFTrace.decode(from: data)
        let codable = try JSONDecoder().decode(ITFTrace.self, from: data)
        XCTAssertEqual(fast.states.count, stateCount)
        XCTAssertEqual(fast, codable)
    }

    // MARK: - Single-file & In-memory Loaders

    func testSingleFileAndInMemoryLoaders() throws {
        let url = try fixturesDirectory().appendingPathComponent("kit-mbt-two-steps.itf.json")
        let fromURLDefaultSeed = try ITFTraceFixture.load(url: url)
        XCTAssertEqual(fromURLDefaultSeed.file, "kit-mbt-two-steps.itf.json")
        XCTAssertNil(fromURLDefaultSeed.seed)
        XCTAssertEqual(fromURLDefaultSeed.trace.states.count, 3)

        let fromURLWithSeed = try ITFTraceFixture.load(url: url, seed: 99)
        XCTAssertEqual(fromURLWithSeed.file, "kit-mbt-two-steps.itf.json")
        XCTAssertEqual(fromURLWithSeed.seed, 99)
        XCTAssertEqual(fromURLWithSeed.trace, fromURLDefaultSeed.trace)

        let rawData = try Data(contentsOf: url)
        let firstInMemory = try ITFTraceFixture.load(data: rawData)
        let secondInMemory = try ITFTraceFixture.load(data: rawData, seed: 12)
        XCTAssertEqual(firstInMemory.file, ITFTraceFixture.inMemoryFileLabel)
        XCTAssertNil(firstInMemory.seed)
        XCTAssertEqual(firstInMemory.trace, fromURLDefaultSeed.trace)

        // Multiple `<memory>` fixtures must not collide as duplicate file names.
        let multiMemoryReport = QuintReplay.run(CounterDriver.self, fixtures: [firstInMemory, secondInMemory])
        XCTAssertTrue(multiMemoryReport.passed, multiMemoryReport.summary)
        XCTAssertEqual(multiMemoryReport.tracesReplayed, 2)
        XCTAssertEqual(multiMemoryReport.stepsReplayed, 4)

        let invalidData = Data(##"{"vars":["count"],"states":[{"count":{"#bigint":"9223372036854775808"}}]}"##.utf8)
        assertDecodingError(
            try ITFTraceFixture.load(data: invalidData),
            .integerOutOfRange("9223372036854775808")
        )
    }

    // MARK: - Replay

    func testReplayFailsOnZeroTracesAndEmitsSingleFailureForEmptyTrace() throws {
        let emptyListReport = QuintReplay.run(CounterDriver.self, fixtures: [])
        XCTAssertFalse(emptyListReport.passed)
        XCTAssertEqual(emptyListReport.tracesReplayed, 0)
        XCTAssertEqual(emptyListReport.stepsReplayed, 0)
        XCTAssertEqual(emptyListReport.failures.count, 1)
        XCTAssertEqual(emptyListReport.failures.first?.reproduce, "quint run --mbt Counter.qnt")

        // A single empty trace must produce 1 failure (not 2).
        let emptyTrace = try ITFTrace(vars: ["count"], states: [])
        let emptyTraceReport = QuintReplay.run(
            CounterDriver.self,
            fixtures: [ITFTraceFixture(file: "empty.itf.json", seed: 5, trace: emptyTrace)]
        )
        XCTAssertFalse(emptyTraceReport.passed)
        XCTAssertEqual(emptyTraceReport.tracesReplayed, 0)
        XCTAssertEqual(emptyTraceReport.failures.count, 1)
        XCTAssertEqual(emptyTraceReport.failures.first?.actual, "empty trace")

        // A fixture directory whose manifest lists zero files refuses to load.
        let root = try makeTemporaryRoot()
        try writeManifest(root: root, module: "Counter", slice: "counter", files: [])
        XCTAssertThrowsError(
            try ITFTraceFixture.load(for: CounterDriver.self, root: root)
        ) { error in
            XCTAssertEqual(error as? ITFFixtureError, .noTraces(manifest: "Counter-counter.manifest.json"))
        }
    }

    func testReplayRefusesDuplicateNamedFixturesAndZeroTransitionTraces() throws {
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

    func testManifestValidationPathSafetySeedFormatAndCaseInsensitiveSHA256() throws {
        let fixturesDir = try fixturesDirectory()
        XCTAssertThrowsError(
            try ITFTraceFixture.load(
                module: "Kit",
                slice: "manifest-mismatch",
                root: fixturesDir.deletingLastPathComponent(),
                exportRoot: fixturesDir.lastPathComponent
            )
        ) { error in
            XCTAssertEqual(
                error as? ITFFixtureError,
                .hashMismatch(file: "Kit-manifest-mismatch-seed-1-0.itf.json")
            )
        }

        // Invalid module/slice path components fail closed before touching the filesystem.
        let root = try makeTemporaryRoot()
        for bad in ["", ".", "..", "a/b", "a\\b", "../escape", "bad\0name"] {
            XCTAssertThrowsError(
                try ITFTraceFixture.load(module: bad, slice: "ok", root: root)
            ) { error in
                XCTAssertEqual(error as? ITFFixtureError, .invalidPathComponent(label: "module", value: bad))
            }
            XCTAssertThrowsError(
                try ITFTraceFixture.load(module: "ok", slice: bad, root: root)
            ) { error in
                XCTAssertEqual(error as? ITFFixtureError, .invalidPathComponent(label: "slice", value: bad))
            }
        }

        // A manifest recorded over the exact bytes (including uppercase hex) loads and replays.
        let name = "Counter-counter-seed-3-0.itf.json"
        let bytes = try Data(contentsOf: fixturesDir.appendingPathComponent("kit-mbt-two-steps.itf.json"))
        let traceURL = sliceDirectory(root: root, module: "Counter", slice: "counter").appendingPathComponent(name)
        try FileManager.default.createDirectory(
            at: traceURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try bytes.write(to: traceURL)
        try writeManifest(root: root, module: "Counter", slice: "counter", files: [(name, bytes)], uppercaseHash: true)

        let fixtures = try ITFTraceFixture.load(for: CounterDriver.self, root: root)
        XCTAssertEqual(fixtures.map(\.file), [name])
        XCTAssertEqual(fixtures.map(\.seed), [3])
        XCTAssertEqual(fixtures.first?.trace.states.count, 3)
        let report = QuintReplay.run(CounterDriver.self, fixtures: fixtures)
        XCTAssertTrue(report.passed, report.summary)

        // Mutating a single byte refuses with hashMismatch.
        try (bytes + Data(" ".utf8)).write(to: traceURL)
        XCTAssertThrowsError(
            try ITFTraceFixture.load(for: CounterDriver.self, root: root)
        ) { error in
            XCTAssertEqual(error as? ITFFixtureError, .hashMismatch(file: name))
        }

        // Signed/non-digit seeds (`+1`) refuse with unexpectedFileName.
        for badName in [
            "../escape.itf.json",
            "Counter-counter-seed-+1-0.itf.json",
            "Counter-counter-seed-1-+0.itf.json",
            "Counter-counter-seed- 1-0.itf.json",
        ] {
            try writeManifest(root: root, module: "Counter", slice: "counter", files: [(badName, bytes)])
            XCTAssertThrowsError(
                try ITFTraceFixture.load(for: CounterDriver.self, root: root)
            ) { error in
                XCTAssertEqual(error as? ITFFixtureError, .unexpectedFileName(badName))
            }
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
    }

    func testDefaultDriverSlice() {
        XCTAssertEqual(DefaultSliceDriver.slice, "default")
    }
}

// MARK: - Support

extension ITFDecodingTests {
    private func fixturesDirectory() throws -> URL {
        try XCTUnwrap(Bundle.module.url(forResource: "Fixtures", withExtension: nil))
    }

    private func decodeFixture(_ name: String) throws -> ITFTrace {
        let data = try Data(contentsOf: try fixturesDirectory().appendingPathComponent(name))
        return try ITFTrace.decode(from: data)
    }

    private func decodeFixtureViaJSONDecoder(_ name: String) throws -> ITFTrace {
        let data = try Data(contentsOf: try fixturesDirectory().appendingPathComponent(name))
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
        files: [(name: String, bytes: Data)],
        uppercaseHash: Bool = false
    ) throws {
        let targetModule = directoryModule ?? module
        let targetSlice = directorySlice ?? slice
        let entries: [[String: Any]] = files.map { file in
            let digest = SHA256Digest.hex(of: file.bytes)
            return [
                "name": file.name,
                "sha256": uppercaseHash ? digest.uppercased() : digest,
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
            count += try step.requireIntPick("amount")
        default:
            throw QuintDriverError.unknownAction(step.actionTaken)
        }
    }

    func projection() -> Int64 { count }

    static func projection(of step: QuintStep) throws -> Int64 {
        try step.requireInt("count")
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

private struct DefaultSliceDriver: QuintDriver {
    static let module = "Minimal"
    init(initial: QuintStep) throws {}
    mutating func apply(_ step: QuintStep) throws {}
    func projection() -> Int { 0 }
    static func projection(of step: QuintStep) throws -> Int { 0 }
}
