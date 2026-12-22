//
//  ReadingPositionTests.swift
//  MarkdownEngineTests
//
//  `topVisibleCharacter` and `scroll(toCharacter:)` are what the app uses to reopen a note where it was left.
//

#if os(macOS)
    import AppKit
    @testable import MarkdownEngineCore
    import Testing

    @MainActor
    @Suite("Reading position")
    struct ReadingPositionTests {
        private nonisolated(unsafe) static var bridges: [LayoutBridge] = []
        private static let layoutDelegate = MarkdownLayoutManagerDelegate()

        private func makeStack(lines: Int) -> (MarkdownEditorController, NativeTextView, ClampedScrollView, NSWindow) {
            let viewport = CGSize(width: 600, height: 400)
            let scrollView = ClampedScrollView(frame: CGRect(origin: .zero, size: viewport))
            let textView = NativeTextView(frame: .zero)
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
            let tlm = textView.textLayoutManager!
            tlm.delegate = Self.layoutDelegate
            let bridge = LayoutBridge(tlm); Self.bridges.append(bridge); textView.layoutBridge = bridge
            textView.string = (1 ... lines).map { "Line \($0)" }.joined(separator: "\n")
            textView.recalcOverscroll(for: scrollView)
            tlm.ensureLayout(for: tlm.documentRange)
            let controller = MarkdownEditorController()
            controller.textView = textView
            return (controller, textView, scrollView, window)
        }

        @Test func scrollingToACharacterPutsItsLineAtTheTop() throws {
            let (controller, textView, _, window) = makeStack(lines: 200)
            _ = window
            let target = (textView.string as NSString).range(of: "Line 120").location
            controller.scroll(toCharacter: target)
            let top = try #require(controller.topVisibleCharacter)
            let line = (textView.string as NSString)
                .substring(with: (textView.string as NSString).lineRange(for: NSRange(
                    location: top,
                    length: 0,
                )))
            #expect(line.hasPrefix("Line 120"), "top of the view is “\(line)”")
            // And the round trip is stable: scrolling to what is on top stays put.
            controller.scroll(toCharacter: top)
            let again = try #require(controller.topVisibleCharacter)
            #expect(abs(again - top) <= 1)
        }
    }
#endif
