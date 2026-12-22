import Foundation
@testable import MarkdownEngineCore
import SwiftUI
import Testing

#if os(macOS)
    import AppKit
#else
    import UIKit
#endif

@Suite("MarkdownAnnotation DSL and geometry")
struct MarkdownAnnotationDSLTests {
    private func build(@MarkdownAnnotationsBuilder _ content: () -> [MarkdownAnnotation]) -> [MarkdownAnnotation] {
        content()
    }

    @Test func builderSupportsAllControlFlowAndOverloads() {
        let includeOptional = true
        let skipOptional = false
        let useFirstBranch = true
        let maybeAnnotation: MarkdownAnnotation? = Annotation(2 ..< 4, id: "opt", highlight: .pinkHighlighter)
        let nilAnnotation: MarkdownAnnotation? = nil
        let presetList = [
            Annotation(10 ... 12, id: "arr1", highlight: .orangeHighlighter),
            Annotation(14 ..< 16, highlight: .greenHighlighter),
        ]

        let empty = build {}
        #expect(empty.isEmpty)

        let built = build {
            Annotation(0 ..< 5, id: "word", highlight: .blueHighlighter, alignment: .topTrailing) {
                Text("A")
            }
            if includeOptional {
                Annotation(6 ... 9, id: 42, highlight: .yellowHighlighter)
            }
            if skipOptional {
                Annotation(0 ..< 1, id: "skipped", highlight: .pinkHighlighter)
            }
            if useFirstBranch {
                Annotation(1 ..< 3, id: "branch", highlight: .greenHighlighter) {
                    Text("First")
                }
            } else {
                Annotation(1 ..< 3, id: "branch", highlight: .orangeHighlighter) {
                    Text("Second")
                }
            }
            switch 1 {
            case 0:
                Annotation(0 ..< 1, id: "sw0", highlight: .blueHighlighter)
            default:
                Annotation(4 ..< 6, id: "sw1", highlight: .orangeHighlighter)
            }
            for i in 0 ..< 2 {
                Annotation(i ..< (i + 1), id: UUID(), highlight: .yellowHighlighter)
            }
            presetList
            maybeAnnotation
            nilAnnotation
        }

        #expect(built.count == 9)
        #expect(built[0].range == 0 ..< 5)
        #expect(built[0].alignment == .topTrailing)
        #expect(built[0].content != nil)
        #expect(built[1].range == 6 ..< 10)
        #expect(built[1].alignment == .center)
        #expect(built[1].content == nil)
        #expect(built[1].id == AnyHashable(42))
        #expect(built[2].id == AnyHashable("branch"))
        #expect(built[3].id == AnyHashable("sw1"))
        #expect(built[6].range == 10 ..< 13)
        #expect(built[7].range == 14 ..< 16)
        #expect(built[8].id == AnyHashable("opt"))
    }

