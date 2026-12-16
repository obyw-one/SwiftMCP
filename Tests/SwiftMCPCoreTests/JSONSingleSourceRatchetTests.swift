import CoreKitTestSupport
import Foundation
import Testing

@Suite("JSON has one value type and one codec, both CoreKit's")
struct JSONSingleSourceRatchetTests {
    private static let sources = TestPackagePaths.packageRoot().appending(path: "Sources")

    private static func swiftFiles() throws -> [(name: String, text: String)] {
        let enumerator = FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil)
        var files: [(name: String, text: String)] = []
        while let url = enumerator?.nextObject() as? URL {
            guard url.pathExtension == "swift" else { continue }
            files.append((url.lastPathComponent, try String(contentsOf: url, encoding: .utf8)))
        }
        return files
    }

    @Test("no source declares its own JSON value enum")
    func noJSONValueEnumOutsideCoreKit() throws {
        let files = try Self.swiftFiles()
        #expect(!files.isEmpty, "the scan found no sources, so it proves nothing")
        let offenders = files.filter { file in
            file.text.contains("enum JSONValue")
                || (file.text.contains("case array(") && file.text.contains("case object(") && file.text.contains("case string("))
        }
        #expect(offenders.map(\.name).isEmpty, "a JSON value type belongs to CoreKit: \(offenders.map(\.name))")
    }

    @Test("no source extends JSONEncoder or JSONDecoder with its own configuration")
    func noCodecExtensions() throws {
        let offenders = try Self.swiftFiles().filter { file in
            file.text.contains("extension JSONEncoder") || file.text.contains("extension JSONDecoder")
        }
        #expect(offenders.map(\.name).isEmpty, "the fleet codec is CoreKit's JSONCodec: \(offenders.map(\.name))")
    }
}
