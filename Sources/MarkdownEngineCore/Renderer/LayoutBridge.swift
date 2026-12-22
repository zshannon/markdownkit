//
//  LayoutBridge.swift
//  MarkdownEngine
//
//  Created by Luca Chen on 12.04.26.
//
//  Thin helper around TextKit 2's NSTextLayoutManager for the handful of
//  character-range queries the editor needs.

#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Line height from the bridge, or a font-metric fallback when no bridge is available.
func layoutBridgeDefaultLineHeight(for font: PlatformFont, using bridge: LayoutBridge? = nil) -> CGFloat {
    bridge?.defaultLineHeight(for: font)
        ?? (font.ascender - font.descender + font.leading)
}

final class LayoutBridge {
    private let textLayoutManager: NSTextLayoutManager

    init(_ textLayoutManager: NSTextLayoutManager) {
        self.textLayoutManager = textLayoutManager
    }

    private var textContentStorage: NSTextContentStorage? {
        textLayoutManager.textContentManager as? NSTextContentStorage
    }

    private func textRange(for range: NSRange) -> NSTextRange? {
        guard let tcs = textContentStorage,
              let start = tcs.location(tcs.documentRange.location, offsetBy: range.location),
              let end = tcs.location(start, offsetBy: range.length) else { return nil }
        return NSTextRange(location: start, end: end)
    }

    func defaultLineHeight(for font: PlatformFont) -> CGFloat {
        font.ascender - font.descender + font.leading
    }

    func boundingRect(forCharacterRange range: NSRange, in textContainer: NSTextContainer) -> CGRect {
        guard let textRange = textRange(for: range) else { return .zero }
        var result = CGRect.null
        textLayoutManager.enumerateTextSegments(
            in: textRange, type: .standard, options: []
        ) { _, rect, _, _ in
            result = result.isNull ? rect : result.union(rect)
            return true
        }
        return result.isNull ? .zero : result
    }

    /// Union bounding rectangle of `range`, ignoring zero-width blank-line segments
    /// when non-empty segments exist so indented multi-paragraph spans keep their true `minX`.
    func highlightBoundingRect(forCharacterRange range: NSRange) -> CGRect {
        guard let textRange = textRange(for: range) else { return .zero }
        var nonEmptyUnion = CGRect.null
        var fallbackUnion = CGRect.null
        textLayoutManager.enumerateTextSegments(
            in: textRange, type: .standard, options: []
        ) { _, rect, _, _ in
            guard !rect.isNull else { return true }
            fallbackUnion = fallbackUnion.isNull ? rect : fallbackUnion.union(rect)
            if rect.width > 0 && rect.height > 0 {
                nonEmptyUnion = nonEmptyUnion.isNull ? rect : nonEmptyUnion.union(rect)
            }
            return true
        }
        if !nonEmptyUnion.isNull { return nonEmptyUnion }
        return fallbackUnion.isNull ? .zero : fallbackUnion
    }

    /// A newly visible anchor can precede its fragment by a layout pass.
    func annotationBoundingRect(forCharacterRange range: NSRange) -> CGRect {
        let box = highlightBoundingRect(forCharacterRange: range)
        guard box == .zero, let textRange = textRange(for: range) else { return box }
        textLayoutManager.ensureLayout(for: textRange)
        return highlightBoundingRect(forCharacterRange: range)
    }

    /// The first segment of the character at `location`, and how far below its top the baseline is.
    func segment(at location: Int) -> (baseline: CGFloat, rect: CGRect)? {
        guard let range = textRange(for: NSRange(location: location, length: 1)) else { return nil }
        textLayoutManager.ensureLayout(for: range)
        var segment: (CGFloat, CGRect)?
        textLayoutManager.enumerateTextSegments(in: range, type: .standard, options: []) { _, rect, baseline, _ in
            segment = (baseline, rect)
            return false
        }
        return segment
    }

    /// The top of the paragraph that holds `location`.
    func paragraphTop(at location: Int) -> CGFloat? {
        guard let range = textRange(for: NSRange(location: location, length: 0)) else { return nil }
        textLayoutManager.ensureLayout(for: range)
        return textLayoutManager.textLayoutFragment(for: range.location)?.layoutFragmentFrame.minY
    }

    func characterIndex(
        for point: CGPoint,
        in textContainer: NSTextContainer,
        fractionOfDistanceBetweenInsertionPoints fraction: inout CGFloat
    ) -> Int {
        guard let tcs = textContentStorage else {
            fraction = 0
            return NSNotFound
        }
        guard let fragment = textLayoutManager.textLayoutFragment(for: point) else {
            fraction = 0
            return NSNotFound
        }
        let fragFrame = fragment.layoutFragmentFrame
        let localPoint = CGPoint(
            x: point.x - fragFrame.origin.x,
            y: point.y - fragFrame.origin.y
        )
        var lineY: CGFloat = 0
        for lineFragment in fragment.textLineFragments {
            let lineBounds = lineFragment.typographicBounds
            if localPoint.y < lineY + lineBounds.height || lineFragment === fragment.textLineFragments.last {
                let lineLocalPoint = CGPoint(x: localPoint.x - lineFragment.glyphOrigin.x,
                                             y: localPoint.y - lineY)
                let charIndex = lineFragment.characterIndex(for: lineLocalPoint)
                let fragmentStart = tcs.offset(
                    from: tcs.documentRange.location,
                    to: fragment.rangeInElement.location
                )
                fraction = lineFragment.fractionOfDistanceThroughGlyph(for: lineLocalPoint)
                return fragmentStart + lineFragment.characterRange.location + charIndex
            }
            lineY += lineBounds.height
        }
        fraction = 0
        return NSNotFound
    }

    func invalidateDisplay(forCharacterRange range: NSRange) {
        // In TextKit 2, invalidating layout also triggers redisplay.
        guard textRange(for: range) != nil else { return }
        textLayoutManager.textViewportLayoutController.layoutViewport()
    }

    /// Invalidate all affected fragments before asking TextKit for one viewport pass.
    func invalidateLayout(forCharacterRanges ranges: [NSRange]) {
        guard !ranges.isEmpty, let length = textContentStorage?.textStorage?.length else { return }
        let document = NSRange(location: 0, length: length)
        var invalidated = false
        for range in ranges {
            let clipped = NSIntersectionRange(range, document)
            guard clipped.length > 0, let textRange = textRange(for: clipped) else { continue }
            textLayoutManager.invalidateLayout(for: textRange)
            invalidated = true
        }
        if invalidated { textLayoutManager.textViewportLayoutController.layoutViewport() }
    }

    func removeTemporaryAttribute(_ attrName: NSAttributedString.Key, forCharacterRange range: NSRange) {
        guard let textRange = textRange(for: range) else { return }
        textLayoutManager.removeRenderingAttribute(attrName, for: textRange)
    }

    var firstTextContainer: NSTextContainer? {
        textLayoutManager.textContainer
    }

    #if os(iOS) || os(visionOS)
    /// UIKit's NSTextContainer has no back-pointer to its view, so the coordinator sets it.
    weak var textView: UITextView?
    #endif
}
