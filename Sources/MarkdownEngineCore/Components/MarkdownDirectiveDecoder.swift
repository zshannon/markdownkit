//
//  MarkdownDirectiveDecoder.swift
//  MarkdownEngine
//
//  Reads a component's props from a directive. The property types decide how
//  an attribute is read, so `"0123"` stays text for a `String` and is a number
//  for an `Int`. Attributes the props don't ask for are ignored.
//

import Foundation

/// The attribute that keeps a directive and its props apart, and why.
struct MarkdownDirectiveError: Equatable, LocalizedError {
    enum Reason: Equatable, Sendable {
        case invalid(type: String, value: String)
        case missing
        /// Only text, numbers, `Bool`, enums backed by those and `classes` fit into an attribute.
        case unsupported(type: String)
    }

    let attribute: String
    var errorDescription: String? {
        switch reason {
        case let .invalid(type, value): "“\(attribute)” is “\(value)”, which is not a valid \(type)."
        case .missing: "“\(attribute)” is missing."
        case let .unsupported(type): "“\(attribute)” is a \(type), which an attribute can't hold."
        }
    }
    let reason: Reason
}

struct MarkdownDirectiveDecoder {
    func decode<Props: Decodable>(_ type: Props.Type, from directive: MarkdownDirective) throws -> Props {
        try Props(from: DirectiveDecoder(attributes: DirectiveAttributes(directive), component: directive.name))
    }
}

/// A directive's label, shortcuts and attributes under the coding keys that read them.
private struct DirectiveAttributes {
    enum Value {
        case flag
        case text(String)

        var text: String {
            switch self {
            case .flag: ""
            case let .text(text): text
            }
        }
    }

    private(set) var classes: [String] = []
    private(set) var values: [String: Value] = [:]

    init(_ directive: MarkdownDirective) {
        // First, so that a `label=…` attribute wins.
        values["label"] = directive.label.map(Value.text)
        for item in directive.attributes.items {
            switch item {
            case let .class(name): classes.append(name)
            case let .flag(key): values[key] = .flag
            case let .id(id): values["id"] = .text(id)
            case let .pair("class", names): classes += names.split(whereSeparator: \.isWhitespace).map(String.init)
            case let .pair(key, value): values[key] = .text(value)
            }
        }
        guard !classes.isEmpty else { return }
        for key in ["class", "classes"] { values[key] = .text(classes.joined(separator: " ")) }
    }
}

private struct DirectiveDecoder: Decoder {
    let attributes: DirectiveAttributes
    let codingPath: [any CodingKey] = []
    let component: String
    let userInfo: [CodingUserInfoKey: Any] = [:]

    func container<Key: CodingKey>(keyedBy type: Key.Type) -> KeyedDecodingContainer<Key> {
        KeyedDecodingContainer(DirectiveContainer(attributes: attributes))
    }

    func singleValueContainer() throws -> any SingleValueDecodingContainer {
        throw MarkdownDirectiveError(attribute: component, reason: .unsupported(type: "single value"))
    }

    func unkeyedContainer() throws -> any UnkeyedDecodingContainer {
        throw MarkdownDirectiveError(attribute: component, reason: .unsupported(type: "list"))
    }
}

private struct DirectiveContainer<Key: CodingKey>: KeyedDecodingContainerProtocol {
    var allKeys: [Key] { attributes.values.keys.compactMap(Key.init(stringValue:)) }
    let attributes: DirectiveAttributes
    let codingPath: [any CodingKey] = []

    func contains(_ key: Key) -> Bool {
        attributes.values[key.stringValue] != nil
    }

    func decode<T: Decodable>(_ type: T.Type, forKey key: Key) throws -> T {
        if key.stringValue == "classes", let classes = attributes.classes as? T { return classes }
        guard let value = attributes.values[key.stringValue] else {
            // What isn't written is off.
            guard let off = false as? T else {
                throw MarkdownDirectiveError(attribute: key.stringValue, reason: .missing)
            }
            return off
        }
        do {
            return try T(from: AttributeDecoder(attribute: key.stringValue, value: value))
        } catch is DecodingError {
            throw MarkdownDirectiveError(
                attribute: key.stringValue, reason: .invalid(type: "\(type)", value: value.text)
            )
        }
    }

    func decodeNil(forKey key: Key) -> Bool {
        !contains(key)
    }

    func nestedContainer<NestedKey: CodingKey>(
        keyedBy type: NestedKey.Type, forKey key: Key
    ) throws -> KeyedDecodingContainer<NestedKey> {
        throw MarkdownDirectiveError(attribute: key.stringValue, reason: .unsupported(type: "nested value"))
    }

    func nestedUnkeyedContainer(forKey key: Key) throws -> any UnkeyedDecodingContainer {
        throw MarkdownDirectiveError(attribute: key.stringValue, reason: .unsupported(type: "list"))
    }

    func superDecoder() throws -> any Decoder {
        throw MarkdownDirectiveError(attribute: "super", reason: .unsupported(type: "nested value"))
    }

    func superDecoder(forKey key: Key) throws -> any Decoder {
        throw MarkdownDirectiveError(attribute: key.stringValue, reason: .unsupported(type: "nested value"))
    }
}

/// One attribute, whose text the standard library's own types parse.
private struct AttributeDecoder: Decoder, SingleValueDecodingContainer {
    let attribute: String
    let codingPath: [any CodingKey] = []
    let userInfo: [CodingUserInfoKey: Any] = [:]
    let value: DirectiveAttributes.Value

    func container<Key: CodingKey>(keyedBy type: Key.Type) throws -> KeyedDecodingContainer<Key> {
        throw MarkdownDirectiveError(attribute: attribute, reason: .unsupported(type: "nested value"))
    }

    func decode<T: Decodable>(_ type: T.Type) throws -> T {
        if case .flag = value, let on = true as? T { return on }
        guard let parser = type as? any (Decodable & LosslessStringConvertible).Type else { return try T(from: self) }
        guard let parsed = parser.init(value.text) as? T else {
            throw DecodingError.dataCorrupted(DecodingError.Context(codingPath: [], debugDescription: value.text))
        }
        return parsed
    }

    func decodeNil() -> Bool {
        false
    }

    func singleValueContainer() -> any SingleValueDecodingContainer {
        self
    }

    func unkeyedContainer() throws -> any UnkeyedDecodingContainer {
        throw MarkdownDirectiveError(attribute: attribute, reason: .unsupported(type: "list"))
    }
}
