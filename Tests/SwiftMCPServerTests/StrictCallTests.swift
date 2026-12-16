import struct CoreKit.JSONCodec
import enum CoreKit.JSONValue
import Foundation
import SwiftMCPCore
import Testing
@testable import SwiftMCPServer

private struct Outcome: MCPTool {
  static let name = "demo_outcome"
  static let description = "Ends the way it is told to."
  static let inputSchema: JSONValue = .object([
    "type": .string("object"),
    "properties": .object([
      "end": .object([
        "type": .string("string"),
        "enum": .array(["ok", "error", "refuse", "busy", "crash"].map { .string($0) }),
      ]),
    ]),
    "required": .array([.string("end")]),
  ])

  struct Crash: Error {}

  func handle(_ params: JSONValue?, context: MCPContext) async throws -> JSONValue {
    switch params?.objectValue?["end"]?.stringValue {
    case "error": return ToolResultBuilder.error("it broke")
    case "refuse": throw ToolCallFailure.refused("not allowed")
    case "busy": throw ToolCallFailure.transient("busy")
    case "crash": throw Crash()
    default: return ToolResultBuilder.success("done")
    }
  }
}

@Suite("MCPServer — strict calls and instructions")
struct StrictCallTests {

  private func respond(
    _ server: MCPServer, _ method: String, _ params: String = "{}"
  ) async throws -> JSONValue {
    let line = #"{"jsonrpc":"2.0","id":1,"method":"\#(method)","params":\#(params)}"#
    let reply = try #require(await server.handleMessage(line))
    let decoded = try JSONCodec().decode(JSONValue.self, from: Data(reply.utf8))
    return try #require(decoded.objectValue?["result"])
  }

  private func strictServer() async throws -> MCPServer {
    let server = MCPServer(name: "demo", version: "1", callPolicy: .strict)
    try await server.register(Outcome())
    return server
  }

  private func call(_ name: String, _ arguments: String) async throws -> JSONValue {
    try await respond(
      strictServer(), "tools/call", #"{"name":"\#(name)","arguments":\#(arguments)}"#)
  }

  private func report(_ result: JSONValue) -> [String: JSONValue] {
    result.objectValue?["_meta"]?.objectValue?[DispositionReport.metaKey]?.objectValue ?? [:]
  }

  @Test(
    "every way a handler can end has its disposition",
    arguments: [
      ("ok", CallDisposition.satisfied),
      ("error", .indeterminate),
      ("refuse", .refused),
      ("busy", .transient),
      ("crash", .indeterminate),
    ])
  func handlerEndings(end: String, expected: CallDisposition) async throws {
    let result = try await call("demo_outcome", #"{"end":"\#(end)"}"#)
    #expect(report(result)["disposition"]?.stringValue == expected.rawValue)
    #expect(report(result)["ran"]?.boolValue == true)
    #expect(result.objectValue?["isError"]?.boolValue == (expected != .satisfied))
  }

  @Test("the tool's answer stays the first block")
  func answerFirst() async throws {
    let result = try await call("demo_outcome", #"{"end":"ok"}"#)
    let blocks = try #require(result.objectValue?["content"]?.arrayValue)
    #expect(blocks.first?.objectValue?["text"]?.stringValue == "done")
    #expect(blocks.count == 2)
  }

  @Test(
    "bad arguments are refused before the handler runs",
    arguments: [
      (#"{"end":"ok","ned":1}"#, "unknown argument 'ned' (did you mean 'end'?)"),
      (#"{}"#, "missing required argument 'end'"),
      (#"{"end":7}"#, "'end' must be of type string"),
      (#"{"end":"nope"}"#, "'end' must be one of"),
    ])
  func refusedArguments(arguments: String, reason: String) async throws {
    let result = try await call("demo_outcome", arguments)
    #expect(report(result)["disposition"]?.stringValue == "refused")
    #expect(report(result)["ran"]?.boolValue == false)
    #expect(report(result)["reason"]?.stringValue?.contains(reason) == true)
  }

  @Test("an unknown tool is refused with the closest names")
  func unknownTool() async throws {
    let result = try await call("demo_outcom", "{}")
    #expect(report(result)["disposition"]?.stringValue == "refused")
    #expect(report(result)["reason"]?.stringValue?.contains("demo_outcome") == true)
  }

  @Test("without the strict policy a result is the handler's own")
  func passthrough() async throws {
    let server = MCPServer(name: "demo", version: "1")
    try await server.register(Outcome())
    let result = try await respond(
      server, "tools/call", #"{"name":"demo_outcome","arguments":{"end":"ok","extra":1}}"#)
    #expect(result == ToolResultBuilder.success("done"))
  }

  @Test("initialize sends instructions only when the server has some")
  func instructions() async throws {
    let with = MCPServer(name: "demo", version: "1", instructions: "Search first.")
    let without = MCPServer(name: "demo", version: "1")
    #expect(try await respond(with, "initialize").objectValue?["instructions"] == .string("Search first."))
    #expect(try await respond(without, "initialize").objectValue?["instructions"] == nil)
  }
}
