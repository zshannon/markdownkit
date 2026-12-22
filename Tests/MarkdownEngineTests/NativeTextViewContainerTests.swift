//
//  NativeTextViewContainerTests.swift
//  MarkdownEngineTests
//
//  The container document view: header-band stacking, scrollable-height
//  composition, and reading-column centering — headless (no window).
//

// AppKit-only: exercises the macOS view stack.
#if os(macOS)
    import AppKit
    @testable import MarkdownEngineCore
    import SwiftUI
    import Testing

    @MainActor
    @Suite("NativeTextViewContainer stacking")
    struct NativeTextViewContainerTests {
        /// Scroll view + container + text view wired the way `makeNSView` wires them.
        /// Bind the whole stack in the test — the scroll view must outlive the
        /// assertions or the view hierarchy tears down mid-test.
        struct Stack {
            let container: NativeTextViewContainer
            let scrollView: ClampedScrollView
            let textView: NativeTextView
        }

        private func makeStack(
            clipView: NSClipView? = nil,
            readingWidth: CGFloat? = nil,
            textView: NativeTextView? = nil,
            viewport: CGSize = CGSize(width: 600, height: 800),
        ) -> Stack {
            let scrollView = ClampedScrollView(frame: CGRect(origin: .zero, size: viewport))
            if let clipView { scrollView.contentView = clipView }
            let textView = textView ?? NativeTextView(frame: .zero)
            var config = MarkdownEditorConfiguration.default
            config.readingWidth = readingWidth
            textView.configuration = config
            textView.autoresizingMask = []
            let container = NativeTextViewContainer(frame: CGRect(origin: .zero, size: viewport))
            container.autoresizingMask = [.width]
            container.textView = textView
            let initialWidth = readingWidth != nil ? textView.readingColumnWidth : viewport.width
            textView.frame = CGRect(x: 0, y: 0, width: initialWidth, height: 0)
            container.addSubview(textView)
            scrollView.documentView = container
            return Stack(container: container, scrollView: scrollView, textView: textView)
        }

        private final class ReleaseSignal {
            let continuation: AsyncStream<Void>.Continuation

            init(_ continuation: AsyncStream<Void>.Continuation) {
                self.continuation = continuation
            }

            deinit { continuation.finish() }
        }

        @Test(.timeLimit(.minutes(1)))
        func dismantlingWrapperReleasesTheScrollStack() async throws {
            _ = NSApplication.shared
            weak var releasedCoordinator: NativeTextViewCoordinator?
            weak var releasedScrollView: NSScrollView?
            weak var releasedTextView: NativeTextView?
            let (release, continuation) = AsyncStream<Void>.makeStream()
            try autoreleasepool {
                let controller = MarkdownEditorController()
                let host = NSHostingView(rootView: AnyView(NativeTextViewWrapper(
                    text: .constant("Hello"), controller: controller,
                )))
                host.frame = CGRect(x: 0, y: 0, width: 520, height: 300)
                host.layoutSubtreeIfNeeded()
                let tv = try #require(controller.textView)
                releasedCoordinator = try #require(tv.delegate as? NativeTextViewCoordinator)
                releasedScrollView = try #require(tv.enclosingScrollView as? ClampedScrollView)
                releasedTextView = tv
                // AppKit retains even a bare NSTextView past the next main queue turn.
                // Observe its lifetime without guessing how long the system takes.
                let signal = ReleaseSignal(continuation)
                tv.onHighlightClick = { _ in withExtendedLifetime(signal) {} }
                host.rootView = AnyView(EmptyView())
                host.layoutSubtreeIfNeeded()
                #expect(controller.isAttached == false)
            }
            for await _ in release {}
            #expect(releasedCoordinator == nil)
            #expect(releasedScrollView == nil)
            #expect(releasedTextView == nil)
        }

        private func drainMainQueue() async {
            await withCheckedContinuation { continuation in
                DispatchQueue.main.async { continuation.resume() }
            }
        }

        @Test func toolbarReusesItsViewUntilDetach() async throws {
            let stack = makeStack()
            let window = NSWindow(
                contentRect: stack.scrollView.frame,
                styleMask: [.titled],
                backing: .buffered,
                defer: false,
            )
            window.isReleasedWhenClosed = false
            defer { window.close() }
            window.contentView = stack.scrollView
            let coordinator = NativeTextViewCoordinator(
                text: .constant(""), fontName: "Helvetica", fontSize: 14, onLinkClick: nil,
            )
            defer { withExtendedLifetime(coordinator) {} }
            stack.textView.delegate = coordinator
            coordinator.textView = stack.textView
            let controller = MarkdownEditorController()
            controller.attachTextView(stack.textView)
            controller.setToolbarConfiguration(MarkdownToolbarConfiguration(
                items: { _ in [Format(.bold)] },
                style: nil,
            ))
            let host = MarkdownToolbarAppKitHost(scrollView: stack.scrollView, textView: stack.textView)
            host.attach(controller: controller)
            await drainMainQueue()
            try #require(window.makeFirstResponder(stack.textView))
            await drainMainQueue()
            let first = try #require(stack.scrollView.subviews.first { $0 is NSHostingView<MarkdownToolbarHostView> })
            #expect(stack.textView.toolbarBottomInset > 0)
            try #require(window.makeFirstResponder(nil))
            await drainMainQueue()
            #expect(first.superview == nil)
            #expect(stack.textView.toolbarBottomInset == 0)
            try #require(window.makeFirstResponder(stack.textView))
            await drainMainQueue()
            #expect(first.superview === stack.scrollView)
            host.detach()
            #expect(first.superview == nil)
        }

        @Test(arguments: [false, true])
        func revealsDeferredAnnotationWithoutScrolling(collapseHeader: Bool) async throws {
            let prefix = String(repeating: "A paragraph long enough to fill the viewport.\n", count: 20)
            let text = prefix + "badge\n" + String(repeating: "more text\n", count: 200)
            let target = prefix.utf16.count ..< (prefix.utf16.count + 5)
            let controller = MarkdownEditorController()
            var editor = NativeTextViewWrapper(text: .constant(text))
            editor.controller = controller
            editor.annotations = [MarkdownAnnotation(target, highlight: .yellow) {
                Color.red.frame(width: 10, height: 10)
            }]
            let host = NSHostingView(rootView: editor)
            host.frame = CGRect(x: 0, y: 0, width: 640, height: collapseHeader ? 900 : 120)
            host.layoutSubtreeIfNeeded()
            let tv = try #require(controller.textView)
            let scroll = try #require(tv.enclosingScrollView)
            let container = try #require(scroll.documentView as? NativeTextViewContainer)
            await drainMainQueue()
            if collapseHeader {
                tv.clipsToBounds = true
                container.headerHeight = 780
                tv.repositionAnnotationOverlays()
                try #require(tv.visibleRect.height <= 121)
                try #require(tv.visibleRect.height > 1)
            }
            let badge = try #require(container.subviews.first { $0 is NSHostingView<AnyView> })
            try #require(badge.isHidden && tv.annotationOverlays.hasDeferredOffscreenEntries)
            let origin = scroll.contentView.bounds.origin
            if collapseHeader {
                container.headerHeight = 0
            } else {
                host.setFrameSize(CGSize(width: host.frame.width, height: 900))
                host.layoutSubtreeIfNeeded()
            }
            await drainMainQueue()
            #expect(scroll.contentView.bounds.origin == origin)
            #expect(badge.isHidden == false)
            #expect(badge.frame.intersects(scroll.documentVisibleRect))
            #expect(tv.annotationOverlays.hasDeferredOffscreenEntries == false)
        }

        /// Simulate an estimated last line until the next document-wide ensureLayout.
        private final class EstimatedLayout: NSTextLayoutManager {
            var estimated = false
            var fullLayouts = 0

            override func ensureLayout(for range: NSTextRange) {
                if range.isEqual(documentRange) {
                    fullLayouts += 1
                    estimated = false
                }
                super.ensureLayout(for: range)
            }

            override func enumerateTextSegments(
                in range: NSTextRange,
                type: NSTextLayoutManager.SegmentType,
                options: NSTextLayoutManager.SegmentOptions,
                using block: (NSTextRange?, CGRect, CGFloat, NSTextContainer) -> Bool,
            ) {
                if options.contains(.middleFragmentsExcluded), range.isEmpty, let textContainer {
                    let end = CGRect(x: 0, y: estimated ? 1500 : 1600, width: 1, height: 20)
                    _ = block(range, end, end.maxY, textContainer)
                } else {
                    super.enumerateTextSegments(in: range, type: type, options: options, using: block)
                }
            }
        }

        /// AppKit constrains programmatic scrolls even when elasticity is enabled.
        private final class ElasticClipView: NSClipView {
            var allowsOvershoot = false

            override func constrainBoundsRect(_ proposedBounds: NSRect) -> NSRect {
                allowsOvershoot ? proposedBounds : super.constrainBoundsRect(proposedBounds)
            }
        }

        @Test func bottomClampCorrectsPartialHeightOnlyOnce() throws {
            let content = NSTextContentStorage()
            content.textStorage = NSTextStorage(string: "Text")
            let layout = EstimatedLayout()
            content.addTextLayoutManager(layout)
            let container = NSTextContainer(size: CGSize(width: 600, height: CGFloat.greatestFiniteMagnitude))
            layout.textContainer = container
            defer { withExtendedLifetime(content) {} }
            let tv = NativeTextView(frame: .zero, textContainer: container)
            let clip = ElasticClipView()
            let stack = makeStack(clipView: clip, textView: tv)
            let scroll = stack.scrollView
            tv.recalcOverscroll(for: scroll)
            let settled = tv.baseContentHeight
            try #require(tv.needsFullLayoutOnClamp == false)
            layout.estimated = true
            tv.setFrameSize(tv.frame.size)
            try #require(tv.baseContentHeight == settled - 100)
            #expect(tv.needsFullLayoutOnClamp)
            let before = layout.fullLayouts
            scroll.verticalScrollElasticity = .none
            let bottom = stack.container.scrollableContentHeight - clip.bounds.height
            clip.scroll(to: CGPoint(x: 0, y: bottom))
            try #require(clip.bounds.origin.y == bottom)
            scroll.clampToInsets()
            #expect(layout.fullLayouts == before)

            let wheel = try #require(CGEvent(
                scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: -1, wheel2: 0, wheel3: 0,
            ))
            let down = try #require(NSEvent(cgEvent: wheel))
            scroll.scrollWheel(with: down)
            #expect(tv.baseContentHeight == settled)
            #expect(tv.needsFullLayoutOnClamp == false)
            #expect(layout.fullLayouts == before + 1)

            let settledBottom = stack.container.scrollableContentHeight - clip.bounds.height
            clip.scroll(to: CGPoint(x: 0, y: settledBottom))
            for _ in 0 ..< 3 {
                scroll.scrollWheel(with: down)
                #expect(layout.fullLayouts == before + 1)
                clip.allowsOvershoot = true
                clip.scroll(to: CGPoint(x: 0, y: settledBottom + 20))
                clip.allowsOvershoot = false
                try #require(clip.bounds.origin.y > settledBottom)
                scroll.clampToInsets()
                #expect(clip.bounds.origin.y == settledBottom)
                #expect(layout.fullLayouts == before + 1)
            }
        }

        @Test func styleChangesInvalidateSettledHeightUntilFullMeasurement() {
            let stack = makeStack()
            let tv = stack.textView
            let scroll = stack.scrollView
            let coordinator = NativeTextViewWrapper(text: .constant("")).makeCoordinator()
            coordinator.textView = tv
            tv.delegate = coordinator
            tv.string = String(repeating: "Line\n", count: 200)
            tv.recalcOverscroll(for: scroll)
            #expect(tv.needsFullLayoutOnClamp == false)
            coordinator.restyleParagraphs([NSRange(location: 0, length: 5)], in: tv)
            tv.recalcOverscroll(for: scroll, forceFullLayout: false)
            #expect(tv.needsFullLayoutOnClamp)
            tv.recalcOverscroll(for: scroll)
            #expect(tv.needsFullLayoutOnClamp == false)
            tv.baseFont = .systemFont(ofSize: tv.baseFont.pointSize + 1)
            #expect(tv.needsFullLayoutOnClamp)
            tv.recalcOverscroll(for: scroll)
            #expect(tv.needsFullLayoutOnClamp == false)
            tv.configuration.renderingMode = .source
            #expect(tv.needsFullLayoutOnClamp)
        }

        @Test func headerBandMovesTextViewBelowIt() {
            let stack = makeStack()
            stack.textView.baseContentHeight = 900
            stack.textView.applyManagedFrameSize(width: 600)
            #expect(stack.textView.frame.height == 900)

            stack.container.headerHeight = 40

            #expect(stack.textView.frame.origin.y == 40)
            // Band changes re-run the overscroll policy — assert slack-agnostic
            // stacking so policy tuning can't break this test.
            #expect(stack.textView.frame.height == 900 + stack.textView.activeBottomOverscroll)
            #expect(stack.container.frame.height == 40 + stack.textView.frame.height)
        }

        @Test func containerNeverShrinksBelowViewport() {
            let stack = makeStack()
            stack.textView.baseContentHeight = 100
            stack.textView.applyManagedFrameSize(width: 600)

            #expect(stack.textView.frame.height == 800) // viewport-fill inflation
            #expect(stack.container.frame.height == 800)

            // Exercise the container's OWN viewport floor: force the text view to an
            // under-filling height (bypassing the managed inflation) — the container
            // must still span the viewport so there's no dead band below the body.
            stack.textView.isApplyingManagedFrameSize = true
            stack.textView.setFrameSize(CGSize(width: 600, height: 100))
            stack.textView.isApplyingManagedFrameSize = false
            stack.container.textViewDidResize()

            #expect(stack.textView.frame.height == 100)
            #expect(stack.container.frame.height == 800)
        }

        @Test func scrollableContentHeightComposesHeaderAndContent() {
            let stack = makeStack()
            stack.textView.baseContentHeight = 500
            stack.textView.activeBottomOverscroll = 60

            stack.container.headerHeight = 40

            // The band change re-runs the policy (slack > primed 60), while the primed
            // base content height must survive un-clobbered (no re-measure).
            #expect(stack.textView.activeBottomOverscroll > 60)
            #expect(stack.container.scrollableContentHeight
                == 40 + 500 + stack.textView.activeBottomOverscroll)
        }

        @Test func readingColumnKeepsCenteredXThroughRestacks() {
            let stack = makeStack(readingWidth: 400)
            stack.textView.baseContentHeight = 500
            stack.textView.applyManagedFrameSize(width: 600)
            stack.textView.centerReadingColumn(forClipWidth: 600)
            let expectedX = floor((600 - stack.textView.readingColumnWidth) / 2)
            #expect(stack.textView.frame.origin.x == expectedX)

            // A height-only restack (header change) must not reset the centered X.
            stack.container.headerHeight = 40
            #expect(stack.textView.frame.origin.x == expectedX)
            #expect(stack.textView.frame.origin.y == 40)
        }

        @Test func viewportWidthChangeRecentersReadingColumn() {
            let stack = makeStack(readingWidth: 400)
            stack.textView.baseContentHeight = 500
            stack.textView.applyManagedFrameSize(width: 600)
            stack.textView.centerReadingColumn(forClipWidth: 600)

            stack.container.setFrameSize(CGSize(width: 1000, height: stack.container.frame.height))

            let expectedX = floor((1000 - stack.textView.readingColumnWidth) / 2)
            #expect(stack.textView.frame.origin.x == expectedX)
            // The column keeps its fixed width — only its position moves.
            #expect(stack.textView.frame.width == stack.textView.readingColumnWidth)
        }

        @Test func headerGrowthOnShortDocAddsNoPhantomScrollRange() {
            let stack = makeStack()
            stack.textView.baseContentHeight = 100
            stack.textView.applyManagedFrameSize(width: 600)
            #expect(stack.container.frame.height == 800)

            // Reserving a header band must re-apply the viewport-fill inflation:
            // header + text view == viewport, otherwise a short doc grows a
            // phantom scroll range (spurious scroller, clamp-fighting jitter).
            stack.container.headerHeight = 40
            #expect(stack.textView.frame.height == 760)
            #expect(stack.container.frame.height == 800)

            // Expanding the header (animation drives headerHeight per frame).
            stack.container.headerHeight = 300
            #expect(stack.textView.frame.height == 500)
            #expect(stack.container.frame.height == 800)

            // Collapsing back restores the band split.
            stack.container.headerHeight = 40
            #expect(stack.textView.frame.height == 760)
            #expect(stack.container.frame.height == 800)
        }

        @Test func fullWidthModePropagatesViewportWidth() {
            let stack = makeStack()
            stack.textView.baseContentHeight = 900
            stack.textView.applyManagedFrameSize(width: 600)

            stack.container.setFrameSize(CGSize(width: 1000, height: stack.container.frame.height))

            #expect(stack.textView.frame.width == 1000)
            #expect(stack.textView.frame.origin.x == 0)
        }
    }
#endif
