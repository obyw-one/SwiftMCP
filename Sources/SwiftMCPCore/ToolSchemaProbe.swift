import enum CoreKit.JSONValue
import Foundation

// MARK: - ToolSchemaProbe

/// The JSON Schema of a `Decodable` type, derived by decoding it from a decoder that records what it is asked for.
///
/// A property read with `decode` is required, one read with `decodeIfPresent` is optional, and the type asked for is the
/// property's type. A model that refuses its dummy values still reports every property it read before it refused.
public enum ToolSchemaProbe {
    /// The schema of `type`: an object with its properties and the ones it requires.
    public static func schema<Model: Decodable>(for type: Model.Type) -> JSONValue {
        schemaValue(of: type)
    }

    static func schemaValue<Model: Decodable>(of type: Model.Type) -> JSONValue {
        if type == JSONValue.self { return .object([:]) }
        if let scalar = scalarSchema(of: type) { return scalar }
        if let array = type as? any ProbeArray.Type { return array.arraySchema }
        if let dictionary = type as? any ProbeDictionary.Type { return dictionary.dictionarySchema }
        if let cases = type as? any CaseIterable.Type, let schema = enumerationSchema(of: cases) { return schema }
        let recorder = ProbeRecorder()
        do {
            _ = try Model(from: ProbeDecoder(recorder: recorder))
        } catch {
            return recorder.schema
        }
        return recorder.schema
    }

    private static func enumerationSchema<Cases: CaseIterable>(of type: Cases.Type) -> JSONValue? {
        let raws = type.allCases.compactMap { ($0 as? any RawRepresentable)?.rawValue as? String }
        return raws.isEmpty ? nil : .object(["type": .string("string"), "enum": .array(raws.map { .string($0) })])
    }

    static func scalarSchema<Model>(of type: Model.Type) -> JSONValue? {
        switch type {
        case is String.Type, is Date.Type, is URL.Type, is Data.Type, is UUID.Type: .object(["type": .string("string")])
        case is Bool.Type: .object(["type": .string("boolean")])
        case is Int.Type, is Int8.Type, is Int16.Type, is Int32.Type, is Int64.Type, is UInt.Type, is UInt8.Type,
            is UInt16.Type, is UInt32.Type, is UInt64.Type:
            .object(["type": .string("integer")])
        case is Double.Type, is Float.Type: .object(["type": .string("number")])
        default: nil
        }
    }
}

// MARK: - Container types

protocol ProbeArray {
    static var arraySchema: JSONValue { get }
}

extension Array: ProbeArray where Element: Decodable {
    static var arraySchema: JSONValue {
        .object(["type": .string("array"), "items": ToolSchemaProbe.schemaValue(of: Element.self)])
    }
}

protocol ProbeDictionary {
    static var dictionarySchema: JSONValue { get }
}

extension Dictionary: ProbeDictionary where Key == String, Value: Decodable {
    static var dictionarySchema: JSONValue {
        .object(["type": .string("object"), "additionalProperties": ToolSchemaProbe.schemaValue(of: Value.self)])
    }
}

// MARK: - Recording

final class ProbeRecorder {
    private(set) var properties: [String: JSONValue] = [:]
    private(set) var required: [String] = []
    var scalar: JSONValue?

    func record(_ key: String, schema: JSONValue, isRequired: Bool) {
        properties[key] = schema
        if isRequired, !required.contains(key) { required.append(key) }
    }

    var schema: JSONValue {
        if let scalar { return scalar }
        var object: [String: JSONValue] = ["type": .string("object"), "properties": .object(properties)]
        if !required.isEmpty { object["required"] = .array(required.map { .string($0) }) }
        return .object(object)
    }
}

struct ProbeDecoder: Decoder {
    let recorder: ProbeRecorder
    var codingPath: [any CodingKey] { [] }
    var userInfo: [CodingUserInfoKey: Any] { [:] }

    func container<Key: CodingKey>(keyedBy type: Key.Type) -> KeyedDecodingContainer<Key> {
        KeyedDecodingContainer(ProbeKeyedContainer<Key>(recorder: recorder))
    }

    func unkeyedContainer() throws -> any UnkeyedDecodingContainer {
        throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "the probe does not read sequences"))
    }

    func singleValueContainer() throws -> any SingleValueDecodingContainer {
        ProbeSingleValueContainer(recorder: recorder)
    }
}

struct ProbeSingleValueContainer: SingleValueDecodingContainer {
    let recorder: ProbeRecorder
    var codingPath: [any CodingKey] { [] }

    func decodeNil() -> Bool { false }

    func decode<Model: Decodable>(_ type: Model.Type) throws -> Model {
        recorder.scalar = ToolSchemaProbe.schemaValue(of: type)
        return try Self.dummy(of: type)
    }

    static func dummy<Model: Decodable>(of type: Model.Type) throws -> Model {
        if let value = ("" as Any) as? Model { return value }
        if let value = (0 as Any) as? Model { return value }
        if let value = (0.0 as Any) as? Model { return value }
        if let value = (false as Any) as? Model { return value }
        throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "no probe value for \(type)"))
    }
}

struct ProbeKeyedContainer<Key: CodingKey>: KeyedDecodingContainerProtocol {
    let recorder: ProbeRecorder
    var codingPath: [any CodingKey] { [] }
    var allKeys: [Key] { [] }

    func contains(_ key: Key) -> Bool { true }
    func decodeNil(forKey key: Key) throws -> Bool { false }

