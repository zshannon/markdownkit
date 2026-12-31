import CoreGraphics
import Foundation
@testable import MarkdownEngineCore
import SwiftUI
import Testing

#if os(macOS)
    import AppKit
#else
    import UIKit
#endif

@Suite("Continuous highlight contours")
struct ContinuousHighlightContourTests {
    private func expectAllPathPointsFinite(_ path: CGPath) {
        var elementCount = 0
        path.applyWithBlock { elementPointer in
            elementCount += 1
            let element = elementPointer.pointee
            let pointCount = switch element.type {
            case .addCurveToPoint:
                3
            case .addLineToPoint, .moveToPoint:
                1
            case .addQuadCurveToPoint:
                2
            case .closeSubpath:
                0
            @unknown default:
                0
            }
            for index in 0 ..< pointCount {
                let point = element.points[index]
                #expect(point.x.isFinite)
                #expect(point.y.isFinite)
            }
        }
        #expect(elementCount > 0)
    }

    @Test func adjacentOverlappingLinesProduceSingleBridgedContourPath() throws {
        let lines = [
            CGRect(x: 80, y: 0, width: 220, height: 18),
            CGRect(x: 0, y: 22, width: 300, height: 18),
            CGRect(x: 0, y: 44, width: 150, height: 18),
        ]

        let groups = ContinuousHighlightContour.continuousBlockGroups(from: lines)
        #expect(groups.count == 1)
        #expect(groups[0].count == 3)

        let bridged = ContinuousHighlightContour.bridgedLines(for: groups[0])
        #expect(bridged.count == 3)
        #expect(bridged[0].maxY == 20)
        #expect(bridged[1].minY == 20)
        #expect(bridged[1].maxY == 42)
        #expect(bridged[2].minY == 42)

        let paths = ContinuousHighlightContour.paths(cornerRadius: 6, from: lines)
        #expect(paths.count == 1)
        let contour = try #require(paths.first)
        expectAllPathPointsFinite(contour)

        let bounds = contour.boundingBoxOfPath
        #expect(abs(bounds.minX - 0) < 0.1)
        #expect(abs(bounds.minY - 0) < 0.1)
        #expect(abs(bounds.maxX - 300) < 0.1)
        #expect(abs(bounds.maxY - 62) < 0.1)

        // Points inside the former 4pt inter-line gaps must be inside the bridged contour.
        #expect(contour.contains(CGPoint(x: 150, y: 20)))
        #expect(contour.contains(CGPoint(x: 80, y: 42)))

        // Exterior cutouts must stay outside the contour.
        #expect(!contour.contains(CGPoint(x: 20, y: 8)))
        #expect(!contour.contains(CGPoint(x: 250, y: 52)))

        // Oversized corner radius clamps to half the adjacent edge lengths without NaN/Inf.
        let clampedPaths = ContinuousHighlightContour.paths(cornerRadius: 500, from: lines)
        #expect(clampedPaths.count == 1)
        try expectAllPathPointsFinite(#require(clampedPaths.first))
    }

    @Test func nonOverlappingTwoLineWrapSplitsIntoDisjointPills() {
        let lines = [
            CGRect(x: 250, y: 0, width: 70, height: 18),
            CGRect(x: 0, y: 22, width: 80, height: 18),
        ]

        let groups = ContinuousHighlightContour.continuousBlockGroups(from: lines)
        #expect(groups.count == 2)
        #expect(groups[0] == [lines[0]])
        #expect(groups[1] == [lines[1]])

        let paths = ContinuousHighlightContour.paths(cornerRadius: 5, from: lines)
        #expect(paths.count == 2)
        for path in paths {
            expectAllPathPointsFinite(path)
        }
        #expect(paths[0].contains(CGPoint(x: 285, y: 9)))
        #expect(paths[1].contains(CGPoint(x: 40, y: 31)))
        #expect(!paths[0].contains(CGPoint(x: 160, y: 20)))
        #expect(!paths[1].contains(CGPoint(x: 160, y: 20)))

        // Zero-width touching corners (`maxX == minX`) must also split instead of forming a bowtie.
        let touching = [
            CGRect(x: 100, y: 0, width: 100, height: 18),
            CGRect(x: 0, y: 22, width: 100, height: 18),
        ]
        #expect(ContinuousHighlightContour.continuousBlockGroups(from: touching).count == 2)
    }

    @Test func nearFlushEdgesWithinOnePointFivePointsSnapCleanly() {
        let lines = [
            CGRect(x: 40, y: 0, width: 260, height: 18),
            CGRect(x: 0.4, y: 22, width: 298.8, height: 18),
            CGRect(x: 0.0, y: 44, width: 120, height: 18),
        ]

        let snapped = ContinuousHighlightContour.snappedLines(for: lines)
        #expect(snapped[0].minX == 40)
        #expect(snapped[0].maxX == 300)
        #expect(snapped[1].minX == 0)
        #expect(snapped[1].maxX == 300)
        #expect(snapped[2].minX == 0)
        #expect(snapped[2].maxX == 120)

        // Snapped flush vertical edges collapse cleanly to 8 rectilinear vertices.
        let contour = ContinuousHighlightContour.contourPoints(for: lines)
        #expect(contour.count == 8)

        // Edges farther apart than 1.5pt must not snap.
        let wideGap = [
            CGRect(x: 0, y: 0, width: 100, height: 18),
            CGRect(x: 2.0, y: 22, width: 96, height: 18),
        ]
        let unsnapped = ContinuousHighlightContour.snappedLines(for: wideGap)
        #expect(unsnapped[0].minX == 0)
        #expect(unsnapped[1].minX == 2.0)
        #expect(unsnapped[0].maxX == 100)
        #expect(unsnapped[1].maxX == 98)
    }
}

#if os(macOS)
    @MainActor
    @Suite("Continuous highlight editor integration")
    struct ContinuousHighlightEditorTests {
        private struct SuggestionID: Hashable {
            let token: UUID
        }

