#if os(macOS)
//
    //  ClampedScrollView.swift
    //  MarkdownEngine
//
    //  Created by Luca Chen on 18.02.26.
//

    // Scroll view that keeps vertical scrolling within a clean top and bottom range.
    import AppKit

    final class ClampedScrollView: NSScrollView {
        private var isClamping = false
        /// Saved at the start of every live-resize (including spurious one-click resizes triggered by edge-cursor
        /// clicks) so the position is restored when the resize ends. Without this, NSScrollView's default
        /// top-anchor-during-resize would jolt a bottom-anchored user back up by hundreds of points on a single edge
        /// click.
        private var scrollYBeforeLiveResize: CGFloat?

        override func viewWillStartLiveResize() {
            super.viewWillStartLiveResize()
            scrollYBeforeLiveResize = contentView.bounds.origin.y
        }

        override func viewDidEndLiveResize() {
            super.viewDidEndLiveResize()
            if let y = scrollYBeforeLiveResize {
                contentView.scroll(to: CGPoint(x: contentView.bounds.origin.x, y: y))
                reflectScrolledClipView(contentView)
                clampToInsets()
            }
            scrollYBeforeLiveResize = nil
        }

        override func scrollWheel(with event: NSEvent) {
            // With all of the text on show, the wheel is for what is around the editor.
            if nativeTextView?.showsAllText == true {
                nextResponder?.scrollWheel(with: event)
                return
            }
            super.scrollWheel(with: event)
            // At a non-elastic bottom AppKit may not change the clip bounds at all.
            if event.scrollingDeltaY < 0 || event.deltaY < 0,
               (documentView as? NativeTextViewContainer)?.textView?.needsFullLayoutOnClamp == true
            {
                clampToInsets(allowExactBottomRemeasure: true)
            }
        }

        func clampToInsets(allowExactBottomRemeasure: Bool = false) {
            guard !isClamping, let doc = documentView else { return }
            isClamping = true
            defer { isClamping = false }
            let minY = -contentInsets.top
            // Use the real content height (not the inflated frame) so small
            // documents can't scroll past their actual content. The document view is
            // always a `NativeTextViewContainer` (header band + text column).
            let container = doc as? NativeTextViewContainer
            var realHeight = container?.scrollableContentHeight ?? doc.bounds.height
            let b = contentView.bounds

            // `scrollableContentHeight` comes from a cached TextKit-2 measurement that can
            // under-measure. A continuous trackpad refreshes it mid-gesture, but a discrete
            // device (mouse wheel, Ploopy trackball) sends one event with no relayout — so a
            // stale-small height clamps the tick straight back = "scroll doesn't work". When
            // a clamp-back is imminent, force one fresh full-layout re-measure first. This is
            // self-limiting (only at the bottom) and still clamps to the real content height.
            let visibleHeight = b.height - contentInsets.bottom
            let bottom = max(minY, realHeight - visibleHeight)
            if let textView = container?.textView,
               textView.needsFullLayoutOnClamp,
               b.origin.y > bottom || (allowExactBottomRemeasure && b.origin.y >= bottom - 0.5)
            {
                textView.recalcOverscroll(for: self)
                realHeight = container?.scrollableContentHeight ?? doc.bounds.height
            }

            let maxY = max(minY, realHeight - (contentView.bounds.height - contentInsets.bottom))
            let clampedY = min(max(b.origin.y, minY), maxY)
            if clampedY != b.origin.y {
                contentView.scroll(to: CGPoint(x: b.origin.x, y: clampedY))
                reflectScrolledClipView(contentView)
            }
        }
    }

#endif
