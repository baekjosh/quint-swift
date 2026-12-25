# quint-swift

![Swift 6](https://img.shields.io/badge/Swift-6.0-F05138?logo=swift&logoColor=white)
![Platforms](https://img.shields.io/badge/Platforms-macOS%20%7C%20iOS%20%7C%20Linux-blue)
![Zero Dependencies](https://img.shields.io/badge/Dependencies-0-brightgreen)
![License: MIT](https://img.shields.io/badge/License-MIT-lightgrey)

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

    private var account: BankAccount

    init(initial: QuintStep) throws {
        let state = try Self.projection(of: initial)
        self.account = BankAccount(balance: state.balance, frozen: state.frozen)
    }

    mutating func apply(_ step: QuintStep) throws {
        switch step.actionTaken {
        case "deposit":
            account.deposit(try step.requireIntPick("depositAmount"))
        case "withdraw":
            account.withdraw(try step.requireIntPick("withdrawAmount"))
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
        try BankAccountState(
            balance: step.requireInt("balance"),
            frozen: step.requireBool("frozen")
        )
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

With Swift Testing:

```swift
import QuintSwift
import Testing

@Test func bankAccountConforms() throws {
    let fixture = try ITFTraceFixture.load(url: traceURL, seed: 42)
    let report = QuintReplay.run(BankAccountDriver.self, fixtures: [fixture])
    #expect(report.passed, "\(report.summary)")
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

- **Direct decode:** `ITFTrace.decode(from:)` and `ITFValue.decode(from:)` use a direct UTF-8 parser with no exception-driven `Codable` probing (`Decodable` via `JSONDecoder` is also supported).
- **Single file:** `ITFTraceFixture.load(url:seed:)` reads one `.itf.json` file directly.
- **In-memory:** `ITFTraceFixture.load(data:file:seed:)` decodes raw JSON `Data` (multiple fixtures with the default `"<memory>"` label do not collide).
- **SHA-256 manifest suite:** `ITFTraceFixture.load(for:root:exportRoot:)` or `ITFTraceFixture.load(module:slice:root:exportRoot:)` reads `<root>/<exportRoot>/<module>/<slice>/<module>-<slice>.manifest.json` (default `exportRoot: "Traces"`), validates path components, manifest identity, filename structure (`<module>-<slice>-seed-<s>-<seq>.itf.json` with ASCII digits), non-emptiness, and SHA-256 digest (case-insensitive 64-character hex) of every trace file before decoding.

Manifest schema (extra provenance keys are allowed and ignored):

```json
{
  "module": "BankAccount",
  "slice": "core",
  "files": [
    {
      "name": "BankAccount-core-seed-42-0.itf.json",
      "sha256": "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
    }
  ]
}
```

SHA-256 verification uses `CryptoKit` on Apple platforms and a built-in pure-Swift FIPS 180-4 implementation on Linux so the package stays dependency-free everywhere.

## Fail-Closed Guarantees

`quint-swift` refuses malformed traces, ambiguous states, and vacuous test runs rather than silently coercing or skipping data.

| Input or condition | Refusal error / behavior |
| --- | --- |
| Plain JSON number fractional or outside `[-(2^53 - 1), 2^53 - 1]` (including `1e400`) | `ITFDecodingError.nonBigintNumber(_)` |
| `{"#bigint": "..."}` outside `Int64.min...Int64.max` | `ITFDecodingError.integerOutOfRange(_)` |
| `{"#bigint": ...}` non-string or not matching `[-][0-9]+` | `ITFDecodingError.malformed(_)` |
| `{"#unserializable": ...}` anywhere in trace | `ITFDecodingError.unserializable` |
| Duplicate key in `{"#map": [...]}` (`O(n)` `Set` check) | `ITFDecodingError.duplicateMapKey(_)` |
| `null`, unknown `#` form, wrong `#tup`/`#set`/`#map` container, non-pair `#map` entry | `ITFDecodingError.malformed(_)` |
| Top-level `#meta` arbitrary JSON (`null`, floats, nested objects) | Decoded as `ITFMetaValue`; per-state `#meta` dropped |
| Out-of-bounds `loop` index (`loop < 0` or `loop >= states.count`) | `ITFDecodingError.malformed(_)` |
| Any state missing any variable declared in top-level `vars` | `ITFDecodingError.missingVariable(_, stateIndex:)` |
| `mbt::nondetPicks` `None` with non-unit payload (`value != {"#tup": []}`) | `ITFDecodingError.malformed(_)` |
| `mbt::nondetPicks` encoding: `None` vs `Some(None)` vs absent | Three-way `[String: ITFValue?]` (`nil` absent, `.some(nil)` for `None`, `.some(v)` for `Some(v)`) |
| Anonymous step (`mbt::actionTaken` empty/absent) without opt-in `supportsStateDiffInference` | `QuintDriverError.anonymousAction(_)` |
| Duplicate named fixture filenames in one `QuintReplay.run` | Failure in `QuintReplayReport.failures` |
| Zero fixtures, empty trace, or trace with zero transitions (`states.count < 2`) | `QuintReplayReport.passed == false` (anti-vacuity; 1 root-cause failure on invalid single trace) |
| Manifest invalid `module`/`slice` path component, wrong identity, empty `files`, invalid filename/seed, or SHA-256 mismatch | `ITFFixtureError` (`invalidPathComponent`, `manifestIdentityMismatch`, `noTraces`, `unexpectedFileName`, `hashMismatch`) |

## Explicit Boundaries

- **`Int64` `#bigint` ceiling:** `#bigint` strings are decoded into Swift `Int64` (`-9223372036854775808` through `9223372036854775807`). Larger arbitrary-precision integers fail closed with `ITFDecodingError.integerOutOfRange` rather than truncating.
- **2-key `{tag, value}` variant rule:** Per ADR-015, any JSON object with exactly two keys `"tag"` (string) and `"value"` (any ITF value) decodes as `ITFValue.variant(tag:value:)`. A Quint record containing only those exact two fields with a string `tag` is indistinguishable on the wire and decodes as `.variant`.
- **Ordered `#map` representation:** `ITFValue.map([ITFMapEntry])` preserves wire order for arbitrary `Hashable` `ITFValue` keys while enforcing `O(n)` duplicate-key rejection at decode time.
- **Synchronous `QuintDriver`:** `QuintDriver.apply(_:)` is synchronous (`mutating func apply(_:) throws`). Systems with asynchronous boundaries should drive a synchronous core or bridge actor/async work deterministically inside the driver.

## Development

```sh
swift test -Xswiftc -warnings-as-errors
swift build -c release
```

## License

MIT. See [`LICENSE`](LICENSE).
