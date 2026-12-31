//
//  AnnotationOverlayController.swift
//  MarkdownEngine
//
//  Reconciles declarative `MarkdownAnnotation` entries into behind-text
//  `EditorHighlight` records and hosted SwiftUI overlay views aligned to
//  each highlight's bounding rectangle.
//

#if os(macOS)
    import AppKit
#else
    import UIKit
#endif
import Foundation
import SwiftUI

#if os(macOS)
    typealias PlatformHostingController = NSHostingController
    typealias PlatformView = NSView
#else
    typealias PlatformHostingController = UIHostingController
    typealias PlatformView = UIView
#endif

/// Hosts a view on top of the text, whose layout alone decides where it goes.
@MainActor
func makeOverlayHostingController<Content: View>(rootView: Content) -> PlatformHostingController<Content> {
    let host = PlatformHostingController(rootView: rootView)
    host.safeAreaRegions = []
    host.sizingOptions = []
    #if !os(macOS)
        host.view.backgroundColor = .clear
    #endif
    host.view.clipsToBounds = false
    return host
}

@MainActor
final class AnnotationOverlayController {
    enum AnnotationKey: Hashable {
        case explicit(AnyHashable, occurrence: Int)
        case positional(Int)

        var highlightId: String {
            switch self {
            case let .explicit(id, occurrence):
                "annotation:explicit:\(String(reflecting: id)):\(occurrence)"
            case let .positional(index):
                "annotation:positional:\(index)"
            }
        }
    }

    private struct HighlightSignature: Equatable {
        let color: Color
        let key: AnnotationKey
        let range: NSRange
        let style: MarkdownHighlightStyle
    }

    private final class HostedEntry {
        var alignment: Alignment
        let host: PlatformHostingController<AnyView>
        var isDeferredOffscreen = false
        var range: NSRange

        init(alignment: Alignment, host: PlatformHostingController<AnyView>, range: NSRange) {
            self.alignment = alignment
            self.host = host
            self.range = range
        }
    }

    private var entries: [AnnotationKey: HostedEntry] = [:]
    private var explicitIDByHighlightID: [String: AnyHashable] = [:]
    private var highlightIDByExplicitID: [AnyHashable: String] = [:]
    private var lastHighlightSignatures: [HighlightSignature] = []

    var hasDeferredOffscreenEntries: Bool {
        entries.values.contains(where: \.isDeferredOffscreen)
    }

    var isEmpty: Bool {
        entries.isEmpty
    }

    func explicitID(forHighlightID id: String) -> AnyHashable? {
        explicitIDByHighlightID[id]
    }

    func highlightID(forExplicitID id: AnyHashable) -> String? {
        highlightIDByExplicitID[id]
    }

    private func resolveKeys(_ annotations: [MarkdownAnnotation]) -> [AnnotationKey] {
        var occurrences: [AnyHashable: Int] = [:]
        return annotations.enumerated().map { index, annotation in
            guard let id = annotation.id else {
                return .positional(index)
            }
            let count = occurrences[id, default: 0]
            occurrences[id] = count + 1
            return .explicit(id, occurrence: count)
        }
    }

