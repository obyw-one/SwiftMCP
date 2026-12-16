import Foundation
import Testing
import ToonFormat

// MARK: - ToonPackageFixture

/// One `encode` case of the TOON specification's conformance corpus, as the `toon-format/toon-swift`
/// package ships it.
struct ToonPackageFixture: Sendable, CustomTestStringConvertible {

    /// The file inside the corpus's `encode` directory, such as `arrays-tabular.json`.
    let file: String
    /// Position in that file's `tests` array. The corpus README says `name` is prose, so a case is
    /// identified by file and index.
    let index: Int
    let name: String
    let input: TOONValue
    /// The text the encoder owes, absent when the case expects a refusal.
    let expected: String?
    let shouldError: Bool
    let delimiter: TOONEncoder.Delimiter
    let indentSize: Int

    var id: String { "\(file)#\(index)" }
    var testDescription: String { "\(id) — \(name)" }
}

// MARK: - ToonPackageFixtures

/// Loads the conformance corpus FROM THE RESOLVED DEPENDENCY, never from a copy.
///
/// The spec requires the fixtures to be the package's own — `Tests/ToonFormatTests/Fixtures`, taken from
/// `toon-format/spec` v4.1.1 and pinned by its `PROVENANCE.json`. A copy in this repository would freeze at
/// the day it was taken and would keep passing after the dependency moved, which is the failure the
/// requirement exists to prevent. The corpus therefore comes out of the SwiftPM checkout, and the reader
/// FAILS rather than skips when it cannot be found: a conformance suite that quietly runs zero cases is a
/// false green.
enum ToonPackageFixtures {

    /// Override for a layout the search below does not know.
    static let pathVariable = "TOON_SWIFT_FIXTURES"

    /// What the checkout's own suite declares for the encode side. A floor, asserted by the suite, so a
    /// truncated or stale checkout cannot pass by running a handful of cases.
    static let expectedEncodeCaseCount = 179

    static let encode: Result<[ToonPackageFixture], Failure> = load()

    /// The cases, for `@Test(arguments:)`, which cannot take a throwing collection. Empty when the corpus
    /// failed to load — which `corpusLoads()` turns into a failure, since an empty argument list would
    /// otherwise report success.
    static var cases: [ToonPackageFixture] {
        switch encode {
        case .success(let cases): cases
        case .failure: []
        }
    }

    /// The provenance the corpus was taken under, for the test that pins it.
    static let provenance: Result<[String: String], Failure> = loadProvenance()

    enum Failure: Error, CustomStringConvertible {
        case corpusNotFound([String])
        case unreadable(String, String)

        var description: String {
            switch self {
            case .corpusNotFound(let searched):
                return """
                    The toon-swift conformance corpus was not found. Resolve the package \
                    (`swift package resolve`) or set \(ToonPackageFixtures.pathVariable) to the directory \
                    holding `encode/` and `PROVENANCE.json`. Searched: \(searched.joined(separator: ", "))
                    """
            case .unreadable(let file, let reason):
                return "\(file) could not be read: \(reason)"
            }
        }
    }

    // MARK: Locating the checkout

    /// Directories that may hold `Tests/ToonFormatTests/Fixtures`, most specific first.
    ///
    /// The search starts at the TEST BUNDLE and walks up, because the scratch directory is not always
    /// `<repo>/.build`: a runner may pass `--scratch-path`, and the bundle always sits inside whichever one
    /// built it, with SwiftPM's `checkouts` directory a few levels above. Counting components off the source
    /// tree would answer for one layout only.
    private static func candidates() -> [URL] {
        var found: [URL] = []
        if let override = ProcessInfo.processInfo.environment[pathVariable], !override.isEmpty {
            found.append(URL(fileURLWithPath: override))
        }
        let corpus = ["toon-swift", "Tests", "ToonFormatTests", "Fixtures"]
        var directory = Bundle.module.bundleURL.deletingLastPathComponent()
        while directory.pathComponents.count > 1 {
            for checkouts in [["checkouts"], [".build", "checkouts"]] {
                found.append((checkouts + corpus).reduce(directory) { $0.appending(path: $1) })
            }
            directory = directory.deletingLastPathComponent()
        }
        return found
    }

    private static func directory() -> Result<URL, Failure> {
        let searched = candidates()
        for candidate in searched
        where FileManager.default.fileExists(atPath: candidate.appending(path: "encode").path) {
            return .success(candidate)
        }
        return .failure(.corpusNotFound(searched.map(\.path)))
    }

    // MARK: Loading

    private static func loadProvenance() -> Result<[String: String], Failure> {
        directory().flatMap { root in
            let url = root.appending(path: "PROVENANCE.json")
            do {
                let data = try Data(contentsOf: url)
                guard case .object(let object) = try OrderedJSONReader.read(data) else {
                    return .failure(.unreadable("PROVENANCE.json", "not a JSON object"))
                }
                return .success(
                    object.keys.reduce(into: [:]) { out, key in
                        if case .string(let text)? = object[key] { out[key] = text }
                    })
            } catch {
                return .failure(.unreadable("PROVENANCE.json", "\(error)"))
            }
        }
    }

    private static func load() -> Result<[ToonPackageFixture], Failure> {
        directory().flatMap { root in
            let encodeDirectory = root.appending(path: "encode")
            let files: [URL]
            do {
                files = try FileManager.default
                    .contentsOfDirectory(at: encodeDirectory, includingPropertiesForKeys: nil)
                    .filter { $0.pathExtension == "json" }
                    .sorted { $0.lastPathComponent < $1.lastPathComponent }
            } catch {
                return .failure(.unreadable(encodeDirectory.path, "\(error)"))
            }
            var cases: [ToonPackageFixture] = []
            for file in files {
                do {
                    cases += try fixtures(in: file, named: file.lastPathComponent)
                } catch {
                    return .failure(.unreadable(file.lastPathComponent, "\(error)"))
                }
            }
            return .success(cases)
        }
    }

    private static func fixtures(in url: URL, named name: String) throws -> [ToonPackageFixture] {
        guard case .object(let root) = try OrderedJSONReader.read(try Data(contentsOf: url)),
            case .array(let tests)? = root["tests"]
        else {
            throw OrderedJSONReader.ParseError(message: "no `tests` array", offset: 0)
        }
        return try tests.enumerated().map { index, entry in
            guard case .object(let test) = entry,
                case .string(let name)? = test["name"],
                let input = test["input"]
            else {
                    throw OrderedJSONReader.ParseError(message: "\(name)#\(index) is malformed", offset: 0)
            }
            var expected: String?
            if case .string(let text)? = test["expected"] { expected = text }
            var shouldError = false
            if case .bool(let flag)? = test["shouldError"] { shouldError = flag }

            var delimiter = TOONEncoder.Delimiter.comma
            var indentSize = 2
            if case .object(let options)? = test["options"] {
                if case .string(let raw)? = options["delimiter"], let parsed = TOONEncoder.Delimiter(rawValue: raw) {
                    delimiter = parsed
                }
                if case .int(let size)? = options["indentSize"] { indentSize = Int(size) }
            }

            return ToonPackageFixture(
                file: name,
                index: index,
                name: name,
                input: input,
                expected: expected,
                shouldError: shouldError,
                delimiter: delimiter,
                indentSize: indentSize)
        }
    }
}