        private func makeEditor(
            text: String,
            width: CGFloat = 240,
        ) throws -> (
            bridge: LayoutBridge,
            container: NativeTextViewContainer,
            controller: MarkdownEditorController,
            scrollView: NSScrollView,
            textView: NativeTextView,
        ) {
            let bounds = CGRect(x: 0, y: 0, width: width, height: 400)
            let scrollView = NSScrollView(frame: bounds)
            let container = NativeTextViewContainer(frame: bounds)
            let textView = NativeTextView(frame: bounds)
            let textContainer = try #require(textView.textContainer)
            let textLayoutManager = try #require(textView.textLayoutManager)

            textContainer.lineFragmentPadding = 0
            textContainer.widthTracksTextView = false
            textContainer.size = CGSize(width: width - 20, height: .greatestFiniteMagnitude)
            textView.textContainerInset = CGSize(width: 10, height: 8)
            textLayoutManager.delegate = textView.layoutDelegate

            let font = PlatformFont.systemFont(ofSize: 16)
            textView.baseFont = font
            textView.font = font
            textView.string = text
            textView.textStorage?.addAttribute(
                .font,
                value: font,
                range: NSRange(location: 0, length: (text as NSString).length),
            )

            container.textView = textView
            container.addSubview(textView)
            scrollView.documentView = container

            let bridge = LayoutBridge(textLayoutManager)
            textView.layoutBridge = bridge
            textLayoutManager.ensureLayout(for: textLayoutManager.documentRange)

            let controller = MarkdownEditorController()
            controller.textView = textView
            return (bridge, container, controller, scrollView, textView)
        }

