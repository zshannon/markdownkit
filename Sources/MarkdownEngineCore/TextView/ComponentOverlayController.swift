//
//  ComponentOverlayController.swift
//  MarkdownEngine
//
//  Keeps one live view per directive the editor shows as a component, and puts
//  it over the space `MarkdownStyler+Components` leaves for it. Every view is
//  found again through the ID its directive's source carries in the storage, so
//  it outlives edits around the directive and rewrites of the directive itself.
//

#if os(macOS)
    import AppKit
#else
    import UIKit
#endif
import SwiftUI

@MainActor
final class ComponentOverlayController {
    @MainActor
    private final class Entry {
        /// The character that holds the view's space, or nil while the source shows.
        var anchor: Int?
        let box: any HostedComponentBox
        var isDeferredOffscreen = false
        let key: MarkdownComponentRegistry.Key
        /// Where the source was last seen, to tell which view was whose once an ID is lost.
        var location: Int
        var source: String
        var view: PlatformView { box.viewController.view }

        init(box: any HostedComponentBox, key: MarkdownComponentRegistry.Key, location: Int, source: String) {
            self.box = box
            self.key = key
            self.location = location
            self.source = source
        }
    }

    /// A directive the editor has a component for.
    private struct Candidate {
        let directive: MarkdownDirective
        let index: Int
        let registration: MarkdownComponentRegistration
        let source: String
    }

    var hasDeferredOffscreenEntries: Bool { entries.values.contains(where: \.isDeferredOffscreen) }
    var isEmpty: Bool { entries.isEmpty }

    private var entries: [Int: Entry] = [:]
    private var lastID = 0

    // MARK: Views

    /// The live view behind an ID, if there is one.
    func box(_ id: Int) -> any HostedComponentBox? {
        entries[id]?.box
    }

    /// Brings the views of the directives at `indices` up to date with their source and measures them
    /// for a column of `width`. `active` ones show their source, but keep the view they had.
    func resolve(
        _ indices: [Int],
        active: Set<Int>,
        in view: PlatformEditorTextView,
        tokens: [MarkdownToken],
        width: CGFloat,
    ) -> [Int: StyledComponent] {
        guard let storage = view.mdTextStorage, let tracker = view.mdEditTracker else { return [:] }
        let text = storage.string as NSString
        let candidates = indices.compactMap { index -> Candidate? in
            guard let (directive, registration) = tracker.registeredComponent(at: index, in: text, tokens: tokens)
            else { return nil }
            return Candidate(
                directive: directive, index: index, registration: registration,
                source: text.substring(with: tokens[index].range),
            )
        }
        guard !candidates.isEmpty else { return [:] }
        let ids = owners(of: candidates, storage: storage, tokens: tokens)

        var result: [Int: StyledComponent] = [:]
        for candidate in candidates {
            let id = ids[candidate.index]
            let entry = id.flatMap { entries[$0] }
            entry?.location = tokens[candidate.index].range.location
            entry?.source = candidate.source
            if active.contains(candidate.index) {
                entry?.view.isHidden = true
                result[candidate.index] = StyledComponent(id: id, presentation: .source)
                continue
            }
            do {
                let (id, box) = try show(candidate, at: tokens[candidate.index].range.location, id: id, in: view)
                result[candidate.index] = StyledComponent(
                    id: id,
                    presentation: .rendered(box.sizeThatFits(width: width)),
                )
            } catch {
                entry?.view.isHidden = true
                result[candidate.index] = StyledComponent(
                    id: id, presentation: .invalid(message: error.localizedDescription),
                )
            }
        }
        return result
    }

    /// Hands the views the closures of a new registry. False if one of them needs a new view.
    func refresh(isEditable: Bool, registry: MarkdownComponentRegistry?) -> Bool {
        var isCurrent = true
        for (id, entry) in entries {
            entry.box.update(isEditable: isEditable)
            guard registry?[entry.key]?.refresh(entry.box) != true else { continue }
            remove(id)
            isCurrent = false
        }
        return isCurrent
    }

    func removeAll() {
        for id in Array(entries.keys) { remove(id) }
    }

    private func remove(_ id: Int) {
        entries.removeValue(forKey: id)?.view.removeFromSuperview()
    }

    private func show(
        _ candidate: Candidate, at location: Int, id: Int?, in view: PlatformEditorTextView,
    ) throws -> (Int, any HostedComponentBox) {
        if let id, let entry = entries[id] {
            try entry.box.update(candidate.directive, isEditable: view.isEditable)
            return (id, entry.box)
        }
        let id = lastID + 1
        let box = try candidate.registration.makeHost(
            candidate.directive,
            view.isEditable,
            view.componentActions(for: id),
        )
        lastID = id
        box.onSizeChange = { [weak view] in view?.scheduleComponentOverlayUpdate() }
        box.viewController.view.isHidden = true
        view.observeTouches(ofComponent: id, on: box.viewController.view)
        entries[id] = Entry(
            box: box, key: candidate.registration.key, location: location, source: candidate.source,
        )
        return (id, box)
    }

