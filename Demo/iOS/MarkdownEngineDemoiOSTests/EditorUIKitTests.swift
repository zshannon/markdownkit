//
//  EditorUIKitTests.swift
//  MarkdownEngineTests
//
//  End-to-end UIKit editor tests (table grid, file drops): the real SwiftUI wrapper in a
//  window, driven through the grid like a user would, asserting on the
//  markdown binding. Hosted by the demo app so UIKit has a window scene to
//  lay out and render in (package tests on iOS run without one).
//

#if os(iOS)
import SwiftUI
import Testing
import UIKit
@testable import MarkdownEngineCore

@MainActor
@Suite("UIKit editor", .serialized)
struct EditorUIKitTests {

    final class Box { var text: String; init(_ t: String) { text = t } }

    struct Harness {
        let window: UIWindow
        let box: Box

        static func find<T: UIView>(_ type: T.Type, in view: UIView) -> T? {
            if let match = view as? T { return match }
            for sub in view.subviews { if let match = find(type, in: sub) { return match } }
            return nil
        }

        var textView: MarkdownUITextView? { Self.find(MarkdownUITextView.self, in: window) }
        var grid: TableGridUIView? { textView.flatMap { Self.find(TableGridUIView.self, in: $0) } }
        var field: TableCellTextField? { grid.flatMap { Self.find(TableCellTextField.self, in: $0) } }

        func spin(_ seconds: Double = 0.3) async {
            try? await Task.sleep(for: .seconds(seconds))
        }
    }

