//
//  MarkdownComponentRegistry.swift
//  MarkdownEngine
//
//  The components one editor shows, by directive name. A registry belongs to
//  its editor alone: the parser never sees it, so an editor nested in a
//  component can register others.
//

import SwiftUI

/// A SwiftUI view registered for a directive, created by `Component(_:content:)`.
public struct MarkdownComponentRegistration {
    let isContainer: Bool
    var key: MarkdownComponentRegistry.Key { MarkdownComponentRegistry.Key(isContainer: isContainer, name: name) }
    let makeHost: @MainActor (
        _ directive: MarkdownDirective, _ isEditable: Bool, _ actions: MarkdownComponentActions,
    ) throws -> any HostedComponentBox
    let name: String
    /// Hands the closure to a host made by an earlier registration. False if that one had
    /// other props or another view, and a new host has to take its place.
    let refresh: @MainActor (any HostedComponentBox) -> Bool

    init<Props: MarkdownComponent, Content: View>(
        isContainer: Bool, render: @escaping TypedComponentHost<Props, Content>.Render,
    ) {
        self.isContainer = isContainer
        makeHost = { directive, isEditable, actions in
            try TypedComponentHost(actions: actions, directive: directive, isEditable: isEditable, render: render)
        }
        name = Props.name
        refresh = { box in
            guard let host = box as? TypedComponentHost<Props, Content> else { return false }
            host.refresh(render)
            return true
        }
    }
}

struct MarkdownComponentRegistry {
    /// What a directive has to look like for a registration to apply.
    struct Key: Hashable {
        let isContainer: Bool
        let name: String
    }

    var keys: Set<Key> { Set(registrations.keys) }

    private let registrations: [Key: MarkdownComponentRegistration]

    /// Of two registrations for the same directive, the last one counts.
    init(_ registrations: [MarkdownComponentRegistration]) {
        self.registrations = Dictionary(registrations.map { ($0.key, $0) }, uniquingKeysWith: { $1 })
    }

    /// Nil for a directive that stays plain text in this editor.
    subscript(directive: MarkdownDirective) -> MarkdownComponentRegistration? {
        self[Key(isContainer: directive.form == .container, name: directive.name)]
    }

    subscript(key: Key) -> MarkdownComponentRegistration? {
        registrations[key]
    }
}
