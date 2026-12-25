// ToolListing.swift — how much of each tool the catalogue carries.

import Foundation

/// Whether `tools/list` sends each tool's full description or its one-line summary.
///
/// OPT-IN, and `.full` is the default, because this changes what every client of a server
/// reads. A server with long descriptions saves most of its catalogue by turning it on; a
/// server with three short tools saves nothing and should not pay a describe round-trip.
public enum ToolListing: Sendable, Equatable {
    /// Every tool's full description, as MCP servers have always answered.
    case full

    /// One line per tool; the full description and schema come from the describe tool.
    ///
    /// A tool that declares no summary still lists its full description rather than nothing —
    /// ``MCPServer/doctor()`` is what reports the omission. Blanking it would turn a missing
    /// line into a tool a model cannot understand at all.
    case summaries
}