    private static func frameDiffers(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.origin.x - b.origin.x) > 0.25
            || abs(a.origin.y - b.origin.y) > 0.25
            || abs(a.size.width - b.size.width) > 0.25
            || abs(a.size.height - b.size.height) > 0.25
    }

    func removeAll() {
        for entry in entries.values {
            entry.host.view.removeFromSuperview()
        }
        entries.removeAll()
        explicitIDByHighlightID.removeAll()
        highlightIDByExplicitID.removeAll()
        lastHighlightSignatures.removeAll()
    }

    private func reconcile(
        _ annotations: [MarkdownAnnotation],
        docLength: Int,
        hostView: PlatformView,
        applyHighlights: ([EditorHighlight]) -> Void,
        reposition: () -> Void,
    ) {
        let keys = resolveKeys(annotations)

        var newSignatures: [HighlightSignature] = []
        var newExplicitIDByHighlightID: [String: AnyHashable] = [:]
        var newHighlightIDByExplicitID: [AnyHashable: String] = [:]
        var activeViewKeys: Set<AnnotationKey> = []

        for (annotation, key) in zip(annotations, keys) {
            guard let clamped = annotation.clampedNSRange(documentLength: docLength) else {
                continue
            }
            newSignatures.append(HighlightSignature(
                color: annotation.highlight,
                key: key,
                range: clamped,
                style: annotation.highlightStyle,
            ))
            if case let .explicit(explicitID, _) = key {
                let highlightID = key.highlightId
                newExplicitIDByHighlightID[highlightID] = explicitID
                if newHighlightIDByExplicitID[explicitID] == nil {
                    newHighlightIDByExplicitID[explicitID] = highlightID
                }
            }

            guard let content = annotation.content else { continue }
            activeViewKeys.insert(key)

            if let entry = entries[key] {
                entry.host.rootView = content
                entry.range = clamped
                entry.alignment = annotation.alignment
                if entry.host.view.superview !== hostView {
                    hostView.addSubview(entry.host.view)
                }
            } else {
                let host = makeOverlayHostingController(rootView: content)
                host.view.isHidden = true
                hostView.addSubview(host.view)
                entries[key] = HostedEntry(alignment: annotation.alignment, host: host, range: clamped)
            }
        }

        explicitIDByHighlightID = newExplicitIDByHighlightID
        highlightIDByExplicitID = newHighlightIDByExplicitID

        if newSignatures != lastHighlightSignatures {
            lastHighlightSignatures = newSignatures
            applyHighlights(newSignatures.map {
                EditorHighlight(
                    color: .mdVerbatim($0.color),
                    id: $0.key.highlightId,
                    range: $0.range,
                    style: $0.style,
                )
            })
        }

        for key in Array(entries.keys) where !activeViewKeys.contains(key) {
            entries[key]?.host.view.removeFromSuperview()
            entries.removeValue(forKey: key)
        }

        reposition()
    }

    #if os(macOS)
        func reconcile(_ annotations: [MarkdownAnnotation], in textView: NativeTextView) {
            reconcile(
                annotations,
                docLength: textView.textStorage?.length ?? 0,
                hostView: textView.overlayHost,
                applyHighlights: { textView.annotationHighlights = $0 },
                reposition: { textView.scheduleAnnotationOverlayReposition() },
            )
        }

        func shiftOverlays(by delta: CGPoint) {
            guard !entries.isEmpty, delta != .zero else { return }
            for entry in entries.values {
                guard entry.host.view.superview is NativeTextViewContainer else { continue }
                var frame = entry.host.view.frame
                frame.origin.x += delta.x
                frame.origin.y += delta.y
                entry.host.view.frame = frame
            }
        }
    #else
        func reconcile(_ annotations: [MarkdownAnnotation], in textView: MarkdownUITextView) {
            reconcile(
                annotations,
                docLength: textView.textStorage.length,
                hostView: textView,
                applyHighlights: { textView.annotationHighlights = $0 },
                reposition: { textView.repositionAnnotationOverlays() },
            )
        }

    #endif

    func reposition(forceAll: Bool = true, in textView: PlatformEditorTextView) {
        guard !entries.isEmpty, let bridge = textView.layoutBridge else { return }
        let docLength = textView.mdTextStorage?.length ?? 0
        let origin = textView.overlayOrigin
        #if os(macOS)
            let hostView = textView.overlayHost
            let isRTL = textView.userInterfaceLayoutDirection == .rightToLeft
        #else
            let isRTL = textView.effectiveUserInterfaceLayoutDirection == .rightToLeft
        #endif
        let visibleCharRange = textView.nearbyCharacters

        for entry in entries.values {
            #if os(macOS)
                if entry.host.view.superview !== hostView { hostView.addSubview(entry.host.view) }
            #endif
            guard let clamped = MarkdownAnnotation.clampedNSRange(
                lowerBound: entry.range.location,
                upperBound: NSMaxRange(entry.range),
                documentLength: docLength,
            ) else {
                entry.isDeferredOffscreen = false
                entry.host.view.isHidden = true
                continue
            }
            let wasDeferred = entry.isDeferredOffscreen
            if let window = visibleCharRange,
               NSMaxRange(clamped) < window.lowerBound || clamped.location > window.upperBound
            {
                entry.isDeferredOffscreen = true
                entry.host.view.isHidden = true
                continue
            }
            entry.isDeferredOffscreen = false
            if !forceAll, !wasDeferred {
                continue
            }
            let box = bridge.annotationBoundingRect(forCharacterRange: clamped)
            guard box != .zero else {
                entry.isDeferredOffscreen = true
                entry.host.view.isHidden = true
                continue
            }
            let highlightRect = box.offsetBy(dx: origin.x, dy: origin.y)
            let measured = entry.host.sizeThatFits(in: highlightRect.size)
            let frame = MarkdownAnnotation.alignedFrame(
                for: measured,
                in: highlightRect,
                alignment: entry.alignment,
                isRightToLeft: isRTL,
            )
            entry.host.view.isHidden = false
            if Self.frameDiffers(entry.host.view.frame, frame) {
                entry.host.view.frame = frame
            }
        }
    }

    #if !os(macOS)
        func containsOverlay(at pointInTextView: CGPoint, in textView: MarkdownUITextView) -> Bool {
            for entry in entries.values {
                guard let view = entry.host.view,
                      !view.isHidden, view.alpha > 0.01, view.superview != nil,
                      view.isUserInteractionEnabled else { continue }
                let localPoint = textView.convert(pointInTextView, to: view)
                if view.hitTest(localPoint, with: nil) != nil {
                    return true
                }
            }
            return false
        }
    #endif
}

