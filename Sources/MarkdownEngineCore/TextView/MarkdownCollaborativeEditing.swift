//
//  MarkdownCollaborativeEditing.swift
//  MarkdownEngine
//
//  Batch UTF-16 text edits with pure selection shifting, and a collaborative
//  UndoManager hook for CRDT / operational-transform embedders.
//

import Foundation

/// One UTF-16 replacement against the current document snapshot.
public struct MarkdownTextEdit: Equatable, Sendable {
    public let range: NSRange
    public let replacement: String

    public init(range: NSRange, replacement: String) {
        self.range = range
        self.replacement = replacement
    }
}

extension MarkdownTextEdit {
    /// Paragraph ranges in `text` touched by `finalRanges` (deduplicated, preserving order).
    /// Includes the paragraph starting at `NSMaxRange(range)` so newline insertions restyle
    /// both halves of a split paragraph.
    static func affectedParagraphRanges(for finalRanges: [NSRange], in text: NSString) -> [NSRange] {
        let length = text.length
        var paragraphs: [NSRange] = []
        func appendUnique(_ range: NSRange) {
            if !paragraphs.contains(range) {
                paragraphs.append(range)
            }
        }
        for range in finalRanges {
            let location = min(max(range.location, 0), length)
            let clampedLength = min(max(range.length, 0), length - location)
            let clamped = NSRange(location: location, length: clampedLength)
            appendUnique(text.paragraphRange(for: clamped))
            let end = NSMaxRange(clamped)
            if end < length {
                appendUnique(text.paragraphRange(for: NSRange(location: end, length: 0)))
            }
        }
        return paragraphs
    }

    /// Final UTF-16 ranges occupied by each edit's replacement after applying `descendingEdits`.
    static func finalRanges(for descendingEdits: [MarkdownTextEdit]) -> [NSRange] {
        var cumulativeDelta = 0
        return descendingEdits.reversed().map { edit in
            let replacementLength = edit.replacement.utf16.count
            let finalRange = NSRange(location: edit.range.location + cumulativeDelta, length: replacementLength)
            cumulativeDelta += replacementLength - edit.range.length
            return finalRange
        }
    }

    /// Inverse edits (in post-edit coordinates) that undo `descendingEdits` atomically.
    static func inverseEdits(
        for descendingEdits: [MarkdownTextEdit],
        in originalText: NSString,
    ) -> [MarkdownTextEdit] {
        var cumulativeDelta = 0
        return descendingEdits.reversed().map { edit in
            let previousText = originalText.substring(with: edit.range)
            let replacementLength = edit.replacement.utf16.count
            let finalRange = NSRange(location: edit.range.location + cumulativeDelta, length: replacementLength)
            cumulativeDelta += replacementLength - edit.range.length
            return MarkdownTextEdit(range: finalRange, replacement: previousText)
        }
    }

    /// Purely maps `selection` across a validated descending batch of edits.
    static func shiftedSelection(
        applying descendingEdits: [MarkdownTextEdit],
        resultingLength: Int,
        to selection: NSRange,
    ) -> NSRange {
        let shifted = descendingEdits.reduce(selection) { current, edit in
            shiftedSelection(current, for: edit)
        }
        let clampedLocation = min(max(shifted.location, 0), resultingLength)
        let clampedLength = min(max(shifted.length, 0), resultingLength - clampedLocation)
        return NSRange(location: clampedLocation, length: clampedLength)
    }

    /// Validates that every edit falls within `0 ... documentLength` and no two edits overlap,
    /// returning them sorted in descending application order (reverse of stable ascending
    /// `(location, length)` order so adjacent zero-length insertions at a replacement start
    /// apply after the replacement).
    static func validatedDescending(
        documentLength: Int,
        edits: [MarkdownTextEdit],
    ) -> [MarkdownTextEdit]? {
        guard documentLength >= 0 else { return nil }
        for edit in edits {
            guard edit.range.location >= 0,
                  edit.range.length >= 0,
                  edit.range.location <= documentLength,
                  edit.range.length <= documentLength - edit.range.location
            else {
                return nil
            }
        }
        let ascending = edits.enumerated().sorted { lhs, rhs in
            if lhs.element.range.location != rhs.element.range.location {
                return lhs.element.range.location < rhs.element.range.location
            }
            if lhs.element.range.length != rhs.element.range.length {
                return lhs.element.range.length < rhs.element.range.length
            }
            return lhs.offset < rhs.offset
        }.map(\.element)

        for (previous, next) in zip(ascending, ascending.dropFirst()) where NSMaxRange(previous.range) > next.range
            .location
        {
            return nil
        }
        return ascending.reversed()
    }