    @Test func clampingHandlesEdgesAndEmptyDocuments() {
        #expect(Annotation(0 ..< 5, highlight: .yellowHighlighter).clampedNSRange(documentLength: 0) == nil)
        #expect(Annotation(10 ..< 15, highlight: .yellowHighlighter).clampedNSRange(documentLength: 10) == nil)
        #expect(Annotation(5 ..< 5, highlight: .yellowHighlighter).clampedNSRange(documentLength: 10) == nil)
        #expect(Annotation(-3 ..< 4, highlight: .yellowHighlighter).clampedNSRange(documentLength: 10) == NSRange(
            location: 0,
            length: 4,
        ))
        #expect(Annotation(6 ..< 20, highlight: .yellowHighlighter).clampedNSRange(documentLength: 10) == NSRange(
            location: 6,
            length: 4,
        ))
        #expect(Annotation(0 ... 4, highlight: .yellowHighlighter).clampedNSRange(documentLength: 10) == NSRange(
            location: 0,
            length: 5,
        ))
    }

    @Test func alignedFrameMatchesAllNineAlignmentsAndRTL() {
        let rect = CGRect(x: 100, y: 200, width: 200, height: 80)
        let size = CGSize(width: 20, height: 10)

        let cases: [(Alignment, CGPoint)] = [
            (.topLeading, CGPoint(x: 100, y: 200)),
            (.top, CGPoint(x: 190, y: 200)),
            (.topTrailing, CGPoint(x: 280, y: 200)),
            (.leading, CGPoint(x: 100, y: 235)),
            (.center, CGPoint(x: 190, y: 235)),
            (.trailing, CGPoint(x: 280, y: 235)),
            (.bottomLeading, CGPoint(x: 100, y: 270)),
            (.bottom, CGPoint(x: 190, y: 270)),
            (.bottomTrailing, CGPoint(x: 280, y: 270)),
        ]
        for (alignment, expectedOrigin) in cases {
            let frame = MarkdownAnnotation.alignedFrame(for: size, in: rect, alignment: alignment, isRightToLeft: false)
            #expect(frame == CGRect(origin: expectedOrigin, size: size))
        }

        #expect(MarkdownAnnotation.alignedFrame(for: size, in: rect, alignment: .topLeading, isRightToLeft: true)
            .origin == CGPoint(
                x: 280,
                y: 200,
            ))
        #expect(MarkdownAnnotation.alignedFrame(for: size, in: rect, alignment: .topTrailing, isRightToLeft: true)
            .origin == CGPoint(
                x: 100,
                y: 200,
            ))
        #expect(MarkdownAnnotation.alignedFrame(for: size, in: rect, alignment: .leading, isRightToLeft: true)
            .origin == CGPoint(
                x: 280,
                y: 235,
            ))
        #expect(MarkdownAnnotation.alignedFrame(for: size, in: rect, alignment: .trailing, isRightToLeft: true)
            .origin == CGPoint(
                x: 100,
                y: 235,
            ))
        #expect(MarkdownAnnotation.alignedFrame(for: size, in: rect, alignment: .bottomLeading, isRightToLeft: true)
            .origin == CGPoint(
                x: 280,
                y: 270,
            ))
        #expect(MarkdownAnnotation.alignedFrame(for: size, in: rect, alignment: .bottomTrailing, isRightToLeft: true)
            .origin == CGPoint(
                x: 100,
                y: 270,
            ))

        // View larger than highlight rectangle stays aligned around the guide.
        let big = CGSize(width: 240, height: 100)
        #expect(MarkdownAnnotation.alignedFrame(for: big, in: rect, alignment: .center) == CGRect(
            x: 80,
            y: 190,
            width: 240,
            height: 100,
        ))
    }

    @Test func highlightConfigDefaultsClampsAndEquality() {
        let defaultConfig = HighlightConfig()
        #expect(defaultConfig.cornerRadius == 0)
        #expect(defaultConfig.padding == 0)
        #expect(defaultConfig == MarkdownHighlightConfig(cornerRadius: 0, padding: 0))

        let clamped = HighlightConfig(cornerRadius: -4, padding: -2.5)
        #expect(clamped.cornerRadius == 0)
        #expect(clamped.padding == 0)
        #expect(clamped == defaultConfig)

        let custom = HighlightConfig(cornerRadius: 2, padding: 3)
        #expect(custom.cornerRadius == 2)
        #expect(custom.padding == 3)
        #expect(custom != defaultConfig)
    }

    #if os(macOS)
        @Test func verbatimColorAndHighlighterPresetsResolveInLightAndDark() throws {
            let verbatim = PlatformColor.mdVerbatim(Color(red: 1, green: 0, blue: 1, opacity: 0.5))
                .usingColorSpace(.sRGB)
            let exact = try #require(verbatim)
            #expect(abs(exact.redComponent - 1.0) < 0.02)
            #expect(abs(exact.greenComponent - 0.0) < 0.02)
            #expect(abs(exact.blueComponent - 1.0) < 0.02)
            #expect(abs(exact.alphaComponent - 0.5) < 0.02)

            let light = try #require(NSAppearance(named: .aqua))
            let dark = try #require(NSAppearance(named: .darkAqua))
            let presets: [(Color, KeyPath<NSColor, CGFloat>)] = [
                (.blueHighlighter, \.blueComponent),
                (.greenHighlighter, \.greenComponent),
                (.yellowHighlighter, \.redComponent),
                (.pinkHighlighter, \.redComponent),
                (.orangeHighlighter, \.redComponent),
            ]
            for (color, dominant) in presets {
                #expect(color == color)
                let platform = PlatformColor.mdVerbatim(color)
                #expect(platform == PlatformColor.mdVerbatim(color))
                for appearance in [light, dark] {
                    let resolved = try #require(platform.mdResolved(in: appearance).usingColorSpace(.sRGB))
                    #expect((0.15 ... 0.45).contains(resolved.alphaComponent))
                    #expect(resolved[keyPath: dominant] > 0.7)
                }
            }
        }
    #endif
}

