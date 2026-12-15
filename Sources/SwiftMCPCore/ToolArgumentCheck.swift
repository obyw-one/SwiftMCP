import enum CoreKit.JSONValue
import Foundation
import SwiftMCPCore

// MARK: - ToolArgumentCheck

/// Holds a call's arguments to the tool's published schema, before the
/// handler sees them.
///
/// A server that drops an argument it does not know still answers success, so
/// the call is refused instead: unknown names, missing required ones, wrong
/// types and values outside an `enum`.
public enum ToolArgumentCheck {
    /// Every reason to refuse `arguments`; empty when the call is well formed.
    public static func problems(arguments: JSONValue?, schema: JSONValue) -> [String] {
        let given = arguments ?? .object([:])
        guard case .object = given else { return ["arguments must be a JSON object"] }
        return check(given, against: schema, path: "")
    }

    private static func check(_ value: JSONValue, against schema: JSONValue, path: String) -> [String] {
        guard case .object(let rules) = schema else { return [] }
        if case .string(let type) = rules["type"], !matches(value, type: type) {
            return ["'\(path)' must be of type \(type)"]
        }
        if case .array(let allowed) = rules["enum"], !allowed.contains(value) {
            let names = allowed.compactMap { if case .string(let name) = $0 { name } else { nil } }
            return ["'\(path)' must be one of: \(names.joined(separator: ", "))"]
        }
        if case .array(let elements) = value, let items = rules["items"] {
            return elements.enumerated().flatMap { check($1, against: items, path: "\(path)[\($0)]") }
        }
        guard case .object(let object) = value else { return [] }
        return checkObject(object, rules: rules, path: path)
    }

    private static func checkObject(
        _ object: [String: JSONValue], rules: [String: JSONValue], path: String
    ) -> [String] {
        func at(_ key: String) -> String { path.isEmpty ? key : "\(path).\(key)" }
        var problems: [String] = []
        if case .array(let required) = rules["required"] {
            for case .string(let key) in required where object[key] == nil || object[key] == .null {
                problems.append("missing required argument '\(at(key))'")
            }
        }
        guard case .object(let properties) = rules["properties"] else { return problems }
        for key in object.keys.sorted() {
            guard let value = object[key] else { continue }
            if let declared = properties[key] {
                if value != .null { problems += check(value, against: declared, path: at(key)) }
            } else if rules["additionalProperties"] != .bool(true) {
                let near = NameSuggestion.closest(to: key, among: Array(properties.keys), limit: 1)
                problems.append(
                    "unknown argument '\(at(key))'"
                        + (near.first.map { " (did you mean '\($0)'?)" } ?? ""))
            }
        }
        return problems
    }

    private static func matches(_ value: JSONValue, type: String) -> Bool {
        switch (type, value) {
        case ("string", .string), ("boolean", .bool), ("array", .array), ("object", .object),
            ("integer", .integer), ("number", .integer), ("number", .double):
            true
        case ("integer", .double(let number)):
            number == number.rounded()
        case ("string", _), ("boolean", _), ("array", _), ("object", _), ("integer", _), ("number", _):
            false
        default:
            true
        }
    }
}

// MARK: - NameSuggestion

/// "Did you mean": the known names closest to one that does not exist.
public enum NameSuggestion {
    /// Names sharing `_`-separated words with `name` come first, then names
    /// within a few edits of it.
    public static func closest(to name: String, among names: [String], limit: Int = 3) -> [String] {
        let wanted = words(name)
        let reach = max(2, name.count / 3)
        return names
            .map { (name: $0, shared: wanted.intersection(words($0)).count, edits: distance(name, $0)) }
            .filter { $0.shared > 0 || $0.edits <= reach }
            .sorted { ($1.shared, $0.edits, $0.name) < ($0.shared, $1.edits, $1.name) }
            .prefix(limit)
            .map(\.name)
    }

    /// The words that tell tools apart: the `shi` prefix every name carries does not.
    private static func words(_ name: String) -> Set<String> {
        Set(name.lowercased().split(whereSeparator: { "_-.".contains($0) }).map(String.init))
            .subtracting(["shi", "mcp"])
    }

    private static func distance(_ left: String, _ right: String) -> Int {
        let target = Array(right.lowercased())
        var row = Array(0...target.count)
        for (i, character) in left.lowercased().enumerated() {
            var diagonal = row[0]
            row[0] = i + 1
            for (j, other) in target.enumerated() {
                let above = row[j + 1]
                row[j + 1] = min(above + 1, row[j] + 1, diagonal + (character == other ? 0 : 1))
                diagonal = above
            }
        }
        return row[target.count]
    }
}
