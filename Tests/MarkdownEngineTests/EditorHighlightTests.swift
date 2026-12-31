import Foundation
@testable import MarkdownEngineCore
import Testing

#if os(macOS)
    import AppKit

    @Suite("Editor highlights")
    struct EditorHighlightMovementTests {
        private func h(_ loc: Int, _ len: Int) -> EditorHighlight {
            EditorHighlight(color: .yellow, id: "a", range: NSRange(location: loc, length: len))
        }

        @Test func diffMatchesCompleteValuesIncludingDuplicateIDs() {
            let original = (0 ..< 600).map { h($0 * 2, 1) }
            var next = original
            next[1].color = .blue
            next[400].range.location += 1
            next.append(original[0])
            #expect(next.changedRanges(from: original).map(\.location) == [2, 801, 0, 2, 800])
            #expect(original.changedRanges(from: next).map(\.location) == [2, 800, 0, 2, 801])
            #expect(original.changedRanges(from: original.reversed()).isEmpty)
        }

        @Test func insertBeforeShifts() {
            #expect(h(10, 5).moved(forEditAt: 2, newLength: 3, oldLength: 0)?.range == NSRange(location: 13, length: 5))
        }

        @Test func insertAfterLeavesAlone() {
            #expect(h(10, 5).moved(forEditAt: 20, newLength: 3, oldLength: 0)?.range == NSRange(
                location: 10,
                length: 5,
            ))
        }

        @Test func typingInsideGrows() {
            #expect(h(10, 5).moved(forEditAt: 12, newLength: 2, oldLength: 0)?.range == NSRange(
                location: 10,
                length: 7,
            ))
        }

        @Test func typingAtEitherEdgeStaysOutside() {
            #expect(h(10, 5).moved(forEditAt: 15, newLength: 2, oldLength: 0)?.range == NSRange(
                location: 10,
                length: 5,
            ))
            #expect(h(10, 5).moved(forEditAt: 10, newLength: 2, oldLength: 0)?.range == NSRange(
                location: 12,
                length: 5,
            ))
        }

        @Test func deletingInsideShrinksAndDeletingAllRemoves() {
            #expect(h(10, 5).moved(forEditAt: 11, newLength: 0, oldLength: 2)?.range == NSRange(
                location: 10,
                length: 3,
            ))
            #expect(h(10, 5).moved(forEditAt: 8, newLength: 0, oldLength: 10) == nil)
        }

        @Test func deletingTheStartKeepsTheRest() {
            #expect(h(10, 5).moved(forEditAt: 8, newLength: 0, oldLength: 4)?.range == NSRange(location: 8, length: 3))
        }
    }

    @MainActor
    @Suite("Editor highlights are drawn")
    struct EditorHighlightDrawingTests {
        @Test func highlightBleedIsHorizontalAndIndependentOfHighlightPresence() throws {
            let view = NativeTextView(frame: CGRect(x: 0, y: 0, width: 400, height: 200))
            let manager = try #require(view.textLayoutManager)
            manager.delegate = view.layoutDelegate
            view.string = "Plain text"
            func surface() throws -> CGRect {
                manager.ensureLayout(for: manager.documentRange)
                let fragment = manager.textLayoutFragment(for: manager.documentRange.location)
                return try #require(fragment as? MarkdownTextLayoutFragment).renderingSurfaceBounds
            }

            let original = try surface()
            let highlight = EditorHighlight(color: .yellow, id: "h", range: NSRange(location: 0, length: 5))
            view.highlights = [highlight]
            #expect(try surface() == original)
            view.highlights = []
            #expect(try surface() == original)

            view.highlightConfig = MarkdownHighlightConfig(padding: 6)
            let extra = 6 + ContinuousHighlightContour.edgeSnapTolerance + 1 - 4
            #expect(try surface() == original.insetBy(dx: -extra, dy: 0))
        }

        @Test func highlightPaintsBehindTheText() throws {
            let viewport = CGSize(width: 500, height: 200)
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
            let tlm = try #require(textView.textLayoutManager)
            tlm.delegate = textView.layoutDelegate
            let bridge = LayoutBridge(tlm)
            textView.layoutBridge = bridge
            defer { withExtendedLifetime(bridge) {} }
            textView.string = "Plain words here and a marked passage that wraps."
            textView.recalcOverscroll(for: scrollView)
            tlm.ensureLayout(for: tlm.documentRange)
            tlm.textViewportLayoutController.layoutViewport()

            func magentaPixels() throws -> Int {
                textView.layoutSubtreeIfNeeded()
                scrollView.layoutSubtreeIfNeeded()
                let rep = try #require(scrollView.bitmapImageRepForCachingDisplay(in: scrollView.bounds))
                scrollView.cacheDisplay(in: scrollView.bounds, to: rep)
                var n = 0
                for y in 0 ..< rep.pixelsHigh { for x in 0 ..< rep.pixelsWide {
                    if let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB),
                       c.redComponent + c.blueComponent - 2 * c.greenComponent > 1.0 { n += 1 }
                } }
                return n
            }
            #expect(try magentaPixels() == 0)
            let range = (textView.string as NSString).range(of: "marked passage")
            textView.highlights = [EditorHighlight(
                color: NSColor(srgbRed: 1, green: 0, blue: 1, alpha: 1),
                id: "h",
                range: range,
            )]
            #expect(try magentaPixels() > 200)
            textView.highlights = []
            #expect(try magentaPixels() == 0)
        }
    }

    @MainActor
    @Suite("Editor highlights follow typing")
    struct EditorHighlightTrackingTests {
        private final class ViewportCounter: NSObject, NSTextViewportLayoutControllerDelegate {
            var passes = 0

            func viewportBounds(for _: NSTextViewportLayoutController) -> CGRect {
                CGRect(x: 0, y: 0, width: 400, height: 200)
            }

            func textViewportLayoutController(
                _: NSTextViewportLayoutController,
                configureRenderingSurfaceFor _: NSTextLayoutFragment,
            ) {}

            func textViewportLayoutControllerWillLayout(_: NSTextViewportLayoutController) {
                passes += 1
            }
        }

        @Test func viewportQueriesReadExistingLayoutInUTF16() throws {
            let content = NSTextContentStorage()
            let text = "Hello 🌍"
            content.textStorage = NSTextStorage(string: text)
            let manager = NSTextLayoutManager()
            content.addTextLayoutManager(manager)
            manager.textContainer = NSTextContainer(size: CGSize(width: 400, height: 200))
            let counter = ViewportCounter()
            let viewport = manager.textViewportLayoutController
            viewport.delegate = counter
            let bridge = LayoutBridge(manager)
            defer { withExtendedLifetime(content) {} }

            let range = NSRange(location: 0, length: text.utf16.count)
            #expect(bridge.viewportCharacterRange() == nil)
            #expect(bridge.lineRects(forCharacterRange: range, ensuresLayout: false).isEmpty)
            #expect(counter.passes == 0)

            viewport.layoutViewport()
            #expect(bridge.viewportCharacterRange() == 0 ... text.utf16.count)
            let cached = bridge.lineRects(forCharacterRange: range, ensuresLayout: false)
            #expect(cached.count == 1)
            #expect(cached == bridge.lineRects(forCharacterRange: range))
            #expect(counter.passes == 1)
        }

        @Test func oneViewportPassPerBatchAndNoneInsideStorageEditing() async throws {
            let view = NativeTextView(frame: CGRect(x: 0, y: 0, width: 400, height: 200))
            view.string = String(repeating: "abc ", count: 600)
            // An independent viewport isolates bridge requests from NSTextView's own
            // automatic response to editing the live storage.
            let content = NSTextContentStorage()
            content.textStorage = NSTextStorage(string: view.string)
            let manager = NSTextLayoutManager()
            content.addTextLayoutManager(manager)
            manager.textContainer = NSTextContainer(size: view.frame.size)
            let counter = ViewportCounter()
            manager.textViewportLayoutController.delegate = counter
            let bridge = LayoutBridge(manager)
            view.layoutBridge = bridge
            defer { withExtendedLifetime((bridge, content)) {} }

            let batch = (0 ..< 600).map {
                EditorHighlight(color: .yellow, id: String($0), range: NSRange(location: 4 * $0, length: 2))
            }
            view.highlights = batch
            #expect(counter.passes == 1)
            view.highlights = batch
            #expect(counter.passes == 1)
            view.annotationHighlights = batch
            #expect(counter.passes == 2)
            #expect(view.mdHighlights.count == 1200)
            view.highlightConfig = MarkdownHighlightConfig(padding: 3)
            #expect(counter.passes == 3)
            bridge.invalidateLayout(forCharacterRanges: [NSRange(location: 5000, length: 2)])
            #expect(counter.passes == 3)

            view.onHighlightsShifted = { [weak view] in
                view?.highlights[0].color = .blue
                #expect(counter.passes == 3)
            }
            let storage = try #require(view.textStorage)
            storage.replaceCharacters(in: NSRange(location: 0, length: 0), with: "x")
            #expect(view.highlights.first?.range.location == 1)
            #expect(counter.passes == 3)
            await Task { @MainActor in }.value
            #expect(view.highlights.first?.color == .blue)
            // The move and the recoloring wait for the same turn.
            #expect(counter.passes == 4)
        }

        @Test func highlightsStayOnTheirTextWhileTyping() {
            let textView = NativeTextView(frame: CGRect(x: 0, y: 0, width: 400, height: 200))
            textView.string = "alpha beta gamma"
            let range = (textView.string as NSString).range(of: "beta")
            textView.highlights = [EditorHighlight(color: .yellow, id: "h", range: range)]
            var shifts = 0
            textView.onHighlightsShifted = { shifts += 1 }

            textView.insertText("NEW ", replacementRange: NSRange(location: 0, length: 0))
            let after = textView.highlights[0].range
            #expect((textView.string as NSString).substring(with: after) == "beta")
            #expect(shifts >= 1)

            textView.insertText("X", replacementRange: NSRange(location: after.location + 2, length: 0))
            #expect((textView.string as NSString).substring(with: textView.highlights[0].range) == "beXta")
        }
    }
#endif
