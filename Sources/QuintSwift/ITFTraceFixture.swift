import Foundation

/// One ITF trace fixture together with its file label and optional RNG seed.
public struct ITFTraceFixture: Equatable, Sendable {
    public static let defaultExportRoot = "Traces"

    public let file: String
    public let seed: UInt64?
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
        file: String = "<memory>",
        seed: UInt64? = nil
    ) throws -> ITFTraceFixture {
        let trace = try JSONDecoder().decode(ITFTrace.self, from: data)
        return ITFTraceFixture(file: file, seed: seed, trace: trace)
    }

    /// Loads `<root>/<exportRoot>/<module>/<slice>/<module>-<slice>.manifest.json` and every trace it
    /// lists, refusing a manifest for another module/slice, a manifest listing zero files, a file
    /// name outside `<module>-<slice>-seed-<s>-<seq>.itf.json`, and any SHA-256 mismatch.
    public static func load(
        module: String,
        slice: String,
        root: URL,
        exportRoot: String = ITFTraceFixture.defaultExportRoot
    ) throws -> [ITFTraceFixture] {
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

        let decoder = JSONDecoder()
        return try manifest.files.map { entry in
            let seed = try parseSeed(of: entry.name, module: module, slice: slice)
            let data = try Data(contentsOf: directory.appendingPathComponent(entry.name))
            let digest = SHA256Digest.hex(of: data)
            guard digest == entry.sha256.lowercased() else {
                throw ITFFixtureError.hashMismatch(file: entry.name)
            }
            return ITFTraceFixture(
                file: entry.name,
                seed: seed,
                trace: try decoder.decode(ITFTrace.self, from: data)
            )
        }
    }

    /// Parses `<module>-<slice>-seed-<s>-<seq>.itf.json`.
    private static func parseSeed(of name: String, module: String, slice: String) throws -> UInt64 {
        let prefix = "\(module)-\(slice)-seed-"
        let suffix = ".itf.json"
        guard name.hasPrefix(prefix), name.hasSuffix(suffix) else {
            throw ITFFixtureError.unexpectedFileName(name)
        }
        let middle = name.dropFirst(prefix.count).dropLast(suffix.count)
        let parts = middle.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 2,
              let seed = UInt64(parts[0]),
              UInt64(parts[1]) != nil
        else {
            throw ITFFixtureError.unexpectedFileName(name)
        }
        return seed
    }
}

/// Closed refusal vocabulary of `ITFTraceFixture.load(module:slice:root:exportRoot:)`.
public enum ITFFixtureError: Error, Equatable, Sendable {
    case noTraces(manifest: String)
    case hashMismatch(file: String)
    case unexpectedFileName(String)
    case manifestIdentityMismatch(expected: String, actual: String)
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
