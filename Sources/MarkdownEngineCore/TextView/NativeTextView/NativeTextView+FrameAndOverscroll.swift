#if os(macOS)
//
    //  NativeTextView+FrameAndOverscroll.swift
    //  MarkdownEngine
//
    //  Created by Luca Chen on 16.03.26.
//
    //  Frame-size management, content-height measurement (TextKit-2 last-fragment
    //  + end-segment pattern), bottom-overscroll application, and transient-shrink
    //  scroll-position restoration.
//

    import AppKit

    extension NativeTextView {
        /// Fixed reading-column width = wrap width + horizontal insets on both sides.
        var readingColumnWidth: CGFloat {
            (configuration.readingWidth ?? 0) + configuration.textInsets.horizontal * 2
        }

        /// Real content height including overscroll, excluding the click-below-text inflation.
        var scrollableContentHeight: CGFloat {
            max(ceil(baseContentHeight + activeBottomOverscroll), 0)
        }

        /// Whether the parent took the height it was told, so that there is nothing to scroll.
        var showsAllText: Bool {
            guard let fittedSize, let scrollView = enclosingScrollView else { return false }
            return scrollView.frame.height >= fittedSize.height - 0.5
        }

        /// The height of all of the text in a column of `width`, for a parent that gives the editor what it needs.
        func fittingHeight(width: CGFloat) -> CGFloat {
            guard let scrollView = enclosingScrollView else { return 0 }
            // Before the measurement, which must not ask for another one.
            fittedSize = nil
            if abs(scrollView.frame.width - width) > 0.5 {
                scrollView.setFrameSize(CGSize(width: width, height: scrollView.frame.height))
            }
            recalcOverscroll(for: scrollView)
            let height = heightOfText(in: scrollView)
            fittedSize = CGSize(width: width, height: height)
            return height
        }

        /// Without overscroll, which only makes sense where the text scrolls.
        private func heightOfText(in scrollView: NSScrollView) -> CGFloat {
            let header = (superview as? NativeTextViewContainer)?.headerHeight ?? 0
            return ceil(header + baseContentHeight + scrollView.contentInsets.top + scrollView.contentInsets.bottom)
        }

        /// Asks SwiftUI to measure again once the text has outgrown the size it was given.
        private func refitIfNeeded(in scrollView: NSScrollView) {
            guard let fittedSize, abs(scrollView.frame.width - fittedSize.width) <= 0.5,
                  abs(heightOfText(in: scrollView) - fittedSize.height) > 0.5 else { return }
            scrollView.invalidateIntrinsicContentSize()
        }

        func applyBottomContentInset(on scrollView: NSScrollView) {
            let desiredBottom = configuration.safeAreaInsets.bottom + max(0, toolbarBottomInset)
            let previousBottom = scrollView.contentInsets.bottom
            guard abs(previousBottom - desiredBottom) > 0.5 else { return }
            scrollView.contentInsets.bottom = desiredBottom
            scrollView.reflectScrolledClipView(scrollView.contentView)
            (scrollView as? ClampedScrollView)?.clampToInsets()
            if desiredBottom > previousBottom, window?.firstResponder === self {
                revealSelectionEdge()
            }
        }

        func recalcOverscroll(
            for scrollView: NSScrollView,
            forceFullLayout: Bool = true,
            targetWidth: CGFloat? = nil,
        ) {
            let desiredBottom = configuration.safeAreaInsets.bottom + max(0, toolbarBottomInset)
            if abs(scrollView.contentInsets.bottom - desiredBottom) > 0.5 {
                scrollView.contentInsets.bottom = desiredBottom
            }

            let lineHeight = layoutBridgeDefaultLineHeight(for: baseFont, using: layoutBridge)
            let measured = measuredBaseContentHeight(forceFullLayout: forceFullLayout, minimumHeight: lineHeight)
            let visibleHeight = scrollView.contentView.bounds.height
            let resolvedOverscroll = resolvedOverscroll(
                baseContentHeight: measured,
                lineHeight: lineHeight,
                visibleHeight: visibleHeight,
            )

            let baseHeightChanged = abs(measured - baseContentHeight) > 0.5
            let overscrollChanged = abs(resolvedOverscroll - activeBottomOverscroll) > 0.5
            // Only a completed document measurement confirms the bottom. An unchanged
            // estimate cannot confirm it, and a changed estimate invalidates it.
            if baseHeightChanged || overscrollChanged {
                baseContentHeight = measured
                activeBottomOverscroll = resolvedOverscroll
                needsFullLayoutOnClamp = !forceFullLayout
                applyManagedFrameSize(width: targetWidth ?? frame.size.width)
                refitIfNeeded(in: scrollView)
            } else if forceFullLayout {
                needsFullLayoutOnClamp = false
            }
        }

        /// Re-run the policy with the CURRENT base content height — no TextKit
        /// re-measure. For header-band changes (runs per animation frame).
        func reapplyOverscrollPolicy(for scrollView: NSScrollView) {
            let lineHeight = layoutBridgeDefaultLineHeight(for: baseFont, using: layoutBridge)
            let resolved = resolvedOverscroll(
                baseContentHeight: baseContentHeight,
                lineHeight: lineHeight,
                visibleHeight: scrollView.contentView.bounds.height,
            )
            guard abs(resolved - activeBottomOverscroll) > 0.5 else { return }
            needsFullLayoutOnClamp = true
            activeBottomOverscroll = resolved
            applyManagedFrameSize(width: frame.size.width)
        }

        /// Shared policy evaluation, including the header band stacked above the text —
        /// without it, a short text under an expanded band gets no slack.
        private func resolvedOverscroll(
            baseContentHeight: CGFloat,
            lineHeight: CGFloat,
            visibleHeight: CGFloat,
        ) -> CGFloat {
            guard !showsAllText else { return 0 }
            let headerHeight = (superview as? NativeTextViewContainer)?.headerHeight ?? 0
            let policy = BottomOverscrollPolicy(
                overscrollPercent: overscrollPercent,
                minOverscrollPoints: minOverscrollPoints,
                maxOverscrollPoints: maxOverscrollPoints,
                activationStartFraction: configuration.overscroll.activationStartFraction,
                activationRangeFraction: configuration.overscroll.activationRangeFraction,
            )
            return policy.activeOverscroll(
                baseContentHeight: baseContentHeight,
                headerHeight: headerHeight,
                visibleHeight: visibleHeight,
                lineHeight: lineHeight,
            )
        }

        func measuredBaseContentHeight(forceFullLayout: Bool, minimumHeight: CGFloat) -> CGFloat {
            let minimumContentHeight = ceil(max(minimumHeight, 0) + (textContainerInset.height * 2))
            guard let textLayoutManager else { return minimumContentHeight }

            // Partial TextKit-2 layout under-measures and oscillates; force full layout only on switch/resize.
            if forceFullLayout {
                textLayoutManager.ensureLayout(for: textLayoutManager.documentRange)
            }

            let documentEnd = textLayoutManager.documentRange.endLocation

            // Lay out the last fragment; gives a max-Y fallback if enumerateTextSegments misses it.
            var fragmentMaxY: CGFloat = 0
            var visited = 0
            // Geometry of the fragment containing the document end — the extra line
            // fragment normalization below needs its frame and line boxes.
            var lastFragmentFrame: CGRect = .zero
            var lastFragmentLineBoxes: [CGRect] = []
            textLayoutManager.enumerateTextLayoutFragments(
                from: documentEnd,
                options: [.reverse, .ensuresLayout, .ensuresExtraLineFragment],
            ) { fragment in
                let frame = fragment.layoutFragmentFrame
                if visited == 0 {
                    lastFragmentFrame = frame
                    lastFragmentLineBoxes = fragment.textLineFragments.map(\.typographicBounds)
                }
                fragmentMaxY = max(fragmentMaxY, frame.maxY)
                // Trailing block image draws below TextKit's height; count its surface extent so it scrolls.
                let surfaceMaxY = frame.origin.y + fragment.renderingSurfaceBounds.maxY
                if surfaceMaxY > frame.maxY + 8 { fragmentMaxY = max(fragmentMaxY, surfaceMaxY) }
                visited += 1
                return visited < 3
            }

            // End-segment maxY = authoritative document height in TextKit 2.
            let segmentRange = NSTextRange(location: documentEnd)
            textLayoutManager.ensureLayout(for: segmentRange)
            var segmentMaxY: CGFloat = 0
            var segmentMinY: CGFloat = 0
            textLayoutManager.enumerateTextSegments(
                in: segmentRange,
                type: .standard,
                options: .middleFragmentsExcluded,
            ) { _, rect, _, _ in
                if rect.maxY >= segmentMaxY {
                    segmentMaxY = rect.maxY
                    segmentMinY = rect.minY
                }
                return true
            }

            var rawHeight = max(segmentMaxY, fragmentMaxY)

            // With a trailing "\n", the last line is TextKit's extra line fragment.
            // Its metrics follow the final newline's attributes — not the body style a
            // typed line would get — so the measured height would jump on the first
            // typed character. Normalize the empty last line to body metrics.
            if segmentMaxY > 0, let storage = textStorage, storage.mutableString.hasSuffix("\n") {
                let bodyLineHeight = ceil(layoutBridgeDefaultLineHeight(for: baseFont, using: layoutBridge))
                    + configuration.paragraph.lineHeightExtraSpacing

                // TextKit omits the final paragraph's paragraphSpacing above the extra
                // line fragment but inserts it once a real character follows — add the
                // missing gap so typing stays height-neutral.
                let ns = storage.mutableString
                let lastParaRange = ns.paragraphRange(for: NSRange(location: ns.length - 1, length: 0))
                let lastParaStyle = storage.attribute(
                    .paragraphStyle, at: lastParaRange.location, effectiveRange: nil,
                ) as? NSParagraphStyle
                let paragraphSpacing = lastParaStyle?.paragraphSpacing ?? 0
                let prevLineBottom: CGFloat
                if lastFragmentLineBoxes.count >= 2 {
                    let secondToLast = lastFragmentLineBoxes[lastFragmentLineBoxes.count - 2]
                    prevLineBottom = lastFragmentFrame.minY + secondToLast.maxY
                } else {
                    prevLineBottom = lastFragmentFrame.minY
                }
                let appliedGap = max(segmentMinY - prevLineBottom, 0)
                let missingSpacing = max(paragraphSpacing - appliedGap, 0)
                let normalizedEnd = segmentMinY + missingSpacing + bodyLineHeight
                if abs(rawHeight - segmentMaxY) < 0.5 {
                    // The extra line itself is the bottom-most content — replace it.
                    rawHeight = normalizedEnd
                } else {
                    // Something else (e.g. a trailing image surface) reaches lower — keep it.
                    rawHeight = max(rawHeight, normalizedEnd)
                }
            }

            return max(ceil(rawHeight + (textContainerInset.height * 2)), minimumContentHeight)
        }

        func applyManagedFrameSize(width: CGFloat) {
            let contentHeight = max(ceil(baseContentHeight + activeBottomOverscroll), 0)
            // The container stacks a header band ABOVE this text view, so the text view only
            // needs to fill the viewport MINUS that band for the whole document view to fill
            // the viewport on short docs (header + textView ≥ viewport).
            let headerH = (superview as? NativeTextViewContainer)?.headerHeight ?? 0
            let scrollViewHeight = max((enclosingScrollView?.contentView.bounds.height ?? 0) - headerH, 0)
            let height = max(contentHeight, scrollViewHeight)
            // Reading column: the column keeps its fixed wrap width; its centered X is
            // owned by `centerReadingColumn` (driven from the container's restack).
            let targetWidth = configuration.readingWidth != nil ? readingColumnWidth : max(width, 0)
            let targetSize = CGSize(
                width: targetWidth,
                height: height,
            )
            guard abs(targetSize.width - frame.size.width) > 0.5 || abs(targetSize.height - frame.size.height) > 0.5
            else {
                return
            }
            isApplyingManagedFrameSize = true
            super.setFrameSize(targetSize)
            isApplyingManagedFrameSize = false
            // Tell the container our height changed so it can re-stack (move us below the
            // header) and size itself. Re-entrancy is guarded inside the container.
            (superview as? NativeTextViewContainer)?.textViewDidResize()
        }

        /// Re-center the column by moving its X (not resizing it) so it stays smooth during live resize.
        func centerReadingColumn(forClipWidth clipWidth: CGFloat) {
            guard configuration.readingWidth != nil,
                  let container = superview as? NativeTextViewContainer else { return }
            if abs(container.frame.size.width - clipWidth) > 0.5 {
                var f = container.frame
                f.size.width = max(clipWidth, 0)
                container.frame = f
            }
            let originX = floor(max(0, (clipWidth - readingColumnWidth) / 2))
            let delta = originX - frame.origin.x
            if abs(delta) > 0.5 {
                setFrameOrigin(CGPoint(x: originX, y: frame.origin.y))
                repositionWideTableOverlaysForWidthChange(insetDelta: delta)
                shiftOverlays(by: CGPoint(x: delta, y: 0))
            }
        }

        override func setFrameSize(_ newSize: CGSize) {
            if isApplyingManagedFrameSize {
                super.setFrameSize(newSize)
                return
            }

            guard let scrollView = enclosingScrollView else {
                baseContentHeight = max(newSize.height, 0)
                super.setFrameSize(newSize)
                return
            }

            let widthChanged = abs(newSize.width - frame.size.width) > 0.5
            if widthChanged {
                needsFullLayoutOnClamp = true
                isApplyingManagedFrameSize = true
                super.setFrameSize(CGSize(width: newSize.width, height: frame.size.height))
                isApplyingManagedFrameSize = false
            }

            recalcOverscroll(for: scrollView, forceFullLayout: widthChanged, targetWidth: newSize.width)

            // Width change → only wide-table and component paragraphs need restyling (their kern bakes in
            // displayWidth).
            if widthChanged {
                widthChangeTask?.cancel()
                widthChangeTask = Task { @MainActor [weak self] in
                    guard !Task.isCancelled, let self else { return }
                    if configuration.readingWidth == nil {
                        restyleWidthBoundParagraphs()
                    }
                    scheduleComponentOverlayUpdate()
                    updateWideTableOverlays()
                    scheduleAnnotationOverlayReposition()
                }
            }
        }

        /// Restyle only wide-table and component paragraphs via stamped anchor ranges; avoids re-tokenizing the doc.
        private func restyleWidthBoundParagraphs() {
            guard let storage = textStorage,
                  let coord = delegate as? NativeTextViewCoordinator else { return }
            var ranges: [NSRange] = []
            var seen: Set<String> = []
            let fullRange = NSRange(location: 0, length: storage.length)
            storage.enumerateAttribute(.scrollableBlockFullRange, in: fullRange, options: []) { value, _, _ in
                guard let v = value as? NSValue else { return }
                let r = v.rangeValue
                let key = "\(r.location):\(r.length)"
                if seen.insert(key).inserted { ranges.append(r) }
            }
            // Measuring live views at every step of a resize would hold it up. They follow once the width settles.
            if !inLiveResize {
                storage.enumerateAttribute(.componentID, in: fullRange, options: []) { value, range, _ in
                    if value != nil { ranges.append(range) }
                }
            }
            guard !ranges.isEmpty else { return }
            coord.restyleParagraphs(ranges, in: self)
        }

        override func scrollRangeToVisible(_ range: NSRange) {
            if suppressAutoRevealOnce {
                suppressAutoRevealOnce = false
                return
            }
            // Only the reading column needs manual reveal; default keeps AppKit's native implementation.
            guard configuration.readingWidth != nil else {
                super.scrollRangeToVisible(range)
                return
            }
            // Explicit reveal: native scrollRangeToVisible can't position the container's centered subview.
            guard let tlm = textLayoutManager,
                  let scrollView = enclosingScrollView,
                  let start = tlm.textContentManager?.location(tlm.documentRange.location, offsetBy: range.location)
            else {
                super.scrollRangeToVisible(range)
                return
            }
            tlm.enumerateTextLayoutFragments(from: start, options: [.ensuresLayout]) { fragment in
                let cv = scrollView.contentView
                let insetsTop = scrollView.contentInsets.top
                // Fragment frames are text-view-local; the scroll offset below is in
                // document-view space, so lift them by the text view's offset inside the
                // container (the header band).
                let frame = fragment.layoutFragmentFrame.offsetBy(dx: 0, dy: self.frame.origin.y)
                let visibleHeight = cv.bounds.height - scrollView.contentInsets.bottom
                let visibleTop = cv.bounds.origin.y + insetsTop
                let visibleBottom = cv.bounds.origin.y + visibleHeight
                let margin: CGFloat = 24
                let targetY: CGFloat
                if frame.minY < visibleTop {
                    targetY = frame.minY - insetsTop - margin
                } else if frame.maxY > visibleBottom {
                    targetY = frame.maxY - visibleHeight + margin
                } else {
                    return false // already visible
                }
                cv.scroll(to: CGPoint(x: cv.bounds.origin.x, y: targetY))
                scrollView.reflectScrolledClipView(cv)
                (scrollView as? ClampedScrollView)?.clampToInsets()
                return false
            }
        }

        /// Scroll just enough to keep the insertion point on screen after an edit. AppKit's own reveal
        /// runs before the managed frame has grown (and TextKit 2 may not have laid the new last line out
        /// yet), so typing at the bottom edge left the caret below the viewport. Measured against the
        /// real geometry, in document-view space, like `scrollRangeToVisible`'s reading-column path.
        func revealInsertionPointAfterEdit() {
            revealSelectionEdge()
        }

        /// Same reveal for keyboard navigation (arrows, Page Up/Down, ⌘↑/↓): AppKit's own scroll doesn't
        /// follow the caret in this view stack. For an extended selection the edge that moved since
        /// `previous` is the one kept in view; without one, the insertion point or the selection's end.
        func revealSelectionEdge(previous: NSRange? = nil) {
            let sel = selectedRange()
            let edge: Int = if sel.length == 0 {
                sel.location
            } else if let previous, previous.length > 0, previous.location != sel.location,
                      NSMaxRange(previous) == NSMaxRange(sel)
            {
                sel.location
            } else {
                NSMaxRange(sel)
            }
            guard let tlm = textLayoutManager,
                  let scrollView = enclosingScrollView,
                  let location = tlm.textContentManager?.location(tlm.documentRange.location, offsetBy: edge)
            else { return }
            let segmentRange = NSTextRange(location: location)
            tlm.ensureLayout(for: segmentRange)
            var caret: CGRect?
            tlm
                .enumerateTextSegments(in: segmentRange, type: .standard,
                                       options: [.upstreamAffinity])
                { _, rect, _, _ in
                    caret = rect
                    return false
                }
            guard let caret else { return }
            let cv = scrollView.contentView
            let top = caret.minY + textContainerInset.height + frame.origin.y
            let bottom = caret.maxY + textContainerInset.height + frame.origin.y
            let margin: CGFloat = 24
            let visibleHeight = cv.bounds.height - scrollView.contentInsets.bottom
            let visibleTop = cv.bounds.origin.y + scrollView.contentInsets.top
            let visibleBottom = cv.bounds.origin.y + visibleHeight
            let targetY: CGFloat
            if bottom + margin > visibleBottom {
                targetY = bottom + margin - visibleHeight
            } else if top - margin < visibleTop {
                targetY = top - margin - scrollView.contentInsets.top
            } else {
                return
            }
            cv.scroll(to: CGPoint(x: cv.bounds.origin.x, y: targetY))
            scrollView.reflectScrolledClipView(cv)
            (scrollView as? ClampedScrollView)?.clampToInsets()
        }

        func ensureVisibleLayout() {
            textLayoutManager?.textViewportLayoutController.layoutViewport()
        }
    }

#endif
