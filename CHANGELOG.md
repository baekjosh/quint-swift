# Changelog

All notable changes to `quint-swift` are documented in this file.

## [Unreleased]

### Added

- ADR-015 ITF value and trace decoder (`ITFValue`, `ITFMetaValue`, `ITFTrace`, `ITFMapEntry`, `ITFDecodingError`) with both fast direct UTF-8 decoding (`ITFTrace.decode(from:)`, `ITFValue.decode(from:)`) and `Decodable` support.
- `Hashable`, `CustomStringConvertible`, and typed accessors on `ITFValue` and `ITFMetaValue`, plus `O(n)` `Set`-backed `#map` duplicate-key rejection.
- `ITFTrace.params` decoding, arbitrary JSON top-level `#meta`, and `loop` bounds validation.
- Quint `--mbt` step splitting (`QuintStep`) with three-way `mbt::nondetPicks` decoding, strict unit-tuple `None` validation, and typed `require*`/`optionalPick` accessors.
- Model-based test runner (`QuintDriver`, `QuintReplay`, `QuintReplayReport`, `QuintReplayFailure`, `QuintDriverError`) with anti-vacuity checks, witness state-diff inference opt-in, and configurable reproduction commands.
- Trace fixture loaders (`ITFTraceFixture`): single-file, in-memory, and SHA-256 manifest suites with path-component validation, `CryptoKit` acceleration on Apple platforms, and pure-Swift FIPS 180-4 SHA-256 on Linux.
- End-to-end `Examples/BankAccount.qnt` specification with a real Quint 0.33.0 `--mbt` trace fixture and conformance/divergence test suite.
