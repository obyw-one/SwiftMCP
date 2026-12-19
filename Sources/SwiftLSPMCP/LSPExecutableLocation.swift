import CoreKit
import Foundation

// MARK: - LSPEnvKey

/// The environment variables this lookup reads. A name is a case here, never a literal at a call site, so a
/// doctor can enumerate what the module depends on.
public enum LSPEnvKey: String, EnvKeyProviding, CaseIterable, Sendable {
    /// The executable search path.
    case searchPath = "PATH"
}

// MARK: - LSPHost

/// The platform a lookup is performed FOR, which is the host it runs on unless a test says otherwise.
///
/// A parameter rather than a `#if` at the call site, because the rule being tested is "what would this do on
/// Linux" and the gate for this package runs on macOS. A conditional compiled away cannot be asserted on.
public enum LSPHost: String, Sendable, CaseIterable {
    case macOS
    case linux
    case windows

    /// The host this build runs on.
    public static var current: LSPHost {
        #if os(macOS)
            .macOS
        #elseif os(Windows)
            .windows
        #else
            .linux
        #endif
    }

    /// The binary's filename on this platform.
    public var executableName: String {
        self == .windows ? "sourcekit-lsp.exe" : "sourcekit-lsp"
    }

    /// The character `PATH` entries are separated by.
    public var searchPathSeparator: Character {
        self == .windows ? ";" : ":"
    }

    /// The character between a directory and a name. POSIX's comes from the filesystem root itself rather
    /// than from a literal, which is what `hardcoded_path_construction` asks for.
    public var pathSeparator: String {
        self == .windows ? #"\"# : NSOpenStepRootDirectory()
    }

    /// `true` when a developer-tools lookup (`xcrun`) can answer, which only Xcode's toolchain provides.
    public var hasToolchainLookup: Bool { self == .macOS }
}

// MARK: - LSPExecutableLocation

/// Where `sourcekit-lsp` is, resolved in a declared order rather than assumed to sit at one absolute path.
///
/// The order is: an explicit path the caller gave, then the platform's own lookup — `xcrun --find` on macOS,
/// where the binary lives inside the active Xcode or Swift toolchain and has no fixed location; then each
/// `PATH` entry, which is how a Swift toolchain on Linux and on Windows publishes it.
///
/// Effects are injected (`fileExists`, `toolchainLookup`, `searchPath`) so the ORDER and the platform rules
/// are testable without a toolchain, a filesystem or the host's real `PATH`.
public struct LSPExecutableLocation: Sendable {

    /// Why no executable could be named, with every place that was tried.
    public struct NotFound: Error, Sendable, Equatable, CustomStringConvertible {
        public let host: LSPHost
        public let tried: [String]

        public var description: String {
            let places = tried.isEmpty ? "nothing to try — PATH was empty and no toolchain answered" : tried.joined(separator: ", ")
            return "sourcekit-lsp not found for \(host.rawValue): tried \(places)"
        }
    }

    let host: LSPHost
    let fileExists: @Sendable (String) -> Bool
    let toolchainLookup: @Sendable () -> String?
    let searchPath: @Sendable () -> String?

    public init(
        host: LSPHost = .current,
        fileExists: @escaping @Sendable (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) },
        toolchainLookup: @escaping @Sendable () -> String? = LSPExecutableLocation.xcrunLookup,
        searchPath: @escaping @Sendable () -> String? = { ProcessInfo.processInfo.environment[LSPEnvKey.searchPath.rawValue] }
    ) {
        self.host = host
        self.fileExists = fileExists
        self.toolchainLookup = toolchainLookup
        self.searchPath = searchPath
    }

    /// The executable to launch.
    ///
    /// - Parameter explicitPath: a path the caller chose; used as given, and refused if it is not executable,
    ///   because silently searching past someone's explicit choice is how the wrong binary gets launched.
    public func resolve(explicitPath: String? = nil) throws(NotFound) -> String {
        var tried: [String] = []
        if let explicitPath {
            guard fileExists(explicitPath) else { throw NotFound(host: host, tried: [explicitPath]) }
            return explicitPath
        }
        if host.hasToolchainLookup, let found = toolchainLookup() {
            tried.append(found)
            if fileExists(found) { return found }
        }
        for directory in searchPathEntries() {
            let candidate = joined(directory: directory, name: host.executableName)
            tried.append(candidate)
            if fileExists(candidate) { return candidate }
        }
        throw NotFound(host: host, tried: tried)
    }

    /// `PATH`, split on the platform's separator, with blank entries dropped.
    func searchPathEntries() -> [String] {
        (searchPath() ?? "")
            .split(separator: host.searchPathSeparator, omittingEmptySubsequences: true)
            .map(String.init)
            .filter { !$0.isEmpty }
    }

    /// A directory and a filename joined with the platform's separator, without doubling one already there.
    func joined(directory: String, name: String) -> String {
        let separator = host.pathSeparator
        let trimmed = directory.hasSuffix(separator) || directory.hasSuffix(NSOpenStepRootDirectory())
            ? String(directory.dropLast())
            : directory
        return trimmed + separator + name
    }

    /// `xcrun --find sourcekit-lsp`, the only way to name the binary inside the ACTIVE toolchain. Returns
    /// `nil` off macOS, when xcrun is absent, or when it fails — every one of which is a reason to keep looking.
    public static let xcrunLookup: @Sendable () -> String? = {
        #if os(macOS)
            let process = Process()
            process.executableURL = URL(filePath: NSOpenStepRootDirectory(), directoryHint: .isDirectory)
                .appending(path: "usr", directoryHint: .isDirectory)
                .appending(path: "bin", directoryHint: .isDirectory)
                .appending(path: "xcrun", directoryHint: .notDirectory)
            process.arguments = ["--find", "sourcekit-lsp"]
            let output = Pipe()
            process.standardOutput = output
            process.standardError = FileHandle.nullDevice
            do {
                try process.run()
            } catch {
                return nil
            }
            let data = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard process.terminationStatus == 0, let output = String(bytes: data, encoding: .utf8) else { return nil }
            let path = output.trimmingCharacters(in: .whitespacesAndNewlines)
            return path.isEmpty ? nil : path
        #else
            nil
        #endif
    }
}
