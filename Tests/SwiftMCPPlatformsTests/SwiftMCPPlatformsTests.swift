import Foundation
import SwiftMCPCore
import Testing

/// W1 of spec f8a3c2d9: the package declares every platform of the matrix, the process dependency is confined to
/// the two platforms that have processes, and the transport seam names nothing Apple-only. The suite reads the
/// manifest and the sources; it builds nothing and reaches no network.
@Suite("SwiftMCP on every platform")
struct SwiftMCPPlatformsTests {

    /// The package root is the directory the runner was started in, proven by the manifest sitting in it.
    static let packageRoot: URL = {
        let cwd = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        precondition(
            FileManager.default.fileExists(atPath: cwd.appending(path: "Package.swift").path),
            "no Package.swift in \(cwd.path): run this suite through `kagami test --scope SwiftMCPPlatforms`")
        return cwd
    }()

    static func read(_ relative: String...) throws -> String {
        var url = packageRoot
        for part in relative { url = url.appending(path: part) }
        return try String(contentsOf: url, encoding: .utf8)
    }

    static func manifest() throws -> String { try read("Package.swift") }

    /// The public types declared INSIDE a `#if os(macOS) || os(Linux)` region of one file.
    ///
    /// Depth is tracked because a file may hold a guarded region and portable declarations
    /// outside it — LSPClient.swift guards an import at lines 5-7 and declares three portable
    /// types below. Treating the whole file as guarded produced four false offenders.
    static let guardToken = "#if os(macOS) || os(Linux)"

