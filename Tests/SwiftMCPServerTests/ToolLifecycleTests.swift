import Foundation
import struct CoreKit.DoctorFinding
import enum CoreKit.JSONValue
import SwiftMCPCore
import Testing

@testable import SwiftMCPServer

private actor Events {
  private(set) var all: [String] = []
  func add(_ event: String) { all.append(event) }
}

private protocol Tag: Sendable { static var name: String { get } }
private enum First: Tag { static let name = "first" }
private enum Second: Tag { static let name = "second" }
private enum Third: Tag { static let name = "third" }

private struct Probe<Which: Tag>: MCPTool {
  static var name: String { Which.name }
  static var description: String { "Records its lifecycle." }
  static var inputSchema: JSONValue { .object(["type": .string("object")]) }

  let events: Events
  var findings: [DoctorFinding] = []
  var failDoctor = false

  struct Broken: Error {}

  func handle(_ params: JSONValue?, context: MCPContext) async throws -> JSONValue {
    ToolResultBuilder.success(Which.name)
  }

  func doctor() async throws -> [DoctorFinding] {
    if failDoctor { throw Broken() }
    return findings
  }

  func teardown() async { await events.add("teardown \(Which.name)") }
}

private struct Plain: MCPTool {
  static let name = "plain"
  static let description = "Has no hook."
  static let inputSchema: JSONValue = .object(["type": .string("object")])

  func handle(_ params: JSONValue?, context: MCPContext) async throws -> JSONValue {
    ToolResultBuilder.success("plain")
  }
}

@Suite("MCPTool lifecycle: doctor and teardown")
struct ToolLifecycleTests {
  private func serve(_ server: MCPServer) async {
    let (input, inputContinuation) = AsyncStream<Data>.makeStream()
    let (_, outputContinuation) = AsyncStream<Data>.makeStream()
    inputContinuation.finish()
    await server.run(transport: .test(input: input, output: outputContinuation))
  }

  @Test("tools are torn down after serving, in the reverse order of registration")
  func teardownOrder() async throws {
    let events = Events()
    let server = MCPServer(name: "demo", version: "1")
    try await server.register(Probe<First>(events: events))
    try await server.register(Plain())
    try await server.register(Probe<Second>(events: events))
    await serve(server)
    #expect(await events.all == ["teardown second", "teardown first"])
  }

  @Test("a tool with no hook reports nothing, and a check that throws is a critical finding naming the tool")
  func doctor() async throws {
    let events = Events()
    let server = MCPServer(name: "demo", version: "1")
    try await server.register(Plain())
    #expect(await server.doctor().isEmpty)
    try await server.register(Probe<First>(events: events, findings: [DoctorFinding(message: "slow", severity: .warn)]))
    try await server.register(Probe<Second>(events: events, failDoctor: true))
    let findings = await server.doctor()
    #expect(findings.count == 2)
    #expect(findings.first?.message == "slow" && findings.first?.severity == .warn)
    #expect(findings.last?.severity == .crit && findings.last?.message.hasPrefix("second:") == true)
  }
}
