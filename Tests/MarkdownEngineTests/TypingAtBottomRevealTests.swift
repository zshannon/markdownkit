//
//  TypingAtBottomRevealTests.swift
//  MarkdownEngineTests
//
//  AppKit's own scroll-to-caret doesn't follow the insertion point in this view stack, neither while
//  typing at the bottom edge nor when moving with the arrow keys. The coordinator calls
//  `revealSelectionEdge` after edits and keyboard moves; these tests wire a delegate that does the
//  same and check the caret stays inside the viewport.
//

#if os(macOS)
    import AppKit
    @testable import MarkdownEngineCore
    import Testing

    /// What the coordinator does after an edit or a selection change, and nothing else.
    @MainActor
    final class RevealDelegate: NSObject, NSTextViewDelegate {
        var previousSelection: NSRange?

        func textDidChange(_ notification: Notification) {
            guard let tv = notification.object as? NativeTextView, let sv = tv.enclosingScrollView else { return }
            tv.recalcOverscroll(for: sv, forceFullLayout: false)
            (sv as? ClampedScrollView)?.clampToInsets()
            tv.revealInsertionPointAfterEdit()
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard let tv = notification.object as? NativeTextView else { return }
            tv.revealSelectionEdge(previous: previousSelection)
            previousSelection = tv.selectedRange()
        }
    }

    @MainActor
    @Suite("The caret stays in view while typing and moving")
    struct TypingAtBottomRevealTests {
        struct Stack {
            let scrollView: ClampedScrollView
            let textView: NativeTextView
            let delegate: RevealDelegate
            let window: NSWindow
        }

        private let viewportHeight: CGFloat = 400

        private func makeStack(lines: Int) -> Stack {
            let viewport = CGSize(width: 600, height: viewportHeight)
            let scrollView = ClampedScrollView(frame: CGRect(origin: .zero, size: viewport))
            let textView = NativeTextView(frame: .zero)
            let delegate = RevealDelegate()
            textView.delegate = delegate
            textView.autoresizingMask = []
            let container = NativeTextViewContainer(frame: CGRect(origin: .zero, size: viewport))
            container.autoresizingMask = [.width]
            container.textView = textView
            textView.frame = CGRect(x: 0, y: 0, width: viewport.width, height: 0)
            container.addSubview(textView)
            scrollView.documentView = container
            let window = NSWindow(
                contentRect: CGRect(origin: .zero, size: viewport),
                styleMask: [.titled],
                backing: .buffered,
                defer: true,
            )
            window.contentView = scrollView
            textView.string = (1 ... lines).map { "Line \($0)" }.joined(separator: "\n")
            textView.recalcOverscroll(for: scrollView)
            return Stack(scrollView: scrollView, textView: textView, delegate: delegate, window: window)
        }

        /// How far the caret's line sticks out of the viewport, in points (0 when fully visible).
        private func overshoot(_ stack: Stack) -> CGFloat {
            let tv = stack.textView
            guard let tlm = tv.textLayoutManager,
                  let location = tlm.textContentManager?.location(
                      tlm.documentRange.location,
                      offsetBy: tv.selectedRange().location,
                  )
            else { return 0 }
            let range = NSTextRange(location: location)
            tlm.ensureLayout(for: range)
            var caret: CGRect?
            tlm.enumerateTextSegments(in: range, type: .standard, options: [.upstreamAffinity]) { _, rect, _, _ in
                caret = rect
                return false
            }
            guard let caret else { return 0 }
            let offset = tv.textContainerInset.height + tv.frame.origin.y
            let bounds = stack.scrollView.contentView.bounds
            return max(caret.maxY + offset - bounds.maxY, bounds.minY - (caret.minY + offset), 0)
        }

        private func scrollToBottom(_ stack: Stack) {
            let height = stack.scrollView.documentView?.frame.height ?? 0
            stack.scrollView.contentView.scroll(to: CGPoint(x: 0, y: max(0, height - viewportHeight)))
            stack.scrollView.reflectScrolledClipView(stack.scrollView.contentView)
        }

        @Test func returnAtTheEndScrollsTheNewLineIntoView() {
            let stack = makeStack(lines: 40)
            let tv = stack.textView
            tv.setSelectedRange(NSRange(location: (tv.string as NSString).length, length: 0))
            scrollToBottom(stack)

            var worst: CGFloat = 0
            for i in 0 ..< 30 {
                tv.insertText("\nNew \(i)", replacementRange: tv.selectedRange())
                worst = max(worst, overshoot(stack))
            }
            #expect(worst <= 0.5, "caret ended \(worst)pt outside the visible area")
        }

        @Test func arrowKeysDownAndUpKeepTheCaretInView() {
            let stack = makeStack(lines: 80)
            let tv = stack.textView
            tv.setSelectedRange(NSRange(location: 0, length: 0))
            stack.delegate.previousSelection = tv.selectedRange()

            var worst: CGFloat = 0
            for _ in 0 ..< 75 {
                tv.moveDown(nil)
                worst = max(worst, overshoot(stack))
            }
            #expect(worst <= 0.5, "moving down: caret \(worst)pt outside the visible area")

            worst = 0
            for _ in 0 ..< 75 {
                tv.moveUp(nil)
                worst = max(worst, overshoot(stack))
            }
            #expect(worst <= 0.5, "moving up: caret \(worst)pt outside the visible area")
        }
    }
#endif