    private func makeHarness(
        _ text: String,
        controller: MarkdownEditorController? = nil,
        onDropFiles: FileDropHandler? = nil
    ) async -> Harness {
        let box = Box(text)
        let binding = Binding(get: { box.text }, set: { box.text = $0 })
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first!
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 390, height: 700)
        window.rootViewController = UIHostingController(rootView: NativeTextViewWrapper(
            text: binding, fontSize: 15, controller: controller, onDropFiles: onDropFiles
        ))
        window.makeKeyAndVisible()
        let h = Harness(window: window, box: box)
        await h.spin(0.6)
        return h
    }

    private func isMarkerHidden(_ tv: MarkdownUITextView, at location: Int) -> Bool {
        let font = tv.textStorage.attribute(.font, at: location, effectiveRange: nil) as? UIFont
        let kern = tv.textStorage.attribute(.kern, at: location, effectiveRange: nil) as? CGFloat
        return (font?.pointSize ?? .greatestFiniteMagnitude) <= 0.2 && (kern ?? 0) < 0
    }

    private func snapshot(_ h: Harness, _ name: String) {
        guard let dir = ProcessInfo.processInfo.environment["MDE_SNAPSHOT_DIR"] else { return }
        let image = UIGraphicsImageRenderer(bounds: h.window.bounds).image { _ in
            h.window.drawHierarchy(in: h.window.bounds, afterScreenUpdates: true)
        }
        try? image.pngData()?.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(name).png"))
    }

    private let doc = "Intro\n\n| a | b |\n|---|---|\n| 1 | 2 |\n\nOutro"

    @Test func everyTableGetsAGrid() async throws {
        let h = await makeHarness(doc)
        let grid = try #require(h.grid)
        #expect(grid.info.table.header == ["a", "b"])
        snapshot(h, "ios-grid-initial")
    }

    @Test func editingACellAndReturnRewritesTheMarkdown() async throws {
        let h = await makeHarness(doc)
        try #require(h.grid).beginEditing(row: 0, column: 1)
        await h.spin()
        let field = try #require(h.field)
        #expect(field.text == "b")
        field.text = "B *x*"
        field.sendActions(for: .editingChanged)   // as typing would
        #expect(field.frame.width >= ("B *x*" as NSString).size(withAttributes: [.font: field.font as Any]).width)
        snapshot(h, "ios-grid-editing")
        _ = field.delegate?.textFieldShouldReturn?(field)
        await h.spin()
        #expect(h.box.text == "Intro\n\n| a   | B *x* |\n| --- | ----- |\n| 1   | 2     |\n\nOutro")
        #expect(h.grid?.editingCell?.row == 1)
        #expect(h.grid?.editingCell?.column == 1)
        snapshot(h, "ios-grid-after-return")
    }

    @Test func returnInTheLastRowAddsARow() async throws {
        let h = await makeHarness(doc)
        try #require(h.grid).beginEditing(row: 1, column: 0)
        await h.spin()
        let field = try #require(h.field)
        _ = field.delegate?.textFieldShouldReturn?(field)
        await h.spin()
        let table = try #require(MarkdownTable(source: h.box.text.components(separatedBy: "\n\n")[1]))
        #expect(table.rows == [["1", "2"], ["", ""]])
        #expect(h.grid?.editingCell?.row == 2)
    }

    @Test func caretIntoTableFocusesTheGrid() async throws {
        let h = await makeHarness(doc)
        let tv = try #require(h.textView)
        tv.becomeFirstResponder()
        tv.selectedRange = NSRange(location: 0, length: 0)
        await h.spin()
        tv.selectedRange = NSRange(location: (doc as NSString).range(of: "| a").location, length: 0)
        await h.spin()
        #expect(h.grid?.editingCell?.row == 0)
        #expect(h.field != nil)
    }

    @Test func cellEditIsOneUndoStep() async throws {
        let h = await makeHarness(doc)
        try #require(h.grid).beginEditing(row: 1, column: 0)
        await h.spin()
        let field = try #require(h.field)
        field.text = "9"
        _ = field.delegate?.textFieldShouldReturn?(field)
        await h.spin()
        #expect(h.box.text.contains("| 9   | 2   |"))
        let tv = try #require(h.textView)
        tv.undoManager?.undo()
        await h.spin()
        #expect(h.box.text == doc, "\(h.box.text.debugDescription)")
        tv.undoManager?.redo()
        await h.spin()
        #expect(h.box.text.contains("| 9   | 2   |"))
    }

    @Test func fileDropInsertsHandlerMarkdownAsOneUndoStep() async throws {
        let h = await makeHarness("Before\nAfter") { files in
            files.map { $0.markdownLink(to: "_attachments/\($0.name)") }.joined(separator: "\n")
        }
        let tv = try #require(h.textView)
        await tv.insertDroppedFiles([DroppedFile(url: URL(fileURLWithPath: "/tmp/cat.png"))], at: 7)
        await h.spin()
        #expect(h.box.text == "Before\n![](_attachments/cat.png)After")
        tv.undoManager?.undo()
        await h.spin()
        #expect(h.box.text == "Before\nAfter")
    }

    @Test func unfocusedInitialLoadHidesHeadingSyntax() async throws {
        let h = await makeHarness("# Heading\n\nSome **bold** text")
        let tv = try #require(h.textView)
        #expect(tv.isEditable)
        #expect(!tv.isFirstResponder)
        #expect(tv.selectedRange == NSRange(location: 0, length: 0))
        #expect(isMarkerHidden(tv, at: 0))
    }

    @Test func focusRevealsSyntaxTracksInlineStylesAndBlurCollapsesAtEOF() async throws {
        let controller = MarkdownEditorController()
        let h = await makeHarness("# Heading\n\nSome **bold** text", controller: controller)
        let tv = try #require(h.textView)
        #expect(isMarkerHidden(tv, at: 0))
        #expect(controller.currentInlineStyles.isEmpty)

        tv.becomeFirstResponder()
        await h.spin()
        #expect(!isMarkerHidden(tv, at: 0))

        let boldStart = (tv.string as NSString).range(of: "bold").location
        tv.selectedRange = NSRange(location: boldStart + 1, length: 0)
        await h.spin()
        #expect(isMarkerHidden(tv, at: 0))
        #expect(!isMarkerHidden(tv, at: boldStart - 2))
        #expect(controller.currentInlineStyles == [.bold])

        let endDoc = "# Title\n\n**end**"
        h.box.text = endDoc
        let coordinator = try #require(tv.delegate as? MarkdownUICoordinator)
        coordinator.load(endDoc, into: tv)
        let endBold = (endDoc as NSString).range(of: "**end**").location
        tv.selectedRange = NSRange(location: endBold + 3, length: 0)
        await h.spin()
        #expect(!isMarkerHidden(tv, at: endBold))
        #expect(controller.currentInlineStyles == [.bold])

        tv.resignFirstResponder()
        await h.spin()
        #expect(isMarkerHidden(tv, at: endBold))
    }

    @Test func tableCellEditingUpdatesCurrentInlineStyles() async throws {
        let controller = MarkdownEditorController()
        let h = await makeHarness(doc, controller: controller)
        try #require(h.grid).beginEditing(row: 0, column: 1)
        await h.spin()
        let field = try #require(h.field)
        #expect(controller.currentInlineStyles.isEmpty)

        let selectAll = field.textRange(from: field.beginningOfDocument, to: field.endOfDocument)
        field.selectedTextRange = selectAll
        controller.toggle(.bold)
        #expect(field.text == "**b**")
        #expect(controller.currentInlineStyles == [.bold])

        controller.toggle(.italic)
        #expect(field.text == "***b***")
        #expect(controller.currentInlineStyles == [.bold, .italic])

        field.text = "`code`"
        if let inside = field.position(from: field.beginningOfDocument, offset: 2) {
            field.selectedTextRange = field.textRange(from: inside, to: inside)
        }
        field.sendActions(for: .editingChanged)
        #expect(controller.currentInlineStyles == [.code])
    }

    @Test func declarativeAnnotationsHighlightAndAlignViews() async throws {
        let content = "First paragraph here.\n\nSecond paragraph with target words."
        let word = (content as NSString).range(of: "target words")
        let wordRange = word.location..<NSMaxRange(word)
        let multiRange = 0..<content.utf16.count
        let box = Box(content)
        let binding = Binding(get: { box.text }, set: { box.text = $0 })
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first!
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 390, height: 700)
        window.rootViewController = UIHostingController(rootView: NativeTextViewWrapper(text: binding, fontSize: 15) {
            Annotation(wordRange, id: "trailing", highlight: Color(red: 1, green: 0, blue: 1, opacity: 0.5), alignment: .topTrailing) {
                Button("Open") {}
                    .frame(width: 48, height: 24)
            }
            Annotation(multiRange, id: "multi", highlight: .greenHighlighter, alignment: .bottomLeading) {
                Color.blue.frame(width: 20, height: 12)
            }
        })
        window.makeKeyAndVisible()
        let h = Harness(window: window, box: box)
        await h.spin(0.6)

        let tv = try #require(h.textView)
        #expect(tv.annotationHighlights.count == 2)
        let wordHighlight = try #require(tv.annotationHighlights.first { $0.id.contains("trailing") })
        #expect(wordHighlight.range == word)
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        #expect(wordHighlight.color.getRed(&r, green: &g, blue: &b, alpha: &a))
        #expect(abs(r - 1.0) < 0.02)
        #expect(abs(g - 0.0) < 0.02)
        #expect(abs(b - 1.0) < 0.02)
        #expect(abs(a - 0.5) < 0.02)

        let bridge = try #require(tv.layoutBridge)
        let wordRect = bridge.highlightBoundingRect(forCharacterRange: word)
            .offsetBy(dx: tv.textContainerInset.left, dy: tv.textContainerInset.top)
        let multiRect = bridge.highlightBoundingRect(forCharacterRange: NSRange(location: 0, length: content.utf16.count))
            .offsetBy(dx: tv.textContainerInset.left, dy: tv.textContainerInset.top)

        let hosted = tv.subviews.filter { String(describing: type(of: $0)).contains("UIHostingView") }
        #expect(hosted.count == 2)
        #expect(hosted.allSatisfy { !$0.isHidden })

        let trailingView = try #require(hosted.first { abs($0.frame.width - 48) < 1 && abs($0.frame.height - 24) < 1 })
        #expect(abs(trailingView.frame.maxX - wordRect.maxX) < 2)
        #expect(abs(trailingView.frame.minY - wordRect.minY) < 2)

        let leadingView = try #require(hosted.first { abs($0.frame.width - 20) < 1 && abs($0.frame.height - 12) < 1 })
        #expect(abs(leadingView.frame.minX - multiRect.minX) < 2)
        #expect(abs(leadingView.frame.maxY - multiRect.maxY) < 2)

        let presets: [Color] = [.blueHighlighter, .greenHighlighter, .orangeHighlighter, .pinkHighlighter, .yellowHighlighter]
        for preset in presets {
            #expect(preset == preset)
            #expect(PlatformColor.mdVerbatim(preset) == PlatformColor.mdVerbatim(preset))
        }

        // Removing annotations clears both highlights and hosted views.
        window.rootViewController = UIHostingController(rootView: NativeTextViewWrapper(text: binding, fontSize: 15))
        await h.spin(0.4)
        let updatedTV = try #require(h.textView)
        #expect(updatedTV.annotationHighlights.isEmpty)
        #expect(updatedTV.subviews.filter { String(describing: type(of: $0)).contains("UIHostingView") }.isEmpty)
    }

    @Test func annotationShowcaseSnapshots() async throws {
        let content = """
        # Q4 Launch Plan

        The core rollout begins on Tuesday once final QA passes. Keep the migration note focused on user-visible behavior and avoid changing billing copy during freeze.

        ## Release Checklist

        - Verify dark mode contrast across onboarding
        - Confirm telemetry tags match funnel events

        First paragraph outlines the staged traffic ramp from internal testers to five percent of active workspaces over forty-eight hours.

        Second paragraph defines the rollback trigger: pause promotion if error rates exceed baseline for ten consecutive minutes or escalations spike.

        Share the post-launch retrospective notes with engineering and design leads.

        Send the final changelog draft to customer success before noon.
        """
        let ns = content as NSString
        func range(of needle: String) -> NSRange { ns.range(of: needle) }
        func swiftRange(_ r: NSRange) -> Range<Int> { r.location..<NSMaxRange(r) }

        let wordNS = range(of: "Tuesday")
        let lineNS = range(of: "Verify dark mode contrast across onboarding")
        let multiStart = range(of: "First paragraph").location
        let multiEnd = NSMaxRange(range(of: "escalations spike."))
        let multiNS = NSRange(location: multiStart, length: multiEnd - multiStart)
        let phraseNS = range(of: "post-launch retrospective notes with engineering and design leads")
        let highlightOnlyNS = range(of: "final changelog draft")

        let box = Box(content)
        let binding = Binding(get: { box.text }, set: { box.text = $0 })
        let config = MarkdownEditorConfiguration(textInsets: TextInsets(horizontal: 28, vertical: 24))
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first!
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 680, height: 720)
        window.overrideUserInterfaceStyle = .light
        window.rootViewController = UIHostingController(rootView: NativeTextViewWrapper(
            text: binding,
            configuration: config,
            fontSize: 16,
            highlightConfig: HighlightConfig(cornerRadius: 2, padding: 2)
        ) {
            Annotation(swiftRange(wordNS), id: "word", highlight: .yellowHighlighter, alignment: .topTrailing) {
                Text("ZS")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 20, height: 20)
                    .background(Color(red: 0.90, green: 0.62, blue: 0.12), in: Circle())
                    .overlay(Circle().strokeBorder(.background, lineWidth: 1.5))
                    .shadow(color: .black.opacity(0.18), radius: 2, y: 1)
                    .fixedSize()
                    .offset(x: 10, y: -12)
            }
            Annotation(swiftRange(lineNS), id: "line", highlight: .blueHighlighter, alignment: .trailing) {
                Button {} label: {
                    HStack(spacing: 4) {
                        Image(systemName: "bubble.left.fill")
                            .font(.system(size: 10, weight: .semibold))
                        Text("2 comments")
                            .font(.system(size: 11, weight: .medium))
                    }
                    .foregroundStyle(.blue)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(.regularMaterial, in: Capsule())
                    .overlay(Capsule().strokeBorder(Color(red: 0.24, green: 0.58, blue: 0.98).opacity(0.35), lineWidth: 0.75))
                    .shadow(color: .black.opacity(0.10), radius: 3, y: 1)
                }
                .buttonStyle(.plain)
                .fixedSize()
                .offset(x: 108, y: 0)
            }
            Annotation(swiftRange(multiNS), id: "multi", highlight: .greenHighlighter, alignment: .topTrailing) {
                Text("AK")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 20, height: 20)
                    .background(Color(red: 0.16, green: 0.64, blue: 0.36), in: Circle())
                    .overlay(Circle().strokeBorder(.background, lineWidth: 1.5))
                    .shadow(color: .black.opacity(0.18), radius: 2, y: 1)
                    .fixedSize()
                    .offset(x: 10, y: -12)
            }
            Annotation(swiftRange(phraseNS), id: "phrase", highlight: .pinkHighlighter, alignment: .bottomTrailing) {
                Text("Review")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.pink)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2.5)
                    .background(Color(red: 0.98, green: 0.36, blue: 0.60).opacity(0.16), in: Capsule())
                    .overlay(Capsule().strokeBorder(Color(red: 0.98, green: 0.36, blue: 0.60).opacity(0.45), lineWidth: 0.75))
                    .fixedSize()
                    .offset(x: 6, y: 15)
            }
            Annotation(swiftRange(highlightOnlyNS), id: "plain", highlight: .orangeHighlighter)
        })
        window.makeKeyAndVisible()
        let h = Harness(window: window, box: box)
        await h.spin(0.6)

        let tv = try #require(h.textView)
        tv.layoutIfNeeded()
        #expect(tv.highlightConfig == HighlightConfig(cornerRadius: 2, padding: 2))
        #expect(tv.annotationHighlights.count == 5)
        let bridge = try #require(tv.layoutBridge)
        let hosted = tv.subviews.filter { String(describing: type(of: $0)).contains("UIHostingView") }
        #expect(hosted.count == 4)
        #expect(hosted.allSatisfy { !$0.isHidden })

        let expectedRanges = [wordNS, lineNS, multiNS, phraseNS]
        for target in expectedRanges {
            let rect = bridge.highlightBoundingRect(forCharacterRange: target)
                .offsetBy(dx: tv.textContainerInset.left, dy: tv.textContainerInset.top)
            let matched = hosted.contains { view in
                abs(view.frame.maxX - rect.maxX) < 2
                    && view.frame.minY >= rect.minY - 2
                    && view.frame.maxY <= rect.maxY + 2
            }
            #expect(matched)
        }

        snapshot(h, "annotations-light")

        window.overrideUserInterfaceStyle = .dark
        tv.setNeedsLayout()
        tv.layoutIfNeeded()
        tv.setNeedsDisplay()
        await h.spin(0.3)
        tv.layoutIfNeeded()
        tv.setNeedsDisplay()
        snapshot(h, "annotations-dark")
    }
}
#endif
