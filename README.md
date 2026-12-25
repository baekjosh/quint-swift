# quint-swift

Zero-dependency Swift 6 library for decoding Apalache [ADR-015](https://apalache-mc.org/docs/adr/015adr-trace.html) Informal Trace Format (ITF) traces and running [Quint](https://github.com/informalsystems/quint) `--mbt` model-based conformance tests across macOS, iOS, tvOS, watchOS, visionOS, and Linux.

## Quick Start

### 1. Add the package

```swift
// Package.swift
dependencies: [
    .package(url: "https://github.com/baekjosh/quint-swift", from: "0.1.0"),
],
targets: [
    .testTarget(
        name: "MyAppTests",
        dependencies: [
            .product(name: "QuintSwift", package: "quint-swift"),
        ]
    ),
]
```

### 2. Generate a Quint `--mbt` trace

Given a Quint specification (see [`Examples/BankAccount.qnt`](Examples/BankAccount.qnt)):

```sh
quint run --mbt --max-samples=3 --max-steps=8 --seed=42 \
  --invariant=nonNegativeBalance \
  --out-itf=Tests/QuintSwiftTests/Fixtures/bank-account-seed-42.itf.json \
  Examples/BankAccount.qnt
```

### 3. Implement `QuintDriver` and replay

```swift
import Foundation
import QuintSwift
import XCTest

struct BankAccountState: Equatable {
    let balance: Int64
    let frozen: Bool
}

struct BankAccountDriver: QuintDriver {
    static let module = "BankAccount"
    static let slice = "core"

    private var account: BankAccount

    init(initial: QuintStep) throws {
        let state = try Self.projection(of: initial)
        self.account = BankAccount(balance: state.balance, frozen: state.frozen)
    }

    mutating func apply(_ step: QuintStep) throws {
        switch step.actionTaken {
        case "deposit":
            guard case .int(let amount)? = step.nondetPicks["depositAmount"] ?? nil else {
                throw QuintDriverError.unmappedValue("depositAmount", .variant(tag: "None", value: .tuple([])))
            }
            account.deposit(amount)
        case "withdraw":
            guard case .int(let amount)? = step.nondetPicks["withdrawAmount"] ?? nil else {
                throw QuintDriverError.unmappedValue("withdrawAmount", .variant(tag: "None", value: .tuple([])))
            }
            account.withdraw(amount)
        case "freeze":
            account.freeze()
        case "unfreeze":
            account.unfreeze()
        default:
            throw QuintDriverError.unknownAction(step.actionTaken)
        }
    }

    func projection() -> BankAccountState {
        BankAccountState(balance: account.balance, frozen: account.frozen)
    }

    static func projection(of step: QuintStep) throws -> BankAccountState {
        guard case .int(let balance)? = step.state["balance"] else {
            throw QuintDriverError.unmappedValue("balance", step.state["balance"] ?? .record([:]))
        }
        guard case .bool(let frozen)? = step.state["frozen"] else {
            throw QuintDriverError.unmappedValue("frozen", step.state["frozen"] ?? .record([:]))
        }
        return BankAccountState(balance: balance, frozen: frozen)
    }
}

final class BankAccountTests: XCTestCase {
    func testConformance() throws {
        let fixture = try ITFTraceFixture.load(url: traceURL, seed: 42)
        let report = QuintReplay.run(BankAccountDriver.self, fixtures: [fixture])
        XCTAssertTrue(report.passed, report.summary)
    }
}
```

### 4. Failure diagnostics

When the Swift implementation diverges from the Quint trace (for example, deducting an unintended 1-unit fee on `withdraw`, as exercised in [`Tests/QuintSwiftTests/BankAccountConformanceTests.swift`](Tests/QuintSwiftTests/BankAccountConformanceTests.swift)), `report.summary` prints the exact state diff and seed reproduction command:

```text
1 trace(s), 2 step(s) replayed, 1 failure(s)

bank-account-seed-42.itf.json seed 42 state 3 action withdraw
- expected: BankAccountState(balance: 43, frozen: false)
+ actual:   BankAccountState(balance: 42, frozen: false)
Reproduce this error with `quint run --mbt --seed 42 BankAccount.qnt`
```

To format reproduction commands for a custom project wrapper instead of `quint run --mbt`, pass a closure to `QuintReplay.run`:

```swift
let report = QuintReplay.run(BankAccountDriver.self, fixtures: fixtures) { module, seed in
    "make mbt MODULE=\(module) SEED=\(seed.map(String.init) ?? "random")"
}
```

## Loading Fixtures

- **Single file:** `ITFTraceFixture.load(url:seed:)` reads one `.itf.json` file directly.
- **In-memory:** `ITFTraceFixture.load(data:file:seed:)` decodes raw JSON `Data`.
- **SHA-256 manifest suite:** `ITFTraceFixture.load(module:slice:root:exportRoot:)` reads `<root>/<exportRoot>/<module>/<slice>/<module>-<slice>.manifest.json` (default `exportRoot: "Traces"`), verifies manifest identity, filename structure (`<module>-<slice>-seed-<s>-<seq>.itf.json`), non-emptiness, and exact lowercase SHA-256 digest of every trace file before decoding.

SHA-256 verification uses `CryptoKit` on Apple platforms and a built-in pure-Swift FIPS 180-4 implementation on Linux so the package stays dependency-free everywhere.

## Fail-Closed Guarantees

`quint-swift` refuses malformed traces, ambiguous states, and vacuous test runs rather than silently coercing or skipping data.

| Input or condition | Refusal error / behavior |
| --- | --- |
| Plain JSON number fractional or outside `[-(2^53 - 1), 2^53 - 1]` | `ITFDecodingError.nonBigintNumber(_)` |
| `{"#bigint": "..."}` outside `Int64.min...Int64.max` | `ITFDecodingError.integerOutOfRange(_)` |
| `{"#bigint": "..."}` not matching `[-][0-9]+` | `ITFDecodingError.malformed(_)` |
| `{"#unserializable": ...}` anywhere in trace | `ITFDecodingError.unserializable` |
| Duplicate key in `{"#map": [...]}` | `ITFDecodingError.duplicateMapKey(_)` |
| `null`, unknown `#` form, extra keys on `#` object, non-pair `#map` entry | `ITFDecodingError.malformed(_)` |
| Any state missing any variable declared in top-level `vars` | `ITFDecodingError.missingVariable(_, stateIndex:)` |
| `mbt::nondetPicks` encoding: `None` vs `Some(None)` vs absent | Three-way `[String: ITFValue?]` (`nil` absent, `.some(nil)` for `None`, `.some(v)` for `Some(v)`) |
| Anonymous step (`mbt::actionTaken` empty/absent) without opt-in `supportsStateDiffInference` | `QuintDriverError.anonymousAction(_)` |
| Duplicate fixture filenames in one `QuintReplay.run` | Failure in `QuintReplayReport.failures` |
| Zero fixtures, empty trace, or trace with zero transitions (`states.count < 2`) | `QuintReplayReport.passed == false` (anti-vacuity) |
| Manifest wrong `module`/`slice`, empty `files`, invalid filename, or SHA-256 mismatch | `ITFFixtureError` (`manifestIdentityMismatch`, `noTraces`, `unexpectedFileName`, `hashMismatch`) |

## Explicit Boundaries

- **`Int64` `#bigint` ceiling:** `#bigint` strings are decoded into Swift `Int64` (`-9223372036854775808` through `9223372036854775807`). Larger arbitrary-precision integers fail closed with `ITFDecodingError.integerOutOfRange` rather than truncating.
- **2-key `{tag, value}` variant rule:** Per ADR-015, any JSON object with exactly two keys `"tag"` (string) and `"value"` (any ITF value) decodes as `ITFValue.variant(tag:value:)`. A Quint record containing only those exact two fields with a string `tag` is indistinguishable on the wire and decodes as `.variant`.
- **Linear `#map` storage:** `ITFValue.map([ITFMapEntry])` stores ordered `[key, value]` entries to support arbitrary structured `ITFValue` keys without requiring `Hashable`. Duplicate-key rejection during decoding performs linear equality checks (`O(n^2)` in map size), which is intended for bounded model-checking traces rather than huge maps.

## Development

```sh
swift test
```

## License

MIT. See [`LICENSE`](LICENSE).