        @Test func contentFreeContinuousBlockCreatesZeroHostsAndRoundTripsIDs() throws {
            let doc = "First suggestion line with enough text to test continuous highlights."
            let (bridge, container, controller, scrollView, textView) = try makeEditor(text: doc)
            _ = (bridge, scrollView)

            let suggestionID = SuggestionID(token: UUID())
            let revisionBefore = controller.highlightRevision

            textView.reconcileAnnotations([
                MarkdownAnnotation(
                    0 ..< 16,
                    id: suggestionID,
                    highlight: .yellowHighlighter,
                    highlightStyle: .continuousBlock,
                ),
            ])

            #expect(textView.annotationHighlights.count == 1)
            #expect(textView.annotationHighlights[0].style == .continuousBlock)
            #expect(textView.annotationOverlays.isEmpty)
            #expect(container.subviews.filter { $0 is NSHostingView<AnyView> }.isEmpty)
            #expect(textView.subviews.filter { $0 is NSHostingView<AnyView> }.isEmpty)
            #expect(controller.highlightRevision == revisionBefore + 1)

            let highlightID = try #require(textView.annotationOverlays.highlightID(forExplicitID: suggestionID))
            #expect(highlightID == textView.annotationHighlights[0].id)
            #expect(textView.annotationOverlays.explicitID(forHighlightID: highlightID) == AnyHashable(suggestionID))

            // Identical reconciliation does not bump revision.
            textView.reconcileAnnotations([
                MarkdownAnnotation(
                    0 ..< 16,
                    id: suggestionID,
                    highlight: .yellowHighlighter,
                    highlightStyle: .continuousBlock,
                ),
            ])
            #expect(controller.highlightRevision == revisionBefore + 1)

            // Clearing removes ID maps and bumps revision.
            textView.removeAllAnnotationOverlays()
            #expect(textView.annotationOverlays.highlightID(forExplicitID: suggestionID) == nil)
            #expect(textView.annotationOverlays.explicitID(forHighlightID: highlightID) == nil)
            #expect(controller.highlightRevision == revisionBefore + 2)
        }

        @Test func hitTestingRejectsBlankTrailingMarginAndHitsPaintedRects() throws {
            let shortLine = "Short line"
            let wrappedParagraph = "Another paragraph that is deliberately long enough to wrap onto multiple lines inside a narrow text container."
            let doc = "\(shortLine)\n\(wrappedParagraph)"
            let (bridge, container, controller, scrollView, textView) = try makeEditor(text: doc, width: 240)
            _ = (bridge, container, scrollView)

            let nsDoc = doc as NSString
            let shortRange = nsDoc.range(of: shortLine)
            let wrappedRange = nsDoc.range(of: wrappedParagraph)

            textView.reconcileAnnotations([
                MarkdownAnnotation(
                    shortRange.location ..< NSMaxRange(shortRange),
                    id: "short",
                    highlight: .blueHighlighter,
                    highlightStyle: .line,
                ),
                MarkdownAnnotation(
                    wrappedRange.location ..< NSMaxRange(wrappedRange),
                    id: "wrapped",
                    highlight: .yellowHighlighter,
                    highlightStyle: .continuousBlock,
                ),
            ])

            let shortFrames = controller.lineFrames(ofAnnotation: "short")
            #expect(shortFrames.count == 1)
            let shortRect = try #require(shortFrames.first)
            #expect(controller.frame(ofAnnotation: "short") == shortRect)

            // Inside painted rect hits "short".
            let insideShort = CGPoint(x: shortRect.midX, y: shortRect.midY)
            #expect(controller.annotationID(at: insideShort) == AnyHashable("short"))

            // Matching filter can exclude "short".
            #expect(controller.annotationID(at: insideShort) { $0 != AnyHashable("short") } == nil)

            // Blank trailing margin to the right of the short line must NOT hit.
            let trailingMargin = CGPoint(x: shortRect.maxX + 60, y: shortRect.midY)
            #expect(controller.annotationID(at: trailingMargin) == nil)

            // Wrapped `.continuousBlock` bridges adjacent lines seamlessly.
            let wrappedFrames = controller.lineFrames(ofAnnotation: "wrapped")
            #expect(wrappedFrames.count >= 2)
            #expect(abs(wrappedFrames[0].maxY - wrappedFrames[1].minY) < 0.01)

            let expectedUnion = wrappedFrames.dropFirst().reduce(wrappedFrames[0]) { $0.union($1) }
            #expect(controller.frame(ofAnnotation: "wrapped") == expectedUnion)

            let overlapMinX = max(wrappedFrames[0].minX, wrappedFrames[1].minX)
            let overlapMaxX = min(wrappedFrames[0].maxX, wrappedFrames[1].maxX)
            let seamPoint = CGPoint(x: (overlapMinX + overlapMaxX) / 2, y: wrappedFrames[1].minY)
            #expect(controller.annotationID(at: seamPoint) == AnyHashable("wrapped"))

            // `frame(ofHighlight:)` also resolves annotation highlights by highlight ID.
            let wrappedHighlightID = try #require(textView.annotationOverlays.highlightID(forExplicitID: "wrapped"))
            #expect(controller.frame(ofHighlight: wrappedHighlightID) != nil)
        }
    }
#endif
