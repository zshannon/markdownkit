//
//  MarkdownDirectiveEncoder.swift
//  MarkdownEngine
//
//  Writes a component's props as a directive that `MarkdownDirectiveDecoder`
//  reads back as the same props. Attributes follow the order the props encode
//  themselves in, which is the order they are declared in.
//

import Foundation

struct MarkdownDirectiveEncoder {
    func encode<Props: MarkdownComponent>(
        _ props: Props, body: String = "", form: MarkdownDirective.Form,
    ) throws -> MarkdownDirective {
        let encoder = DirectiveEncoder()
        try props.encode(to: encoder)
        return MarkdownDirective(
            attributes: MarkdownDirectiveAttributes(items: encoder.output.items),
            body: body,
            form: form,
            label: encoder.output.label,
            name: Props.name,
        )
    }
}

private struct DirectiveEncoder: Encoder {
    final class Output {
        var items: [MarkdownDirectiveAttributes.Item] = []
        var label: String?
    }

    let codingPath: [any CodingKey] = []
    let output = Output()
    let userInfo: [CodingUserInfoKey: Any] = [:]

    func container<Key: CodingKey>(keyedBy _: Key.Type) -> KeyedEncodingContainer<Key> {
        KeyedEncodingContainer(DirectiveContainer(output: output))
    }

    func singleValueContainer() -> any SingleValueEncodingContainer {
        AttributeEncoder()
    }

    func unkeyedContainer() -> any UnkeyedEncodingContainer {
        NestedContainer<NoKey>()
    }
}

private struct DirectiveContainer<Key: CodingKey>: KeyedEncodingContainerProtocol {
    let codingPath: [any CodingKey] = []
    let output: DirectiveEncoder.Output

    func encode<T: Encodable>(_ value: T, forKey key: Key) throws {
        let attribute = key.stringValue
        if let isOn = value as? Bool {
            if isOn { output.items.append(.flag(attribute)) }
            return
        }
        if attribute == "classes", let classes = value as? [String] {
            output.items += classes.map { name in
                name.unicodeScalars.allSatisfy(MarkdownAttributes.isNameChar) ? .class(name) : .pair(
                    key: "class",
                    value: name,
                )
            }
            return
        }
        let encoder = AttributeEncoder()
        try value.encode(to: encoder)
        guard let text = encoder.text else {
            throw MarkdownDirectiveError(attribute: attribute, reason: .unsupported(type: "\(T.self)"))
        }
        // A label can't be empty or run over a line break, but its attribute can.
        if attribute == "label", !text.isEmpty, text.rangeOfCharacter(from: .newlines) == nil {
            output.label = text
        } else {
            output.items.append(.pair(key: attribute, value: text))
        }
    }

    /// `false` is written out, since a missing `Bool?` reads as nil.
    func encodeIfPresent(_ value: Bool?, forKey key: Key) throws {
        guard let value else { return }
        output.items.append(value ? .flag(key.stringValue) : .pair(key: key.stringValue, value: "false"))
    }

    func encodeNil(forKey _: Key) {}

    func nestedContainer<NestedKey: CodingKey>(
        keyedBy _: NestedKey.Type, forKey _: Key,
    ) -> KeyedEncodingContainer<NestedKey> {
        KeyedEncodingContainer(NestedContainer())
    }

    func nestedUnkeyedContainer(forKey _: Key) -> any UnkeyedEncodingContainer {
        NestedContainer<NoKey>()
    }

    func superEncoder() -> any Encoder {
        AttributeEncoder()
    }

    func superEncoder(forKey _: Key) -> any Encoder {
        AttributeEncoder()
    }
}

/// One attribute, which the standard library's own types write as their description.
/// `text` stays nil for a value that isn't a single one.
private final class AttributeEncoder: Encoder, SingleValueEncodingContainer {
    let codingPath: [any CodingKey] = []
    private(set) var text: String?
    let userInfo: [CodingUserInfoKey: Any] = [:]

    func container<Key: CodingKey>(keyedBy _: Key.Type) -> KeyedEncodingContainer<Key> {
        KeyedEncodingContainer(NestedContainer())
    }

    func encode(_ value: some Encodable) throws {
        guard let value = value as? any LosslessStringConvertible else { return try value.encode(to: self) }
        text = value.description
    }

    func encodeNil() {}

    func singleValueContainer() -> any SingleValueEncodingContainer {
        self
    }

    func unkeyedContainer() -> any UnkeyedEncodingContainer {
        NestedContainer<NoKey>()
    }
}

private enum NoKey: CodingKey {}

/// Takes whatever an attribute has no room for. The attribute it was meant for reports it.
private struct NestedContainer<Key: CodingKey>: KeyedEncodingContainerProtocol, UnkeyedEncodingContainer {
    let codingPath: [any CodingKey] = []
    let count = 0

    func encode(_: some Encodable) {}
    func encode(_: some Encodable, forKey _: Key) {}
    func encodeNil() {}
    func encodeNil(forKey _: Key) {}

    func nestedContainer<NestedKey: CodingKey>(keyedBy _: NestedKey.Type) -> KeyedEncodingContainer<NestedKey> {
        KeyedEncodingContainer(NestedContainer<NestedKey>())
    }

    func nestedContainer<NestedKey: CodingKey>(
        keyedBy _: NestedKey.Type, forKey _: Key,
    ) -> KeyedEncodingContainer<NestedKey> {
        KeyedEncodingContainer(NestedContainer<NestedKey>())
    }

    func nestedUnkeyedContainer() -> any UnkeyedEncodingContainer {
        self
    }

    func nestedUnkeyedContainer(forKey _: Key) -> any UnkeyedEncodingContainer {
        self
    }

    func superEncoder() -> any Encoder {
        AttributeEncoder()
    }

    func superEncoder(forKey _: Key) -> any Encoder {
        AttributeEncoder()
    }
}
