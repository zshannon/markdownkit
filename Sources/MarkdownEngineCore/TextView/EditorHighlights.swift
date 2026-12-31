//
//  EditorHighlights.swift
//  MarkdownEngine
//
//  Colored highlights an embedder paints behind ranges of the text without changing it (annotations kept
//  outside the file). The engine draws them, keeps them on their text while the user types, and reports
//  clicks; the embedder owns what they mean.
//

#if os(macOS)
    import AppKit
#else
    import UIKit
#endif
import Foundation

public struct EditorHighlight: Hashable, Identifiable, Sendable {
    /// Drawn as is, so pick one with some transparency: the text stays readable through it.
    public var color: PlatformColor
    public let id: String
    /// UTF-16 range in the markdown source.
    public var range: NSRange
    public var style: MarkdownHighlightStyle

    public init(
        color: PlatformColor,
        id: String,
        range: NSRange,
        style: MarkdownHighlightStyle = .line,
    ) {
        self.color = color
        self.id = id
        self.range = range
        self.style = style
    }
}

extension EditorHighlight {
    public init(
        id: String,
        range: NSRange,
        color: PlatformColor,
        style: MarkdownHighlightStyle = .line,
    ) {
        self.init(color: color, id: id, range: range, style: style)
    }

    /// Where this highlight is after `edit` replaced `oldLength` characters at `edit.location` with
    /// `edit.length` new ones. Typing inside grows it, typing right at either end stays outside it, and
    /// nil means the edit swallowed it.
    func moved(forEditAt location: Int, newLength: Int, oldLength: Int) -> EditorHighlight? {
        let delta = newLength - oldLength
        let oldEnd = location + oldLength
        func map(_ p: Int, isStart: Bool) -> Int {
            if p < location || (p == location && !isStart && oldLength == 0) { return p }
            if p == location, isStart { return oldLength == 0 ? p + delta : p }
            if p >= oldEnd { return p + delta }
            return location + (isStart ? newLength : 0) // inside the replaced text: snap to its edge
        }
        var copy = self
        let start = map(range.location, isStart: true)
        let end = map(NSMaxRange(range), isStart: false)
        guard end > start else { return nil }
        copy.range = NSRange(location: start, length: end - start)
        return copy
    }
}

extension [EditorHighlight] {
    /// The highlight under character `index`.
    func highlight(at index: Int) -> EditorHighlight? {
        last { NSLocationInRange(index, $0.range) }
    }

    /// Ranges that need redrawing when going from `old` to `self`: whatever was added, removed or changed.
    func changedRanges(from old: [EditorHighlight]) -> [NSRange] {
        // Count the complete value. IDs can repeat and removing one of two
        // identical translucent highlights still changes the painted result.
        var counts: [EditorHighlight: Int] = [:]
        for highlight in old { counts[highlight, default: 0] += 1 }
        var out: [NSRange] = []
        for highlight in self {
            if counts[highlight, default: 0] > 0 {
                counts[highlight, default: 0] -= 1
            } else {
                out.append(highlight.range)
            }
        }
        for highlight in old where counts[highlight, default: 0] > 0 {
            counts[highlight, default: 0] -= 1
            out.append(highlight.range)
        }
        return out
    }

    func moved(forEditAt location: Int, newLength: Int, oldLength: Int) -> [EditorHighlight] {
        compactMap { $0.moved(forEditAt: location, newLength: newLength, oldLength: oldLength) }
    }
}

/// Keeps a view's highlights on their text while the storage is edited. `editedRange` covers whole
/// paragraphs, so the real change is found by comparing with a snapshot of the text before.
@MainActor
final class HighlightTracker: NSObject {
    /// (location, replaced length, new length) of each character edit.
    var onEdit: (@MainActor (Int, Int, Int) -> Void)?
    private var snapshot: NSString = ""
    private weak var storage: NSTextStorage?

