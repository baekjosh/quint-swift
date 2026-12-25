import Foundation

/// One ITF trace fixture together with its file label and optional RNG seed.
public struct ITFTraceFixture: Equatable, Sendable {
    /// Default relative export root searched by manifest-backed `load(...)` calls.
    public static let defaultExportRoot = "Traces"
    /// Synthetic file label used by `load(data:file:seed:)` when no file name is supplied.
    public static let inMemoryFileLabel = "<memory>"

    /// File name or label shown in replay diagnostics.
    public let file: String
    /// Optional RNG seed that generated `trace`.
    public let seed: UInt64?
    /// Decoded ADR-015 trace.
    public let trace: ITFTrace

    public init(file: String, seed: UInt64? = nil, trace: ITFTrace) {
        self.file = file
        self.seed = seed
        self.trace = trace
    }

    /// Loads a single `.itf.json` trace from `url`.
    public static func load(url: URL, seed: UInt64? = nil) throws -> ITFTraceFixture {
        let data = try Data(contentsOf: url)
        return try load(data: data, file: url.lastPathComponent, seed: seed)
    }

    /// Decodes a single ITF trace from in-memory JSON `data`.
    public static func load(
        data: Data,
        file: String = ITFTraceFixture.inMemoryFileLabel,
        seed: UInt64? = nil
    ) throws -> ITFTraceFixture {
        let trace = try ITFTrace.decode(from: data)
        return ITFTraceFixture(file: file, seed: seed, trace: trace)
    }

    /// Loads manifest-backed fixtures for `driver.module` and `driver.slice`.
    public static func load<D: QuintDriver>(
        for driver: D.Type,
        root: URL,
        exportRoot: String = ITFTraceFixture.defaultExportRoot
    ) throws -> [ITFTraceFixture] {
        try load(module: D.module, slice: D.slice, root: root, exportRoot: exportRoot)
    }

    /// Loads `<root>/<exportRoot>/<module>/<slice>/<module>-<slice>.manifest.json` and every trace it
    /// lists, refusing invalid path components, a manifest for another module/slice, a manifest
    /// listing zero files, a file name outside `<module>-<slice>-seed-<s>-<seq>.itf.json`, and any
    /// SHA-256 mismatch.
    public static func load(
        module: String,
        slice: String,
        root: URL,
        exportRoot: String = ITFTraceFixture.defaultExportRoot
    ) throws -> [ITFTraceFixture] {
        try validatePathComponent(module, label: "module")
        try validatePathComponent(slice, label: "slice")

        let directory = root
            .appendingPathComponent(exportRoot, isDirectory: true)
            .appendingPathComponent(module, isDirectory: true)
            .appendingPathComponent(slice, isDirectory: true)
        let manifestName = "\(module)-\(slice).manifest.json"
        let manifestData = try Data(contentsOf: directory.appendingPathComponent(manifestName))
        let manifest = try JSONDecoder().decode(ITFFixtureManifest.self, from: manifestData)
        guard manifest.module == module, manifest.slice == slice else {
            throw ITFFixtureError.manifestIdentityMismatch(
                expected: "\(module)/\(slice)",
                actual: "\(manifest.module)/\(manifest.slice)"
            )
        }
        guard !manifest.files.isEmpty else {
            throw ITFFixtureError.noTraces(manifest: manifestName)
        }

        return try manifest.files.map { entry in
            let seed = try parseSeed(of: entry.name, module: module, slice: slice)
            let data = try Data(contentsOf: directory.appendingPathComponent(entry.name))
            let expectedHex = entry.sha256.lowercased()
            guard expectedHex.count == 64,
                  isASCIIHex(expectedHex),
                  SHA256Digest.hex(of: data) == expectedHex
            else {
                throw ITFFixtureError.hashMismatch(file: entry.name)
            }
            return ITFTraceFixture(
                file: entry.name,
                seed: seed,
                trace: try ITFTrace.decode(from: data)
            )
        }
    }

    private static func validatePathComponent(_ value: String, label: String) throws {
        guard !value.isEmpty,
              value != ".",
              value != "..",
              !value.contains("/"),
              !value.contains("\\"),
              !value.contains(".."),
              !value.contains("\0")
        else {
            throw ITFFixtureError.invalidPathComponent(label: label, value: value)
        }
    }

    /// Parses `<module>-<slice>-seed-<s>-<seq>.itf.json` where `<s>` and `<seq>` are ASCII digits.
    private static func parseSeed(of name: String, module: String, slice: String) throws -> UInt64 {
        let prefix = "\(module)-\(slice)-seed-"
        let suffix = ".itf.json"
        guard name.hasPrefix(prefix), name.hasSuffix(suffix) else {
            throw ITFFixtureError.unexpectedFileName(name)
        }
        let middle = name.dropFirst(prefix.count).dropLast(suffix.count)
        let parts = middle.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 2,
              isASCIIDigits(parts[0]),
              isASCIIDigits(parts[1]),
              let seed = UInt64(parts[0]),
              UInt64(parts[1]) != nil
        else {
            throw ITFFixtureError.unexpectedFileName(name)
        }
        return seed
    }

    private static func isASCIIDigits(_ value: Substring) -> Bool {
        !value.isEmpty && value.utf8.allSatisfy { $0 >= 0x30 && $0 <= 0x39 }
    }

    private static func isASCIIHex(_ value: String) -> Bool {
        value.utf8.allSatisfy { ($0 >= 0x30 && $0 <= 0x39) || ($0 >= 0x61 && $0 <= 0x66) }
    }
}

/// Closed refusal vocabulary of `ITFTraceFixture.load(module:slice:root:exportRoot:)`.
public enum ITFFixtureError: Error, Equatable, Sendable, CustomStringConvertible, LocalizedError {
    /// The manifest listed zero trace files.
    case noTraces(manifest: String)
    /// A trace file's SHA-256 digest did not match the 64-character hex digest in the manifest.
    case hashMismatch(file: String)
    /// A manifest file entry did not match `<module>-<slice>-seed-<s>-<seq>.itf.json`.
    case unexpectedFileName(String)
    /// The manifest's `module`/`slice` fields did not match the requested identity.
    case manifestIdentityMismatch(expected: String, actual: String)
    /// A `module` or `slice` argument was empty or contained path-traversal characters.
    case invalidPathComponent(label: String, value: String)

    public var description: String {
        switch self {
        case .noTraces(let manifest):
            return "manifest \"\(manifest)\" lists zero trace files"
        case .hashMismatch(let file):
            return "SHA-256 mismatch for trace fixture \"\(file)\""
        case .unexpectedFileName(let name):
            return "unexpected trace fixture file name \"\(name)\""
        case .manifestIdentityMismatch(let expected, let actual):
            return "manifest identity mismatch: expected \(expected), got \(actual)"
        case .invalidPathComponent(let label, let value):
            return "invalid \(label) path component \"\(value)\""
        }
    }

    public var errorDescription: String? { description }
}

/// The fields of a trace fixture manifest the loader needs; extra provenance keys are ignored.
private struct ITFFixtureManifest: Decodable {
    struct Entry: Decodable {
        let name: String
        let sha256: String
    }

    let module: String
    let slice: String
    let files: [Entry]
}