    private static func shiftedEnd(_ location: Int, for edit: MarkdownTextEdit) -> Int {
        let editStart = edit.range.location
        let editEnd = NSMaxRange(edit.range)
        let replacementLength = edit.replacement.utf16.count
        let delta = replacementLength - edit.range.length
        if location <= editStart { return location }
        if location >= editEnd { return location + delta }
        return editStart
    }

    private static func shiftedSelection(_ selection: NSRange, for edit: MarkdownTextEdit) -> NSRange {
        let start = selection.location
        if selection.length == 0 {
            return NSRange(location: shiftedStart(start, for: edit), length: 0)
        }
        let end = NSMaxRange(selection)
        let nextStart = shiftedStart(start, for: edit)
        let nextEnd = shiftedEnd(end, for: edit)
        return NSRange(location: nextStart, length: max(0, nextEnd - nextStart))
    }

    private static func shiftedStart(_ location: Int, for edit: MarkdownTextEdit) -> Int {
        let editStart = edit.range.location
        let editEnd = NSMaxRange(edit.range)
        let replacementLength = edit.replacement.utf16.count
        let delta = replacementLength - edit.range.length
        if location < editStart { return location }
        if location >= editEnd { return location + delta }
        return location == editStart ? editStart : editStart + replacementLength
    }
}

/// Collaborative undo/redo callbacks injected into the native text view's `UndoManager`.
public struct MarkdownCollaborativeUndo: Sendable {
    public let canRedo: @MainActor @Sendable () -> Bool
    public let canUndo: @MainActor @Sendable () -> Bool
    public let redo: @MainActor @Sendable () -> Void
    public let undo: @MainActor @Sendable () -> Void

    public init(
        canRedo: @escaping @MainActor @Sendable () -> Bool,
        canUndo: @escaping @MainActor @Sendable () -> Bool,
        redo: @escaping @MainActor @Sendable () -> Void,
        undo: @escaping @MainActor @Sendable () -> Void,
    ) {
        self.canRedo = canRedo
        self.canUndo = canUndo
        self.redo = redo
        self.undo = undo
    }
}

/// Lightweight `UndoManager` proxy that routes system undo/redo gestures and shortcuts
/// through ``MarkdownCollaborativeUndo`` while ignoring raw character-offset registrations.
@MainActor
final class CollaborativeUndoManagerProxy: UndoManager {
    var collaborativeUndo: MarkdownCollaborativeUndo

    private var isPerformingRedo = false
    private var isPerformingUndo = false

    override nonisolated var canRedo: Bool {
        MainActor.assumeIsolated { collaborativeUndo.canRedo() }
    }

    override nonisolated var canUndo: Bool {
        MainActor.assumeIsolated { collaborativeUndo.canUndo() }
    }

    override nonisolated var isRedoing: Bool {
        MainActor.assumeIsolated { isPerformingRedo }
    }

    override nonisolated var isUndoing: Bool {
        MainActor.assumeIsolated { isPerformingUndo }
    }

    init(collaborativeUndo: MarkdownCollaborativeUndo) {
        self.collaborativeUndo = collaborativeUndo
        super.init()
        super.disableUndoRegistration()
    }

    override nonisolated func enableUndoRegistration() {}

    override nonisolated func redo() {
        MainActor.assumeIsolated {
            isPerformingRedo = true
            defer { isPerformingRedo = false }
            collaborativeUndo.redo()
        }
    }

    override nonisolated func registerUndo(withTarget _: Any, selector _: Selector, object _: Any?) {}

    override nonisolated func removeAllActions() {}

    override nonisolated func removeAllActions(withTarget _: Any) {}

    override nonisolated func undo() {
        MainActor.assumeIsolated {
            isPerformingUndo = true
            defer { isPerformingUndo = false }
            collaborativeUndo.undo()
        }
    }

    override nonisolated func undoNestedGroup() {
        undo()
    }
}