    /// The ID of the view that belongs to each directive. Source that came in with the whole text
    /// carries none, so it takes over a view that lost its own: the one with the same source if
    /// there is one, or else the next one of the same component.
    private func owners(
        of candidates: [Candidate], storage: NSTextStorage, tokens: [MarkdownToken],
    ) -> [Int: Int] {
        var free = Set(entries.keys)
        var ids: [Int: Int] = [:]
        for index in tokens.indices where tokens[index].kind.isDirective {
            let id = storage.attribute(.componentID, at: tokens[index].range.location, effectiveRange: nil) as? Int
            if let id, free.remove(id) != nil { ids[index] = id }
        }
        for candidate in candidates {
            guard let id = ids[candidate.index], entries[id]?.key != candidate.registration.key else { continue }
            ids[candidate.index] = nil
        }
        guard !free.isEmpty else { return ids }
        let orphans = free.sorted { (entries[$0]?.location ?? 0) < (entries[$1]?.location ?? 0) }
        for matchesSource in [true, false] {
            for candidate in candidates where ids[candidate.index] == nil {
                guard let id = orphans.first(where: { id in
                    guard free.contains(id), let entry = entries[id], entry.key == candidate.registration.key else {
                        return false
                    }
                    return !matchesSource || entry.source == candidate.source
                }) else { continue }
                free.remove(id)
                ids[candidate.index] = id
            }
        }
        return ids
    }

    // MARK: Places

    /// Finds every directive in the text again, puts the views over their space, and lets go of those
    /// whose directive is gone. Returns the source of every directive whose view takes another size
    /// than the text has made room for.
    func update(in view: PlatformEditorTextView) -> [NSRange] {
        guard !entries.isEmpty, let storage = view.mdTextStorage else { return [] }
        var sources: [Int: NSRange] = [:]
        storage.enumerateAttribute(.componentID, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
            if let id = value as? Int, sources[id] == nil { sources[id] = range }
        }
        for (id, entry) in entries {
            guard let source = sources[id] else {
                remove(id)
                continue
            }
            entry.anchor = nil
            storage.enumerateAttribute(.componentAnchor, in: source) { value, range, stop in
                guard value != nil else { return }
                entry.anchor = range.location
                stop.pointee = true
            }
        }
        return place(in: view).compactMap { sources[$0] }
    }

    #if os(macOS)
        /// The text view moves in the container that holds it and its overlays.
        func shift(by delta: CGPoint) {
            for entry in entries.values where entry.view.superview is NativeTextViewContainer {
                entry.view.frame.origin.x += delta.x
                entry.view.frame.origin.y += delta.y
            }
        }
    #endif

    /// Moves the views to where their space is now, and hides those that are nowhere near the viewport.
    /// Cheap enough for every scroll, so it leaves alone what an edit has moved since the last update.
    /// Returns the IDs of the views that don't have the size the text has made room for.
    @discardableResult
    func place(in view: PlatformEditorTextView) -> [Int] {
        guard !entries.isEmpty, let bridge = view.layoutBridge, let storage = view.mdTextStorage else { return [] }
        let host = view.overlayHost
        let nearby = view.nearbyCharacters
        let origin = view.overlayOrigin
        var outgrown: [Int] = []
        for (id, entry) in entries {
            guard let anchor = entry.anchor, anchor < storage.length,
                  storage.attribute(.componentID, at: anchor, effectiveRange: nil) as? Int == id,
                  let space = (storage.attribute(.componentAnchor, at: anchor, effectiveRange: nil) as? NSValue)?.mdRect
            else { continue }
            // Hiding the view that is being typed in would take the keyboard from it.
            entry.isDeferredOffscreen = nearby.map { !$0.contains(anchor) } == true && !entry.view.holdsKeyboard
            guard !entry.isDeferredOffscreen, let segment = bridge.segment(at: anchor) else {
                entry.view.isHidden = true
                continue
            }
            let size = entry.box.size
            if size != space.size { outgrown.append(id) }
            // Only a component inside a line hangs from the baseline.
            let top = segment.rect.minY + (space.minY < 0 ? segment.baseline + space.minY : 0)
            let frame = CGRect(
                x: origin.x + segment.rect.minX,
                y: origin.y + top,
                width: size.width,
                height: size.height,
            )
            if entry.view.superview !== host { host.addSubview(entry.view) }
            if entry.view.frame != frame { entry.view.frame = frame }
            entry.view.isHidden = false
        }
        return outgrown
    }

    #if !os(macOS)
        /// Whether a touch at `point` belongs to a component rather than to the text.
        func containsOverlay(at point: CGPoint, in view: MarkdownUITextView) -> Bool {
            entries.values.contains { entry in
                !entry.view.isHidden && entry.view.superview === view && entry.view.frame.contains(point)
            }
        }
    #endif
}

extension PlatformView {
    /// Whether what the user types goes to this view, or to one in it.
    var holdsKeyboard: Bool {
        #if os(macOS)
            (window?.firstResponder as? NSView)?.isDescendant(of: self) == true
        #else
            isFirstResponder || subviews.contains(where: \.holdsKeyboard)
        #endif
    }
}
