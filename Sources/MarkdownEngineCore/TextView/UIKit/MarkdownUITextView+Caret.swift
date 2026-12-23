#if os(iOS) || os(visionOS)
//
    //  MarkdownUITextView+Caret.swift
    //  MarkdownEngine
//
    //  Tells a caret that is being dragged from one that has been put somewhere, and keeps the
    //  caret as tall as a line beside a component. Text only takes another height once a drag ends.
//

    import UIKit

    extension MarkdownUITextView {
        /// UIKit moves the caret under a finger with a long press (the loupe) or a pan that belongs to one of
        /// its text interactions, and tells the text view of neither. Its taps are other recognizers.
        private var caretGesture: UIGestureRecognizer? {
            gestureRecognizers?.first { gesture in
                gesture.delegate is UITextInteraction
                    && (gesture is UILongPressGestureRecognizer || gesture is UIPanGestureRecognizer)
                    && (gesture.state == .began || gesture.state == .changed)
            }
        }

        /// The keyboard may begin again without having ended.
        override func beginFloatingCursor(at point: CGPoint) {
            isCursorFloating = true
            super.beginFloatingCursor(at: point)
        }

        /// Forgets a drag that UIKit won't end, or whose text is gone, and reports nothing.
        func cancelCaretDrag() {
            isCaretDragged = false
            isCursorFloating = false
            markdownCoordinator?.runtime.cancelDrag()
            guard let caretGesture else { return }
            // This is how UIKit cancels a gesture.
            caretGesture.isEnabled = false
            caretGesture.isEnabled = true
        }

        /// UIKit makes a caret as tall as its line, which beside a block is all of the component. This one keeps
        /// the height of a line of text, at the top of the component or, once behind it, at the bottom.
        override func caretRect(for position: UITextPosition) -> CGRect {
            var rect = super.caretRect(for: position)
            guard !componentOverlays.isEmpty else { return rect }
            let location = offset(from: beginningOfDocument, to: position)
            // A position can be older than the text.
            guard (0 ... textStorage.length).contains(location) else { return rect }
            var paragraph = NSRange()
            var end = 0
            (string as NSString).getParagraphStart(
                &paragraph.location, end: nil, contentsEnd: &end, for: NSRange(location: location, length: 0),
            )
            paragraph.length = end - paragraph.location
            textStorage.enumerateAttribute(.componentAnchor, in: paragraph) { value, _, stop in
                // Only a component inside a line starts above the baseline.
                guard let space = (value as? NSValue)?.mdRect, space.minY >= 0 else { return }
                stop.pointee = true
                let fontLineHeight = layoutBridgeDefaultLineHeight(for: baseFont, using: layoutBridge)
                // Negative extra spacing makes no line shorter than its font.
                let lineHeight = max(fontLineHeight, TextStylingService.baseLineHeight(
                    configuration: configuration, defaultLineHeight: fontLineHeight,
                ))
                // The line may have yet to become as tall as the component.
                let excess = min(rect.height, space.height) - lineHeight
                guard excess > 0 else { return }
                if location == end { rect.origin.y += excess }
                rect.size.height -= excess
            }
            return rect
        }

        override func endFloatingCursor() {
            super.endFloatingCursor()
            isCursorFloating = false
            settleCaretDrag()
        }

        /// Whether the caret follows a finger, on the text or on the keyboard turned trackpad. The end of
        /// such a drag is reported as another move of the caret.
        func followCaretDrag() -> Bool {
            let caretGesture = caretGesture
            guard isCursorFloating || caretGesture != nil else { return false }
            isCaretDragged = true
            // Adding the same target again does nothing.
            caretGesture?.addTarget(self, action: #selector(settleCaretDrag))
            return true
        }

        /// Reports the caret where it was dropped, so that everything the drag held back happens at once.
        @objc private func settleCaretDrag() {
            guard isCaretDragged, !isCursorFloating, caretGesture == nil else { return }
            isCaretDragged = false
            guard !openComponentUnderDrop() else { return }
            markdownCoordinator?.textViewDidChangeSelection(self)
        }
    }
#endif