/// Where views on top of the text go.
@MainActor
extension PlatformEditorTextView {
    /// The characters on screen and some beyond, or nil if the text is too short to hide what isn't.
    var nearbyCharacters: ClosedRange<Int>? {
        let docLength = mdTextStorage?.length ?? 0
        #if os(macOS)
            let viewport = visibleRect
            guard docLength > 2000, viewport.height > 1 else { return nil }
            let x = textContainerOrigin.x + 8
            let first = characterIndexForInsertion(at: CGPoint(x: x, y: viewport.minY))
            let last = characterIndexForInsertion(at: CGPoint(x: x, y: viewport.maxY))
            guard first != NSNotFound, last != NSNotFound else { return nil }
        #else
            guard docLength > 2000, bounds.height > 1,
                  let top = closestPosition(to: CGPoint(x: textContainerInset.left + 8, y: contentOffset.y)),
                  let bottom = closestPosition(to: CGPoint(
                      x: textContainerInset.left + 8,
                      y: contentOffset.y + bounds.height,
                  ))
            else { return nil }
            let first = offset(from: beginningOfDocument, to: top)
            let last = offset(from: beginningOfDocument, to: bottom)
        #endif
        return min(first, last) - 500 ... max(first, last) + 500
    }

    /// On the Mac a sibling of the text view, which then never sees the events meant for the overlay.
    var overlayHost: PlatformView {
        #if os(macOS)
            (superview as? NativeTextViewContainer) ?? self
        #else
            self
        #endif
    }

    /// The text container's origin in `overlayHost`.
    var overlayOrigin: CGPoint {
        #if os(macOS)
            let offset = overlayHost === self ? .zero : frame.origin
            return CGPoint(x: offset.x + textContainerOrigin.x, y: offset.y + textContainerOrigin.y)
        #else
            CGPoint(x: textContainerInset.left, y: textContainerInset.top)
        #endif
    }

    func scheduleAnnotationOverlayReposition(forceAll: Bool = true) {
        guard !annotationOverlays.isEmpty else { return }
        guard let runtime = mdEditTracker?.runtime else {
            annotationOverlays.reposition(forceAll: forceAll, in: self)
            return
        }
        runtime.present(PresentationWork(annotations: forceAll ? .all : .visible))
    }

    func repositionAnnotationOverlays(forceAll: Bool = true) {
        guard !annotationOverlays.isEmpty else { return }
        // An immediate pass can run inside layout. Keep any queued post-layout
        // pass so hosted SwiftUI views use their settled TextKit geometry.
        annotationOverlays.reposition(forceAll: forceAll, in: self)
    }
}
