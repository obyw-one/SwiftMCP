import enum CoreKit.PathSeparator
import Foundation
import Testing

@testable import SwiftLSPMCP

// MARK: - LSPExecutableLocationTests

/// The lookup is asked what it would do on each platform, from whichever platform the suite runs on.
///
/// ``LSPHost`` is a parameter precisely so these hold on the macOS gate: a `#if os(Linux)` branch compiled
/// away cannot be asserted on, and this package has no Linux runner. The effects are injected, so nothing
/// here needs a toolchain, a `PATH` or a file.
///
/// No fixture spells a path as a literal either — `hardcoded_path_construction` applies to tests, and a
/// composed fixture is also the only way the Windows cases can be written on a Unix host.
@Suite("sourcekit-lsp is found by platform, not assumed at one absolute path")
struct LSPExecutableLocationTests {

    /// A POSIX path from its components, rooted at the filesystem root.
    ///
    /// The LAST component is hinted `.notDirectory`, so the rendered path carries no trailing separator.
    /// With every component hinted `.isDirectory` these fixtures rendered as `/opt/bin/sourcekit-lsp/` and
    /// matched nothing the locator builds — four tests failed on the helper, not on the code under test.
    private func unix(_ components: String...) -> String {
        let root = URL(filePath: PathSeparator.posix.rawValue, directoryHint: .isDirectory)
        return components.enumerated().reduce(root) { url, pair in
            url.appending(
                path: pair.element,
                directoryHint: pair.offset == components.count - 1 ? .notDirectory : .isDirectory)
        }.path(percentEncoded: false)
    }

    /// A Windows path from a drive letter and its components.
    private func windows(drive: String, _ components: String...) -> String {
        ([drive + ":"] + components).joined(separator: LSPHost.windows.pathSeparator)
    }

    /// `PATH` as the given platform spells it.
    private func searchPath(_ host: LSPHost, _ entries: String...) -> String {
        entries.joined(separator: String(host.searchPathSeparator))
    }

    /// A locator over a fixed set of executable paths and a fixed `PATH`.
    private func locator(
        host: LSPHost,
        executables: Set<String> = [],
        path: String? = nil,
        toolchain: String? = nil
    ) -> LSPExecutableLocation {
        LSPExecutableLocation(
            host: host,
            fileExists: { executables.contains($0) },
            toolchainLookup: { toolchain },
            searchPath: { path })
    }

    @Test("on Linux the binary is found by walking PATH")
    func linuxFindsOnPath() throws {
        let toolchainBin = unix("opt", "swift", "usr", "bin")
        let binary = unix("opt", "swift", "usr", "bin", "sourcekit-lsp")
        let found = try locator(
            host: .linux,
            executables: [binary],
            path: searchPath(.linux, unix("usr", "local", "bin"), toolchainBin, unix("usr", "bin"))
        ).resolve()
        #expect(found == binary)
    }

    @Test("on Linux PATH order decides, so the first match wins")
    func linuxHonoursPathOrder() throws {
        let preferred = unix("opt", "swift", "usr", "bin", "sourcekit-lsp")
        let other = unix("usr", "bin", "sourcekit-lsp")
        let found = try locator(
            host: .linux,
            executables: [preferred, other],
            path: searchPath(.linux, unix("opt", "swift", "usr", "bin"), unix("usr", "bin"))
        ).resolve()
        #expect(found == preferred)
    }

