// DerivedSchema.swift — a tool's JSON Schema, read off the type a call decodes into.
//
// A server that spells its arguments twice — once in the type a call decodes into, once in a
// hand-written schema — ships two spellings that drift, and the one a client's model reads is the
// one nobody tests.
//
// `ToolSchemaProbe` walks the `Decodable` and gets the shape. What it cannot get is the MEANING:
// the help a `CodingKeys` case carries, the bounds that make a value valid, and the rules that
// relate two arguments. That decoration lived inside `TypedMCPTool.inputSchema`, which a type
// could only reach by BEING a tool — so a contract that merely describes a call had no way to
// derive its own schema, and ShikkiMCP grew a second copy of the decoration to work around it
// (ShikkiMCP#97, spec 79ab96de W7). This is that copy, moved up to where it was always reachable
// from: `derivedSchema` is the single derivation, and `TypedMCPTool.inputSchema` now calls it.

import enum CoreKit.JSONValue
import Foundation

// MARK: - SchemaKeyword

/// The JSON Schema words this file writes. Named once, because a keyword spelled at each use is
/// the very thing a derived schema is for — and a typo in one of them is a schema a client
/// silently ignores.
public enum SchemaKeyword {
    public static let properties = "properties"
    public static let description = "description"
    public static let required = "required"
    public static let type = "type"
}

// MARK: - MCPArgumentConstraining

/// A tool input whose arguments carry bounds a `Decodable` cannot express.
///
/// `ToolSchemaProbe` can read a field's TYPE but not what makes a value valid: that a reason may
/// not be empty, or that a lease lasts between 30 seconds and a day. Those bounds are the usual
/// reason a server keeps a second, hand-written schema. Declared here they live beside the field
/// they bound, and the schema is still derived.
public protocol MCPArgumentConstraining {
    /// Extra JSON Schema keywords per argument, keyed by the argument's wire name.
    static var argumentConstraints: [String: [String: JSONValue]] { get }
}

// MARK: - MCPSchemaRefining

/// A tool input whose schema needs a keyword about the OBJECT, not about one argument.
///
/// `MCPArgumentConstraining` bounds one argument, because its keywords are merged into that
/// argument's own property. A rule that RELATES two arguments has no property to live on: a verb
/// that requires one of `content_md` / `content_sha256` is an `anyOf` across two fields, and no
/// single property can carry it.
public protocol MCPSchemaRefining {
    /// Keywords merged onto the derived schema object, such as `anyOf` or `oneOf`.
    static var schemaRefinements: [String: JSONValue] { get }
}

// MARK: - MCPNestedArgumentSchemas

/// A tool input whose object-valued argument carries a schema of its own.
///
/// `MCPArgumentConstraining` merges keywords into an argument's property, which cannot describe an
/// argument whose value is itself an object: the nested shape replaces the property rather than
/// adding keywords to it.
public protocol MCPNestedArgumentSchemas {
    /// The schema of each object-valued argument, keyed by its wire name.
    static var nestedArgumentSchemas: [String: JSONValue] { get }
}

// MARK: - Derivation

extension MCPToolInput {

    /// The JSON Schema of this type's arguments: the shape probed from the type, each property
    /// described by its `help`, and any bounds or object rules the type declares.
    ///
    /// Reachable from any `MCPToolInput`, not only from a tool — which is the point: a contract
    /// type shared with a client can derive the same schema the server advertises.
    public static var derivedSchema: JSONValue {
        let derived = ToolSchemaProbe.schema(for: Self.self)
        guard var object = derived.objectValue,
              var properties = object[SchemaKeyword.properties]?.objectValue
        else { return derived }

        for argument in CodingKeys.allCases where !argument.help.isEmpty {
            guard var property = properties[argument.rawValue]?.objectValue else { continue }
            property[SchemaKeyword.description] = .string(argument.help)
            properties[argument.rawValue] = .object(property)
        }

        if let nesting = Self.self as? any MCPNestedArgumentSchemas.Type {
            for (argument, schema) in nesting.nestedArgumentSchemas where properties[argument] != nil {
                properties[argument] = schema
            }
        }

        if let constraining = Self.self as? any MCPArgumentConstraining.Type {
            for (argument, bounds) in constraining.argumentConstraints {
                guard var property = properties[argument]?.objectValue else { continue }
                for (keyword, value) in bounds { property[keyword] = value }
                properties[argument] = .object(property)
            }
        }

        object[SchemaKeyword.properties] = .object(properties)
        if let refining = Self.self as? any MCPSchemaRefining.Type {
            for (keyword, value) in refining.schemaRefinements { object[keyword] = value }
        }
        // WHY: sorted because a set has no order; always written because the probe omits it empty.
        let required = object[SchemaKeyword.required]?.arrayValue ?? []
        object[SchemaKeyword.required] = .array(
            required.compactMap(\.stringValue).sorted().map { JSONValue.string($0) })
        return .object(object)
    }
}
