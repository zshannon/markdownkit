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

@MainActor
final class AnnotationOverlayController {
    enum AnnotationKey: Hashable {
        case explicit(AnyHashable, occurrence: Int)
        case positional(Int)

        var highlightId: String {
            switch self {
            case let .explicit(id, occurrence):
                return "annotation:explicit:\(String(reflecting: id)):\(occurrence)"
            case let .positional(index):
                return "annotation:positional:\(index)"
            }
        }
    }

    private struct HighlightSignature: Equatable {
        let color: Color
        let key: AnnotationKey
        let range: NSRange
    }

    #if os(macOS)
    private typealias PlatformHostingController = NSHostingController<AnyView>
    private typealias PlatformView = NSView
    #else
    private typealias PlatformHostingController = UIHostingController<AnyView>
    private typealias PlatformView = UIView
    #endif

    private final class HostedEntry {
        var alignment: Alignment
        let host: PlatformHostingController
        var isDeferredOffscreen = false
        var range: NSRange

        init(alignment: Alignment, host: PlatformHostingController, range: NSRange) {
            self.alignment = alignment
            self.host = host
            self.range = range
        }
    }

    private var entries: [AnnotationKey: HostedEntry] = [:]
    private var lastHighlightSignatures: [HighlightSignature] = []

    var hasDeferredOffscreenEntries: Bool {
        entries.values.contains(where: \.isDeferredOffscreen)
    }

    var isEmpty: Bool {
        entries.isEmpty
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

    private func makeHostingController(rootView: AnyView) -> PlatformHostingController {
        let host = PlatformHostingController(rootView: rootView)
        host.safeAreaRegions = []
        host.sizingOptions = []
        #if os(macOS)
        host.view.clipsToBounds = false
        #else
        host.view.backgroundColor = .clear
        host.view.clipsToBounds = false
        #endif
        return host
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
        lastHighlightSignatures.removeAll()
    }

    private func reconcile(
        _ annotations: [MarkdownAnnotation],
        docLength: Int,
        hostView: PlatformView,
        applyHighlights: ([EditorHighlight]) -> Void,
        reposition: () -> Void
    ) {
        let keys = resolveKeys(annotations)

        var newSignatures: [HighlightSignature] = []
        var activeViewKeys: Set<AnnotationKey> = []

        for (annotation, key) in zip(annotations, keys) {
            guard let clamped = annotation.clampedNSRange(documentLength: docLength) else {
                continue
            }
            newSignatures.append(HighlightSignature(color: annotation.highlight, key: key, range: clamped))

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
                let host = makeHostingController(rootView: content)
                host.view.isHidden = true
                hostView.addSubview(host.view)
                entries[key] = HostedEntry(alignment: annotation.alignment, host: host, range: clamped)
            }
        }

        if newSignatures != lastHighlightSignatures {
            lastHighlightSignatures = newSignatures
            applyHighlights(newSignatures.map {
                EditorHighlight(color: .mdVerbatim($0.color), id: $0.key.highlightId, range: $0.range)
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
        let hostView: NSView = (textView.superview as? NativeTextViewContainer) ?? textView
        reconcile(
            annotations,
            docLength: textView.textStorage?.length ?? 0,
            hostView: hostView,
            applyHighlights: { textView.annotationHighlights = $0 },
            reposition: { textView.scheduleAnnotationOverlayReposition() }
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
            reposition: { textView.repositionAnnotationOverlays() }
        )
    }

    #endif

    func reposition(forceAll: Bool = true, in textView: PlatformEditorTextView) {
        guard !entries.isEmpty, let bridge = textView.layoutBridge else { return }
        let docLength = textView.mdTextStorage?.length ?? 0
        #if os(macOS)
        let hostView: NSView = (textView.superview as? NativeTextViewContainer) ?? textView
        let offset = hostView === textView ? CGPoint.zero : textView.frame.origin
        let origin = CGPoint(x: offset.x + textView.textContainerOrigin.x, y: offset.y + textView.textContainerOrigin.y)
        let isRTL = textView.userInterfaceLayoutDirection == .rightToLeft
        #else
        let origin = CGPoint(x: textView.textContainerInset.left, y: textView.textContainerInset.top)
        let isRTL = textView.effectiveUserInterfaceLayoutDirection == .rightToLeft
        #endif

        let visibleCharRange: ClosedRange<Int>? = {
            #if os(macOS)
            let viewport = textView.visibleRect
            guard docLength > 2000, viewport.height > 1 else { return nil }
            let x = textView.textContainerOrigin.x + 8
            let first = textView.characterIndexForInsertion(at: CGPoint(x: x, y: viewport.minY))
            let last = textView.characterIndexForInsertion(at: CGPoint(x: x, y: viewport.maxY))
            guard first != NSNotFound, last != NSNotFound else { return nil }
            #else
            guard docLength > 2000, textView.bounds.height > 1,
                  let top = textView.closestPosition(to: CGPoint(x: textView.textContainerInset.left + 8, y: textView.contentOffset.y)),
                  let bottom = textView.closestPosition(to: CGPoint(x: textView.textContainerInset.left + 8, y: textView.contentOffset.y + textView.bounds.height))
            else { return nil }
            let first = textView.offset(from: textView.beginningOfDocument, to: top)
            let last = textView.offset(from: textView.beginningOfDocument, to: bottom)
            #endif
            let low = min(first, last) - 500
            let high = max(first, last) + 500
            return low...high
        }()

        for entry in entries.values {
            #if os(macOS)
            if entry.host.view.superview !== hostView { hostView.addSubview(entry.host.view) }
            #endif
            guard let clamped = MarkdownAnnotation.clampedNSRange(
                lowerBound: entry.range.location,
                upperBound: NSMaxRange(entry.range),
                documentLength: docLength
            ) else {
                entry.isDeferredOffscreen = false
                entry.host.view.isHidden = true
                continue
            }
            let wasDeferred = entry.isDeferredOffscreen
            if let window = visibleCharRange,
               NSMaxRange(clamped) < window.lowerBound || clamped.location > window.upperBound {
                entry.isDeferredOffscreen = true
                entry.host.view.isHidden = true
                continue
            }
            entry.isDeferredOffscreen = false
            if !forceAll && !wasDeferred {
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
                isRightToLeft: isRTL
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

@MainActor
extension PlatformEditorTextView {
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