    /// The behaviour this replaces assumed the binary sat at `/usr/bin/sourcekit-lsp`. A Swift toolchain
    /// unpacked under `/opt` publishes it on `PATH` and leaves nothing there, which is a normal Linux install.
    @Test("on Linux nothing is assumed at the system bin directory")
    func linuxDoesNotAssumeSystemBin() {
        #expect(throws: LSPExecutableLocation.NotFound.self) {
            try locator(
                host: .linux,
                executables: [unix("usr", "bin", "sourcekit-lsp")],
                path: searchPath(.linux, unix("opt", "swift", "usr", "bin"))
            ).resolve()
        }
    }

    @Test("on Linux no toolchain lookup is consulted, even when one would answer")
    func linuxIgnoresToolchainLookup() {
        let xcodeBinary = unix("Applications", "Xcode.app", "sourcekit-lsp")
        #expect(throws: LSPExecutableLocation.NotFound.self) {
            try locator(
                host: .linux,
                executables: [xcodeBinary],
                path: searchPath(.linux, unix("usr", "bin")),
                toolchain: xcodeBinary
            ).resolve()
        }
    }

    @Test("on macOS the active toolchain answers before PATH")
    func macOSPrefersTheToolchain() throws {
        let toolchain = unix("Applications", "Xcode.app", "Contents", "Developer", "usr", "bin", "sourcekit-lsp")
        let found = try locator(
            host: .macOS,
            executables: [toolchain, unix("usr", "bin", "sourcekit-lsp")],
            path: searchPath(.macOS, unix("usr", "bin")),
            toolchain: toolchain
        ).resolve()
        #expect(found == toolchain)
    }

    @Test("on macOS PATH still answers when no toolchain does")
    func macOSFallsBackToPath() throws {
        let brewBinary = unix("opt", "homebrew", "bin", "sourcekit-lsp")
        let found = try locator(
            host: .macOS,
            executables: [brewBinary],
            path: searchPath(.macOS, unix("opt", "homebrew", "bin"))
        ).resolve()
        #expect(found == brewBinary)
    }

    @Test("on Windows the name carries .exe and PATH splits on a semicolon")
    func windowsUsesItsOwnNameAndSeparator() throws {
        let toolchainBin = windows(drive: "C", "Library", "Developer", "Toolchains", "usr", "bin")
        let binary = toolchainBin + LSPHost.windows.pathSeparator + LSPHost.windows.executableName
        let found = try locator(
            host: .windows,
            executables: [binary],
            path: searchPath(.windows, windows(drive: "C", "Windows", "system32"), toolchainBin)
        ).resolve()
        #expect(found == binary)
        #expect(found.hasSuffix(".exe"))
    }

    /// A colon on Windows is the drive, not a separator — splitting on it would turn `C:\bin` into two
    /// nonexistent directories and the lookup would silently find nothing.
    @Test("a colon in a Windows path is part of the drive, not a separator")
    func windowsDoesNotSplitOnColon() {
        let first = windows(drive: "C", "bin")
        let second = windows(drive: "D", "tools")
        let entries = locator(host: .windows, path: searchPath(.windows, first, second)).searchPathEntries()
        #expect(entries == [first, second])
    }

    @Test("an explicit path is used as given, on every platform")
    func explicitPathWins() throws {
        let chosen = unix("custom", "lsp")
        for host in LSPHost.allCases {
            let found = try locator(host: host, executables: [chosen], path: searchPath(host, unix("usr", "bin")))
                .resolve(explicitPath: chosen)
            #expect(found == chosen, "\(host)")
        }
    }

    /// Searching past the caller's own choice is how the wrong binary gets launched quietly.
    @Test("an explicit path that is not executable fails instead of falling back")
    func explicitPathIsNotASuggestion() {
        #expect(throws: LSPExecutableLocation.NotFound.self) {
            try locator(
                host: .linux,
                executables: [unix("opt", "swift", "usr", "bin", "sourcekit-lsp")],
                path: searchPath(.linux, unix("opt", "swift", "usr", "bin"))
            ).resolve(explicitPath: unix("custom", "lsp"))
        }
    }

    @Test("an empty PATH is reported as nothing tried, not as a mystery")
    func emptyPathIsExplained() {
        do {
            _ = try locator(host: .linux, path: "").resolve()
            Issue.record("expected the lookup to fail")
        } catch let notFound as LSPExecutableLocation.NotFound {
            #expect(notFound.tried.isEmpty)
            #expect(notFound.description.contains("linux"))
        } catch {
            Issue.record("unexpected error \(error)")
        }
    }

    @Test("the failure names every place that was tried")
    func failureNamesWhatWasTried() {
        let first = unix("a")
        let second = unix("b")
        do {
            _ = try locator(host: .linux, path: searchPath(.linux, first, second)).resolve()
            Issue.record("expected the lookup to fail")
        } catch let notFound as LSPExecutableLocation.NotFound {
            #expect(notFound.tried == [
                first + LSPHost.linux.pathSeparator + "sourcekit-lsp",
                second + LSPHost.linux.pathSeparator + "sourcekit-lsp",
            ])
        } catch {
            Issue.record("unexpected error \(error)")
        }
    }

    @Test("a trailing separator in a PATH entry does not double in the candidate")
    func trailingSeparatorIsNotDoubled() throws {
        let directory = unix("opt", "bin")
        let binary = directory + LSPHost.linux.pathSeparator + "sourcekit-lsp"
        let found = try locator(
            host: .linux,
            executables: [binary],
            path: directory + LSPHost.linux.pathSeparator
        ).resolve()
        #expect(found == binary)
    }

    @Test("the host this build runs on is one of the three")
    func currentHostIsKnown() {
        #expect(LSPHost.allCases.contains(LSPHost.current))
        #expect(LSPHost.current.executableName.hasPrefix("sourcekit-lsp"))
        #expect(!LSPHost.current.pathSeparator.isEmpty)
    }

    @Test("the search path is read from a typed key, not a literal")
    func searchPathKeyIsTyped() {
        #expect(LSPEnvKey.searchPath.rawValue == "PATH")
        #expect(LSPEnvKey.allCases.count == 1)
    }
}