    func track(_ newStorage: NSTextStorage?) {
        guard newStorage !== storage else { return }
        if let storage { NotificationCenter.default.removeObserver(
            self,
            name: NSTextStorage.didProcessEditingNotification,
            object: storage,
        ) }
        storage = newStorage
        snapshot = NSString(string: newStorage?.string ?? "")
        if let newStorage {
            NotificationCenter.default.addObserver(self, selector: #selector(didProcess(_:)),
                                                   name: NSTextStorage.didProcessEditingNotification,
                                                   object: newStorage)
        }
    }

    @objc private func didProcess(_ note: Notification) {
        guard let onEdit, let s = note.object as? NSTextStorage,
              s.editedMask.contains(.editedCharacters) else { return }
        let new = NSString(string: s.string)
        defer { snapshot = new }
        let edited = s.editedRange
        let oldRegion = edited.length - s.changeInLength
        guard oldRegion >= 0, edited.location + oldRegion <= snapshot.length, NSMaxRange(edited) <= new.length else {
            onEdit(0, snapshot.length, new.length) // can't tell what changed: treat it as a full replace
            return
        }
        var prefix = 0
        let most = min(oldRegion, edited.length)
        while prefix < most,
              snapshot.character(at: edited.location + prefix) == new
                  .character(at: edited.location + prefix) { prefix += 1 }
        var suffix = 0
        while suffix < most - prefix,
              snapshot.character(at: edited.location + oldRegion - 1 - suffix) == new
                  .character(at: NSMaxRange(edited) - 1 - suffix) { suffix += 1 }
        let old = oldRegion - prefix - suffix, added = edited.length - prefix - suffix
        guard old > 0 || added > 0 else { return }
        onEdit(edited.location + prefix, old, added)
    }

    deinit { NotificationCenter.default.removeObserver(self) }
}

extension PlatformEditorTextView {
    /// Runs `replace`, which puts another document in the editor. The highlights are the host's to change and
    /// may already be the new document's, so they stay as they are instead of following the old text out.
    func replaceDocument(_ replace: () -> Void) {
        highlightTracker.track(nil)
        replace()
        highlightTracker.track(highlights.isEmpty ? nil : mdTextStorage)
    }
}

// MARK: Selection menu

/// An item the host adds to the menu shown for a text selection (Mac context menu, iOS edit menu).
public struct EditorMenuEntry {
    public var title: String
    public var systemImage: String?
    public var children: [EditorMenuEntry]
    public var action: (() -> Void)?

    public init(
        title: String,
        systemImage: String? = nil,
        children: [EditorMenuEntry] = [],
        action: (() -> Void)? = nil,
    ) {
        self.title = title
        self.systemImage = systemImage
        self.children = children
        self.action = action
    }
}

#if os(macOS)
    import AppKit

    private final class EntryMenuItem: NSMenuItem {
        var handler: (() -> Void)?
        @objc func run() { handler?() }
    }

    @MainActor
    extension EditorMenuEntry {
        func menuItem() -> NSMenuItem {
            let item = EntryMenuItem(
                title: title,
                action: children.isEmpty ? #selector(EntryMenuItem.run) : nil,
                keyEquivalent: "",
            )
            item.target = item
            item.handler = action
            if let systemImage { item.image = NSImage(systemSymbolName: systemImage, accessibilityDescription: nil) }
            if !children.isEmpty {
                let submenu = NSMenu(title: title)
                for child in children { submenu.addItem(child.menuItem()) }
                item.submenu = submenu
            }
            return item
        }
    }
#elseif os(iOS)
    import UIKit

    @MainActor
    extension EditorMenuEntry {
        func menuElement() -> UIMenuElement {
            let image = systemImage.flatMap { UIImage(systemName: $0) }
            if !children
                .isEmpty { return UIMenu(title: title, image: image, children: children.map { $0.menuElement() }) }
            return UIAction(title: title, image: image) { [action] _ in action?() }
        }
    }
#endif