    static func typesDeclaredInsideGuard(of text: String) -> [String] {
        guard text.contains(guardToken) else { return [] }
        let prefixes = ["public struct ", "public enum ", "public final class ", "public actor "]
        var found: [String] = []
        var depth = 0
        var insideGuard = false

        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("#if") {
                depth += 1
                if trimmed == guardToken { insideGuard = true }
            } else if trimmed.hasPrefix("#endif") {
                depth = max(0, depth - 1)
                if depth == 0 { insideGuard = false }
            }
            guard insideGuard, let prefix = prefixes.first(where: { trimmed.hasPrefix($0) }) else { continue }
            let name = trimmed.dropFirst(prefix.count).prefix { $0.isLetter || $0.isNumber || $0 == "_" }
            if name.count > 2 { found.append(String(name)) }
        }
        return found
    }

    static func swiftFiles(under directory: String) -> [URL] {
        let root = packageRoot.appending(path: directory)
        guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil) else { return [] }
        return walker.compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
    }

    // MARK: - T-09

    @Test("T-09 the package declares the whole matrix and confines the process dependency to macOS and Linux")
    func manifestDeclaresTheMatrix() throws {
        let manifest = try Self.manifest()
        for floor in [".macOS(.v14)", ".iOS(.v17)", ".tvOS(.v18)", ".visionOS(.v2)", ".watchOS(.v10)"] {
            #expect(manifest.contains(floor), "the package must declare \(floor)")
        }
        let shellKitLines = manifest.split(separator: "\n").filter { $0.contains("name: \"ShellKit\"") && $0.contains(".product(") }
        #expect(!shellKitLines.isEmpty, "no ShellKit product dependency found to check")
        for line in shellKitLines {
            #expect(line.contains("condition: .when(platforms: [.macOS, .linux])"),
                    "the ShellKit product must be conditioned to macOS and Linux: \(line.trimmingCharacters(in: .whitespaces))")
        }
    }

    // MARK: - T-10

    @Test("T-10 no process construction outside the one guarded file")
    func processIsConfinedToItsGuardedFile() throws {
        let guardedFile = "MCPChildProcess.swift"
        var offenders: [String] = []
        for file in Self.swiftFiles(under: "Sources") where file.lastPathComponent != guardedFile {
            let text = try String(contentsOf: file, encoding: .utf8)
            let code = text.split(separator: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
            if code.contains(where: { $0.contains("Foundation.Process(") || $0.contains("= Process(") || $0.contains("try Process(") }) {
                offenders.append(file.lastPathComponent)
            }
        }
        #expect(offenders.isEmpty, "process construction belongs in \(guardedFile) only, found it in \(offenders)")

        let guarded = try Self.read("Sources", "SwiftMCPClient", guardedFile)
        #expect(guarded.contains("#if os(macOS) || os(Linux)"),
                "\(guardedFile) must be guarded, or it breaks the iOS, tvOS and visionOS builds")
    }

    // MARK: - T-11

    @Test("T-11 the macOS suites keep their registered floors")
    func macOSSuitesUnchanged() throws {
        let scopes = try Self.read(".kagami", "scopes.override.toml")
        for scope in ["SwiftMCPCore", "SwiftMCPServer", "SwiftMCPConfig"] {
            #expect(scopes.contains("name = \"\(scope)\""), "scope \(scope) must stay registered")
        }
        // WHY: assignments only, because the file's own header mentions the key in prose.
        let floors = scopes.split(separator: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { $0.hasPrefix("expected_test_min") && $0.contains("=") }
        #expect(floors.count >= 4, "every scope keeps a floor; found \(floors.count)")
        for floor in floors {
            let value = Int(floor.split(separator: "=").last?.trimmingCharacters(in: .whitespaces) ?? "") ?? 0
            #expect(value > 0, "a floor of 0 gates nothing: \(floor)")
        }
    }

    // MARK: - T-11a

    @Test("T-11a the transport seam names no Apple-only symbol, so Linux and tvOS compile it")
    func seamIsPortable() throws {
        let seam = try Self.read("Sources", "SwiftMCPCore", "MCPHTTPTransport.swift")
        let appleOnly = ["import Darwin", "import AppKit", "import UIKit", "import Combine", "URLSession",
                         "NSApplication", "CFRunLoop", "SecTrust", "import CoreFoundation",]
        let found = appleOnly.filter { symbol in
            seam.split(separator: "\n")
                .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
                .contains { $0.contains(symbol) }
        }
        #expect(found.isEmpty, "the seam must stay portable; found \(found)")
        #expect(seam.contains("public protocol MCPHTTPTransport"), "the seam declares the protocol")

        // WHY: the consumer target is what proves linkage per platform in the pipeline.
        let consumer = try Self.read("Sources", "SwiftMCPConsumer", "SwiftMCPConsumer.swift")
        #expect(consumer.contains("MCPHTTPRequest"), "the consumer must name the public surface it proves")
    }

    // MARK: - T-12

    /// A type declared inside a `#if os(macOS) || os(Linux)` file does not exist on the other
    /// platforms, so any file naming it must carry the same guard. Without this, the package
    /// still DECLARES iOS, tvOS, visionOS and watchOS and no longer builds for them — which is
    /// how 0.16.0 through 0.19.0 shipped: `MCPRequestAuthorization.swift` was added on
    /// 2026-12-24, five days after the matrix was last proven, naming `StreamableRequestHead`
    /// without the guard that type lives behind. Nothing compiled the package off macOS, so
    /// four releases went out unbuildable on every platform but macOS and Linux.
    ///
    /// This reads source, not builds, so it costs nothing and runs on macOS where the guarded
    /// code is the branch that DOES compile.
    ///
    /// Depth is tracked rather than asking whether the file contains a guard at all: a file may
    /// hold a guarded region AND portable declarations outside it. LSPClient.swift guards an
    /// import at lines 5-7 and declares three portable types below, and the first version of
    /// this test called all three platform-bound — four false offenders, red even WITH the fix.
    /// Only a declaration inside the region is platform-bound.
    @Test("T-12 every consumer of a macOS/Linux-only type carries the same guard")
    func guardedTypesHaveGuardedConsumers() throws {
        var guardedTypes: [String: String] = [:]
        var fileText: [URL: String] = [:]

        for file in Self.swiftFiles(under: "Sources") {
            let text = try String(contentsOf: file, encoding: .utf8)
            fileText[file] = text
            for name in Self.typesDeclaredInsideGuard(of: text) {
                guardedTypes[name] = file.lastPathComponent
            }
        }
        #expect(!guardedTypes.isEmpty, "no guarded public types found — the scan is broken, not the sources")

        var offenders: [String] = []
        for (file, text) in fileText where !text.contains(Self.guardToken) {
            let code = text.split(separator: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
            for (type, declaredIn) in guardedTypes where declaredIn != file.lastPathComponent {
                if code.contains(where: { $0.contains(type) }) {
                    offenders.append("\(file.lastPathComponent) names \(type) (guarded in \(declaredIn)) without the guard")
                }
            }
        }
        #expect(offenders.isEmpty, "unguarded consumers of macOS/Linux-only types:\n\(offenders.joined(separator: "\n"))")
    }
}