#if os(macOS)
    @MainActor
    @Suite("MarkdownAnnotation AppKit integration", .serialized)
    struct MarkdownAnnotationAppKitTests {
        private struct Harness {
            let window: NSWindow
            let scrollView: NSScrollView
            let container: NativeTextViewContainer
            let textView: NativeTextView
            let controller: MarkdownEditorController
            let host: NSHostingView<AnyView>
        }

        private func makeHarness(
            text: String,
            controller: MarkdownEditorController? = nil,
            size: CGSize = CGSize(width: 560, height: 320),
            @MarkdownAnnotationsBuilder annotations: () -> [MarkdownAnnotation],
        ) async throws -> Harness {
            _ = NSApplication.shared
            let controller = controller ?? MarkdownEditorController()
            var mutableText = text
            let binding = Binding(get: { mutableText }, set: { mutableText = $0 })
            let built = annotations()
            let root = AnyView(NativeTextViewWrapper(
                text: binding,
                fontName: "Helvetica",
                fontSize: 16,
                controller: controller,
            ) {
                built
            })
            let host = NSHostingView(rootView: root)
            let window = NSWindow(
                contentRect: CGRect(origin: .zero, size: size),
                styleMask: [.titled],
                backing: .buffered,
                defer: false,
            )
            window.isReleasedWhenClosed = false
            window.contentView = host
            window.makeKeyAndOrderFront(nil)
            try? await Task.sleep(for: .seconds(0.35))

            func find<T: NSView>(_ type: T.Type, in view: NSView) -> T? {
                if let match = view as? T { return match }
                for sub in view.subviews {
                    if let match = find(type, in: sub) { return match }
                }
                return nil
            }

            let scrollView = try #require(find(ClampedScrollView.self, in: host))
            let container = try #require(find(NativeTextViewContainer.self, in: scrollView))
            let textView = try #require(find(NativeTextView.self, in: container))
            return Harness(
                window: window,
                scrollView: scrollView,
                container: container,
                textView: textView,
                controller: controller,
                host: host,
            )
        }

        private func updateHarness(
            _ h: Harness,
            text: String,
            @MarkdownAnnotationsBuilder annotations: () -> [MarkdownAnnotation],
        ) async {
            var mutableText = text
            let binding = Binding(get: { mutableText }, set: { mutableText = $0 })
            let built = annotations()
            h.host.rootView = AnyView(NativeTextViewWrapper(
                text: binding,
                fontName: "Helvetica",
                fontSize: 16,
                controller: h.controller,
            ) {
                built
            })
            try? await Task.sleep(for: .seconds(0.25))
        }

        private func magentaCount(in scrollView: NSScrollView, yRange: Range<CGFloat>? = nil) throws -> Int {
            scrollView.layoutSubtreeIfNeeded()
            let rep = try #require(scrollView.bitmapImageRepForCachingDisplay(in: scrollView.bounds))
            scrollView.cacheDisplay(in: scrollView.bounds, to: rep)
            let scaleY = CGFloat(rep.pixelsHigh) / max(1, scrollView.bounds.height)
            let rows: Range<Int>
            if let yRange {
                let lower = max(0, Int(floor(yRange.lowerBound * scaleY)))
                let upper = min(rep.pixelsHigh, max(lower + 1, Int(ceil(yRange.upperBound * scaleY))))
                rows = lower ..< upper
            } else {
                rows = 0 ..< rep.pixelsHigh
            }
            var count = 0
            for y in rows {
                for x in 0 ..< rep.pixelsWide {
                    if let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB),
                       c.redComponent + c.blueComponent - 2 * c.greenComponent > 1.0
                    {
                        count += 1
                    }
                }
            }
            return count
        }

        @Test func multiParagraphHighlightPaintsBothParagraphsAndClears() async throws {
            let doc = "First paragraph here.\n\nSecond paragraph here."
            let full = 0 ..< doc.utf16.count
            let h = try await makeHarness(text: doc) {
                Annotation(full, id: "multi", highlight: Color(red: 1, green: 0, blue: 1))
            }
            defer { h.window.close() }

            let totalPixels = try magentaCount(in: h.scrollView)
            #expect(totalPixels > 400)

            let p2Range = (doc as NSString).range(of: "Second paragraph")
            let bridge = try #require(h.textView.layoutBridge)
            let offsetY = h.textView.textContainerOrigin.y + h.textView.frame.origin.y - h.scrollView.contentView.bounds
                .origin.y
            let p2Box = bridge.highlightBoundingRect(forCharacterRange: p2Range)
            let lowerPixels = try magentaCount(
                in: h.scrollView,
                yRange: (p2Box.minY + offsetY) ..< (p2Box.maxY + offsetY),
            )
            #expect(lowerPixels > 100)

            let p1Range = (doc as NSString).range(of: "First paragraph")
            let p1Box = bridge.highlightBoundingRect(forCharacterRange: p1Range)
            let upperPixels = try magentaCount(
                in: h.scrollView,
                yRange: (p1Box.minY + offsetY) ..< (p1Box.maxY + offsetY),
            )
            #expect(upperPixels > 100)

            await updateHarness(h, text: doc) {}
            #expect(try magentaCount(in: h.scrollView) == 0)
        }

        @Test func attachedViewAlignsReactivelyAndCoexistsWithControllerHighlights() async throws {
            let doc = "Alpha beta gamma\n\nSecond line with target words here."
            let target = (doc as NSString).range(of: "target words")
            let targetRange = target.location ..< NSMaxRange(target)
            let alpha = (doc as NSString).range(of: "Alpha")
            let alphaRange = alpha.location ..< NSMaxRange(alpha)

            let controller = MarkdownEditorController()
            let h = try await makeHarness(text: doc, controller: controller) {
                Annotation(targetRange, id: "badge", highlight: .yellowHighlighter, alignment: .topTrailing) {
                    Color.red.frame(width: 24, height: 24)
                }
            }
            defer { h.window.close() }

            controller.highlights = [EditorHighlight(id: "ctrl", range: alpha, color: .cyan)]
            #expect(h.textView.mdHighlights.count == 2)
            #expect(h.textView.mdHighlights.contains(where: { $0.id == "ctrl" }))

            let bridge = try #require(h.textView.layoutBridge)
            let hostedViews = h.container.subviews.filter { $0 is NSHostingView<AnyView> }
            #expect(hostedViews.count == 1)
            let badgeView = try #require(hostedViews.first)
            #expect(!badgeView.isHidden)
            #expect(abs(badgeView.frame.width - 24) < 1)
            #expect(abs(badgeView.frame.height - 24) < 1)

            let targetRect = bridge.highlightBoundingRect(forCharacterRange: target)
                .offsetBy(dx: h.textView.frame.origin.x + h.textView.textContainerOrigin.x,
                          dy: h.textView.frame.origin.y + h.textView.textContainerOrigin.y)
            #expect(abs(badgeView.frame.maxX - targetRect.maxX) < 2)
            #expect(abs(badgeView.frame.minY - targetRect.minY) < 2)

            // Move range & switch alignment to .bottomLeading; same hosted view updates in place.
            await updateHarness(h, text: doc) {
                Annotation(alphaRange, id: "badge", highlight: .blueHighlighter, alignment: .bottomLeading) {
                    Color.red.frame(width: 24, height: 24)
                }
            }
            let alphaRect = bridge.highlightBoundingRect(forCharacterRange: alpha)
                .offsetBy(dx: h.textView.frame.origin.x + h.textView.textContainerOrigin.x,
                          dy: h.textView.frame.origin.y + h.textView.textContainerOrigin.y)
            #expect(h.container.subviews.filter { $0 is NSHostingView<AnyView> }.count == 1)
            #expect(badgeView.superview === h.container)
            #expect(abs(badgeView.frame.minX - alphaRect.minX) < 2)
            #expect(abs(badgeView.frame.maxY - alphaRect.maxY) < 2)

            // Remove annotation -> hosted view removed while controller highlight remains.
            await updateHarness(h, text: doc) {}
            #expect(h.container.subviews.filter { $0 is NSHostingView<AnyView> }.isEmpty)
            #expect(h.textView.mdHighlights.count == 1)
            #expect(h.textView.mdHighlights.first?.id == "ctrl")
        }

        @Test func modifierAndUnlabeledTrailingClosureAttachAnnotations() {
            var text = "Hello world"
            let binding = Binding(get: { text }, set: { text = $0 })

            let trailing = NativeTextViewWrapper(text: binding) {
                Annotation(0 ..< 5, id: "trailing", highlight: .yellowHighlighter)
            }
            #expect(trailing.annotations.count == 1)
            #expect(trailing.annotations.first?.id == AnyHashable("trailing"))

            let modified = NativeTextViewWrapper(
                text: binding,
                onLinkClick: { _ in },
            )
            .annotations {
                Annotation(0 ..< 5, id: "mod1", highlight: .blueHighlighter)
                Annotation(6 ..< 11, id: "mod2", highlight: .greenHighlighter) {
                    Text("Tag")
                }
            }
            #expect(modified.annotations.count == 2)
            #expect(modified.annotations.map(\.id) == [AnyHashable("mod1"), AnyHashable("mod2")])
        }

        @Test func identicalPresetAnnotationsDoNotChurnHighlights() async throws {
            let doc = "Hello preset highlight world."
            let range = 0 ..< 5
            let h = try await makeHarness(text: doc) {
                Annotation(range, id: "preset", highlight: .yellowHighlighter) {
                    Color.red.frame(width: 12, height: 12)
                }
            }
            defer { h.window.close() }

            let before = h.textView.annotationHighlights
            #expect(before.count == 1)
            let beforeColor = before[0].color
            let beforeView = try #require(h.container.subviews.first { $0 is NSHostingView<AnyView> })

            await updateHarness(h, text: doc) {
                Annotation(range, id: "preset", highlight: .yellowHighlighter) {
                    Color.red.frame(width: 12, height: 12)
                }
            }
            let after = h.textView.annotationHighlights
            #expect(after.count == 1)
            #expect(after[0].id == before[0].id)
            #expect(after[0].range == before[0].range)
            #expect(after[0].color === beforeColor)
            let afterView = try #require(h.container.subviews.first { $0 is NSHostingView<AnyView> })
            #expect(afterView === beforeView)
        }

        @Test func highlightConfigPaddingUpdatesRenderedPixels() async throws {
            let doc = "Padding test highlight line."
            let range = (doc as NSString).range(of: "test highlight")
            let h = try await makeHarness(text: doc) {
                Annotation(range.location ..< NSMaxRange(range), id: "pad", highlight: Color(red: 1, green: 0, blue: 1))
            }
            defer { h.window.close() }

            #expect(h.textView.highlightConfig == HighlightConfig())
            let zeroPaddingPixels = try magentaCount(in: h.scrollView)
            #expect(zeroPaddingPixels > 100)

            h.textView.highlightConfig = HighlightConfig(cornerRadius: 0, padding: 3)
            try? await Task.sleep(for: .seconds(0.15))
            let paddedPixels = try magentaCount(in: h.scrollView)
            #expect(paddedPixels > zeroPaddingPixels)
        }
    }
#endif