    func decode<Model: Decodable>(_ type: Model.Type, forKey key: Key) throws -> Model {
        try required(type, key)
    }

    func decode(_ type: String.Type, forKey key: Key) throws -> String { try required(type, key) }
    func decode(_ type: Bool.Type, forKey key: Key) throws -> Bool { try required(type, key) }
    func decode(_ type: Double.Type, forKey key: Key) throws -> Double { try required(type, key) }
    func decode(_ type: Float.Type, forKey key: Key) throws -> Float { try required(type, key) }
    func decode(_ type: Int.Type, forKey key: Key) throws -> Int { try required(type, key) }
    func decode(_ type: Int8.Type, forKey key: Key) throws -> Int8 { try required(type, key) }
    func decode(_ type: Int16.Type, forKey key: Key) throws -> Int16 { try required(type, key) }
    func decode(_ type: Int32.Type, forKey key: Key) throws -> Int32 { try required(type, key) }
    func decode(_ type: Int64.Type, forKey key: Key) throws -> Int64 { try required(type, key) }
    func decode(_ type: UInt.Type, forKey key: Key) throws -> UInt { try required(type, key) }
    func decode(_ type: UInt8.Type, forKey key: Key) throws -> UInt8 { try required(type, key) }
    func decode(_ type: UInt16.Type, forKey key: Key) throws -> UInt16 { try required(type, key) }
    func decode(_ type: UInt32.Type, forKey key: Key) throws -> UInt32 { try required(type, key) }
    func decode(_ type: UInt64.Type, forKey key: Key) throws -> UInt64 { try required(type, key) }

    private func required<Model: Decodable>(_ type: Model.Type, _ key: Key) throws -> Model {
        recorder.record(key.stringValue, schema: ToolSchemaProbe.schemaValue(of: type), isRequired: true)
        return try value(of: type)
    }

    func decodeIfPresent<Model: Decodable>(_ type: Model.Type, forKey key: Key) throws -> Model? {
        try optional(type, key)
    }

    func decodeIfPresent(_ type: String.Type, forKey key: Key) throws -> String? { try optional(type, key) }
    func decodeIfPresent(_ type: Bool.Type, forKey key: Key) throws -> Bool? { try optional(type, key) }
    func decodeIfPresent(_ type: Double.Type, forKey key: Key) throws -> Double? { try optional(type, key) }
    func decodeIfPresent(_ type: Float.Type, forKey key: Key) throws -> Float? { try optional(type, key) }
    func decodeIfPresent(_ type: Int.Type, forKey key: Key) throws -> Int? { try optional(type, key) }
    func decodeIfPresent(_ type: Int8.Type, forKey key: Key) throws -> Int8? { try optional(type, key) }
    func decodeIfPresent(_ type: Int16.Type, forKey key: Key) throws -> Int16? { try optional(type, key) }
    func decodeIfPresent(_ type: Int32.Type, forKey key: Key) throws -> Int32? { try optional(type, key) }
    func decodeIfPresent(_ type: Int64.Type, forKey key: Key) throws -> Int64? { try optional(type, key) }
    func decodeIfPresent(_ type: UInt.Type, forKey key: Key) throws -> UInt? { try optional(type, key) }
    func decodeIfPresent(_ type: UInt8.Type, forKey key: Key) throws -> UInt8? { try optional(type, key) }
    func decodeIfPresent(_ type: UInt16.Type, forKey key: Key) throws -> UInt16? { try optional(type, key) }
    func decodeIfPresent(_ type: UInt32.Type, forKey key: Key) throws -> UInt32? { try optional(type, key) }
    func decodeIfPresent(_ type: UInt64.Type, forKey key: Key) throws -> UInt64? { try optional(type, key) }

    private func optional<Model: Decodable>(_ type: Model.Type, _ key: Key) throws -> Model? {
        recorder.record(key.stringValue, schema: ToolSchemaProbe.schemaValue(of: type), isRequired: false)
        return try value(of: type)
    }

    private func value<Model: Decodable>(of type: Model.Type) throws -> Model {
        if ToolSchemaProbe.scalarSchema(of: type) != nil { return try ProbeSingleValueContainer.dummy(of: type) }
        if type == JSONValue.self, let any = JSONValue.object([:]) as? Model { return any }
        if let empty = emptyContainer(of: type) { return empty }
        if let cases = type as? any CaseIterable.Type, let first = firstCase(of: cases) as? Model { return first }
        return try Model(from: ProbeDecoder(recorder: ProbeRecorder()))
    }

    private func emptyContainer<Model>(of type: Model.Type) -> Model? {
        if type is any ProbeArray.Type, let empty = ([Any]() as Any) as? Model { return empty }
        if type is any ProbeDictionary.Type, let empty = ([String: JSONValue]() as Any) as? Model { return empty }
        return nil
    }

    private func firstCase<Cases: CaseIterable>(of type: Cases.Type) -> Any? { type.allCases.first }

    func nestedContainer<NestedKey: CodingKey>(keyedBy type: NestedKey.Type, forKey key: Key) throws
        -> KeyedDecodingContainer<NestedKey>
    {
        throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "the probe reads nested models by type"))
    }

    func nestedUnkeyedContainer(forKey key: Key) throws -> any UnkeyedDecodingContainer {
        throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "the probe reads sequences by type"))
    }

    func superDecoder() throws -> any Decoder { ProbeDecoder(recorder: recorder) }
    func superDecoder(forKey key: Key) throws -> any Decoder { ProbeDecoder(recorder: recorder) }
}
