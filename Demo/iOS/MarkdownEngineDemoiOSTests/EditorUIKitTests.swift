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
    @testable import MarkdownEngineCore
    import SwiftUI
    import Testing
    import UIKit
    import UIKit.UIGestureRecognizerSubclass

    private extension NSAttributedString.Key {
        /// Stands in for the mark of UIKit's spell checker, which has no public name either.
        static let testSpellingMark = NSAttributedString.Key("MarkdownKitTestSpellingMark")
    }

    @MainActor
    @Suite("UIKit editor", .serialized)
    struct EditorUIKitTests {
        final class Box { var text: String; init(_ t: String) { text = t } }

        @MainActor
        struct Harness {
            let box: Box
            var field: TableCellTextField? { grid.flatMap { Self.find(TableCellTextField.self, in: $0) } }
            var grid: TableGridUIView? { textView.flatMap { Self.find(TableGridUIView.self, in: $0) } }
            var textView: MarkdownUITextView? { Self.find(MarkdownUITextView.self, in: window) }
            let window: UIWindow

            static func find<T: UIView>(_ type: T.Type, in view: UIView) -> T? {
                if let match = view as? T { return match }
                for sub in view.subviews { if let match = find(type, in: sub) { return match } }
                return nil
            }

            func spin(_ seconds: Double = 0.3) async {
                try? await Task.sleep(for: .seconds(seconds))
            }
        }

        private func makeHarness(
            _ text: String,
            controller: MarkdownEditorController? = nil,
            onDropFiles: FileDropHandler? = nil,
        ) async -> Harness {
            let box = Box(text)
            let binding = Binding(get: { box.text }, set: { box.text = $0 })
            let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first!
            let window = UIWindow(windowScene: scene)
            window.frame = CGRect(x: 0, y: 0, width: 390, height: 700)
            window.rootViewController = UIHostingController(rootView: NativeTextViewWrapper(
                text: binding, fontSize: 15, controller: controller, onDropFiles: onDropFiles,
            ))
            window.makeKeyAndVisible()
            let h = Harness(box: box, window: window)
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

        @Test func writingToolsUndoThenImmediateEditCancelsDeferredPublication() async {
            let tv = MarkdownUITextView()
            var value = "Initial"
            var writes: [String] = []
            let binding = Binding(get: { value }, set: { value = $0; writes.append($0) })
            let coordinator = NativeTextViewWrapper(text: binding).makeCoordinator()
            tv.delegate = coordinator
            coordinator.load(value, into: tv)
            coordinator.textViewWritingToolsWillBegin(tv)
            coordinator.recordWritingToolsUndo("Restored")
            tv.text = "Stale acceptance"
            coordinator.textViewDidChange(tv)
            coordinator.textViewWritingToolsDidEnd(tv)
            #expect(tv.string == "Restored")
            #expect(writes.isEmpty)
            tv.mdReplace(NSRange(location: 8, length: 0), with: "!")
            coordinator.textViewDidChange(tv)
            #expect(writes == ["Restored!"])
            await drainMainQueue()
            #expect(writes == ["Restored!"])
        }

        private struct Note: MarkdownComponent {
            static let name = "note"
            var label: String?
        }

        @Test func nestedEditorOutlivesUpdatesOfItsContainer() throws {
            func registration(fontSize: CGFloat) -> MarkdownComponentRegistration {
                Component(Note.self) { note, body, context in
                    Text(note.label ?? "")
                    NativeTextViewWrapper(
                        text: Binding(get: { body }, set: { context.update(note, body: $0) }), fontSize: fontSize,
                    )
                }
            }
            func directive(_ source: String) throws -> MarkdownDirective {
                try #require(MarkdownDirective(source: source))
            }
            let actions = MarkdownComponentActions(replaceSource: { _ in }, revealSource: {})
            let host = try registration(fontSize: 14).makeHost(directive(":::note[A]\nx\n:::"), true, actions)
            let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            let window = UIWindow(windowScene: scene)
            window.frame = CGRect(x: 0, y: 0, width: 390, height: 700)
            window.rootViewController = host.viewController
            window.isHidden = false
            window.layoutIfNeeded()
            let nested = try #require(Harness.find(MarkdownUITextView.self, in: window))
            #expect(nested.string == "x")
            try host.update(directive(":::note[B]\nx **y**\n:::"), isEditable: true)
            #expect(registration(fontSize: 18).refresh(host))
            window.layoutIfNeeded()
            #expect(Harness.find(MarkdownUITextView.self, in: window) === nested)
            #expect(nested.string == "x **y**")
            #expect(nested.baseFont.pointSize == 18)
        }

        @Test func tableCellCommitSurvivesTypingImmediatelyAboveTable() throws {
            let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            let window = try #require(scene.keyWindow)
            let tv = MarkdownUITextView()
            tv.frame = CGRect(x: 0, y: 0, width: 390, height: 700)
            window.addSubview(tv)
            defer {
                tv.removeAllTableOverlays()
                tv.removeFromSuperview()
            }
            let source = "Intro\n| a | b |\n|---|---|\n| 1 | 2 |\n\nOutro"
            let coordinator = NativeTextViewWrapper(text: .constant(source)).makeCoordinator()
            tv.delegate = coordinator
            coordinator.load(source, into: tv)
            tv.layoutIfNeeded()
            tv.performTableOverlayUpdate()
            let grid = try #require(tv.tableOverlays.values.first?.gridView)

            try #require(tv.becomeFirstResponder())
            tv.selectedRange = NSRange(location: "Intro".utf16.count, length: 0)
            tv.insertText("!")
            try #require(coordinator.lastSyncedText.hasPrefix("Intro!\n"))

            // Commit before the scheduled overlay update reconciles the restyled header.
            grid.beginEditing(column: 0, row: 0)
            let field = try #require(grid.field)
            field.text = "edited"
            var expected = grid.info.table
            expected[0, 0] = "edited"
            _ = field.delegate?.textFieldShouldReturn?(field)
            #expect(tv.string == "Intro!\n" + expected.markdown() + "\n\nOutro")
        }

        @Test(arguments: [false, true], [false, true])
        func tableRepositionRefreshesShiftedAnchorsBeforeReconciliation(removeAnchor: Bool, teardown: Bool) throws {
            let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            let window = try #require(scene.keyWindow)
            let tv = MarkdownUITextView()
            tv.frame = CGRect(x: 0, y: 0, width: 390, height: 700)
            window.addSubview(tv)
            defer {
                tv.removeAllTableOverlays()
                tv.removeFromSuperview()
            }
            let coordinator = NativeTextViewWrapper(text: .constant(doc)).makeCoordinator()
            tv.delegate = coordinator
            coordinator.load(doc, into: tv)
            tv.layoutIfNeeded()
            tv.performTableOverlayUpdate()
            let overlay = try #require(tv.tableOverlays.values.first)
            let anchor = overlay.anchorRange
            let prefix = "Another paragraph 🌍\n"
            let shifted = NSRange(location: anchor.location + prefix.utf16.count, length: anchor.length)
            tv.textStorage.replaceCharacters(in: NSRange(location: 0, length: 0), with: prefix)
            try #require(NSMaxRange(anchor) <= tv.textStorage.length)
            try #require(tv.textStorage
                .attribute(.scrollableBlockSourceID, at: anchor.location, effectiveRange: nil) == nil)
            try #require(tv.textStorage.attribute(
                .scrollableBlockSourceID,
                at: shifted.location,
                effectiveRange: nil,
            ) as? Int == overlay.sourceID)
            let layout = try #require(tv.textLayoutManager)
            layout.ensureLayout(for: layout.documentRange)
            let bridge = try #require(tv.layoutBridge)
            let expected = bridge.boundingRect(forCharacterRange: shifted, in: tv.textContainer)
            try #require(expected.isEmpty == false)
            overlay.frame.origin.y = -100
            tv.repositionTableOverlays()
            #expect(overlay.anchorRange == shifted)
            #expect(abs(overlay.frame.minY - expected.minY - tv.textContainerInset.top) < 0.5)

            // A stale length at the right location also needs repair.
            overlay.anchorRange.length += 1
            tv.repositionTableOverlays()
            #expect(overlay.anchorRange == shifted)

            let grid = overlay.gridView
            grid.beginEditing(column: 0, row: 0)
            let field = try #require(grid.field)
            field.text = "edited"
            if removeAnchor {
                tv.textStorage.removeAttribute(.scrollableBlockSourceID, range: shifted)
                overlay.frame.origin.y = -100
                tv.repositionTableOverlays()
                #expect(overlay.frame.minY == -100)
                overlay.anchorRange = NSRange(location: tv.textStorage.length, length: 2)
                tv.repositionTableOverlays()
                #expect(overlay.frame.minY == -100)
            }

            // Commit in the same turn, before the coalesced overlay update can run.
            var expectedTable = grid.info.table
            expectedTable[0, 0] = "edited"
            if teardown {
                // Move the anchor again, without repositioning or restoring its original offset.
                tv.textStorage.deleteCharacters(in: NSRange(location: 0, length: "Another ".utf16.count))
                tv.removeAllTableOverlays(commitPendingEdits: true)
            } else {
                _ = field.delegate?.textFieldShouldReturn?(field)
                #expect(tv.session.table.pending?.tableLocation == (removeAnchor ? nil : shifted.location))
            }
            let expectedPrefix = teardown ? "paragraph 🌍\n" : prefix
            let expectedBody = removeAnchor ? doc : "Intro\n\n" + expectedTable.markdown() + "\n\nOutro"
            #expect(tv.string == expectedPrefix + expectedBody)
        }

        private func drainMainQueue() async {
            await Task { @MainActor in }.value
        }

        /// One hop for the pipe's deferred work, and one for what that work defers.
        private func settleEditor() async {
            await drainMainQueue()
            await drainMainQueue()
        }

        @Test func updateUIViewLoadsLiterallyDifferentUnicode() async throws {
            let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            let window = UIWindow(windowScene: scene)
            defer { window.isHidden = true }
            let box = Box("é")
            let binding = Binding(get: { box.text }, set: { box.text = $0 })
            let host = UIHostingController(rootView: NativeTextViewWrapper(text: binding))
            window.rootViewController = host
            window.makeKeyAndVisible()
            window.layoutIfNeeded()
            await drainMainQueue()
            let tv = try #require(Harness.find(MarkdownUITextView.self, in: window))
            try #require(tv.string.utf16.count == 1)
            box.text = "e\u{0301}"
            // Trigger a wrapper update even though Swift String equality ignores normalization.
            host.rootView = NativeTextViewWrapper(text: binding, isEditable: false)
            host.view.layoutIfNeeded()
            await drainMainQueue()
            #expect(Harness.find(MarkdownUITextView.self, in: window) === tv)
            #expect(tv.isEditable == false)
            #expect(tv.string.utf16.count == 2)
            #expect(tv.string.utf16.elementsEqual(box.text.utf16))
            #expect(tv.markdownCoordinator?.lastSyncedText.utf16.count == 2)
        }

        @Test func toolbarReusesHostAcrossFocusChanges() async throws {
            let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            let window = UIWindow(windowScene: scene)
            defer { window.isHidden = true }
            let controller = MarkdownEditorController()
            let editor = NativeTextViewWrapper(text: .constant("Text"), controller: controller)
                .toolbar { _ in Format(.bold) }
            window.rootViewController = UIHostingController(rootView: editor)
            window.makeKeyAndVisible()
            window.layoutIfNeeded()
            await drainMainQueue()
            let container = try #require(Harness.find(MarkdownEditorUIContainerView.self, in: window))
            let tv = container.textView
            let inset = tv.contentInset.bottom
            try #require(tv.becomeFirstResponder())
            await drainMainQueue()
            window.layoutIfNeeded()
            let first = try #require(builtInToolbarViews(in: window).first)
            #expect(controller.isEditingAnything)
            #expect(tv.contentInset.bottom > inset)
            try #require(tv.resignFirstResponder())
            await drainMainQueue()
            window.layoutIfNeeded()
            #expect(controller.isEditingAnything == false)
            #expect(first.superview == nil)
            #expect(tv.contentInset.bottom == inset)
            try #require(tv.becomeFirstResponder())
            await drainMainQueue()
            #expect(first.superview === container)
            #expect(builtInToolbarCount(in: window) == 1)
            container.detach()
            #expect(first.superview == nil)
        }

        private final class ViewportCounter: NSObject, NSTextViewportLayoutControllerDelegate {
            var passes = 0

            func viewportBounds(for _: NSTextViewportLayoutController) -> CGRect {
                CGRect(x: 0, y: 0, width: 390, height: 300)
            }

            func textViewportLayoutController(
                _: NSTextViewportLayoutController,
                configureRenderingSurfaceFor _: NSTextLayoutFragment,
            ) {}

            func textViewportLayoutControllerWillLayout(_: NSTextViewportLayoutController) {
                passes += 1
            }
        }

        @Test func highlightCallbackCannotLayOutDuringStorageEditing() async {
            let tv = MarkdownUITextView()
            tv.text = "alpha beta"
            let content = NSTextContentStorage()
            content.textStorage = NSTextStorage(string: tv.string)
            let manager = NSTextLayoutManager()
            content.addTextLayoutManager(manager)
            manager.textContainer = NSTextContainer(size: CGSize(width: 390, height: 300))
            let counter = ViewportCounter()
            manager.textViewportLayoutController.delegate = counter
            tv.layoutBridge = LayoutBridge(manager)
            defer { withExtendedLifetime(content) {} }
            tv.highlights = [EditorHighlight(color: .yellow, id: "a", range: NSRange(location: 1, length: 3))]
            let before = counter.passes
            tv.onHighlightsShifted = { [weak tv] in
                tv?.highlights[0].color = .blue
                #expect(counter.passes == before)
            }
            tv.textStorage.replaceCharacters(in: NSRange(location: 0, length: 0), with: "x")
            #expect(counter.passes == before)
            await drainMainQueue()
            #expect(tv.highlights.first?.color == .blue)
            #expect(tv.highlights.first?.range.location == 2)
            // The move and the recoloring wait for the same turn.
            #expect(counter.passes == before + 1)
        }

        @Test func switchingDocumentsLeavesTheHighlightsAlone() async throws {
            let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            let window = UIWindow(windowScene: scene)
            defer { window.isHidden = true }
            let controller = MarkdownEditorController()
            func editor(_ text: String, documentId: String) -> NativeTextViewWrapper {
                NativeTextViewWrapper(text: .constant(text), documentId: documentId, controller: controller)
            }
            let host = UIHostingController(rootView: editor("alpha beta", documentId: "first"))
            window.rootViewController = host
            window.makeKeyAndVisible()
            window.layoutIfNeeded()
            await settleEditor()
            let tv = try #require(controller.textView)
            controller.highlights = [EditorHighlight(color: .yellow, id: "a", range: NSRange(location: 6, length: 4))]
            var shifts = 0
            controller.onHighlightsShifted = { shifts += 1 }
            tv.textStorage.replaceCharacters(in: NSRange(location: 0, length: 0), with: "x")
            try #require(shifts == 1)
            try #require(tv.highlightLayoutTask != nil)

            // The host hands over the incoming document's highlights along with its text.
            let incoming = [EditorHighlight(color: .blue, id: "b", range: NSRange(location: 0, length: 5))]
            controller.highlights = incoming
            host.rootView = editor("gamma delta epsilon", documentId: "second")
            window.layoutIfNeeded()
            try #require(controller.textView === tv)
            try #require(tv.string == "gamma delta epsilon")
            #expect(shifts == 1)
            #expect(tv.highlightLayoutTask == nil)
            #expect(controller.highlights == incoming)
            await settleEditor()
            #expect(shifts == 1)

            // They follow the new document from here on.
            tv.textStorage.replaceCharacters(in: NSRange(location: 0, length: 0), with: "x")
            #expect(shifts == 2)
            #expect(controller.highlights.map(\.range) == [NSRange(location: 1, length: 5)])
        }

        /// A visible segment is unavailable until the layout manager receives the
        /// exact range. This makes the one-frame gap reproducible without timing.
        private final class DeferredLayout: NSTextLayoutManager {
            var ensured: [NSRange] = []

            override func ensureLayout(for range: NSTextRange) {
                guard let content = textContentManager else { return }
                ensured.append(NSRange(
                    location: content.offset(from: documentRange.location, to: range.location),
                    length: content.offset(from: range.location, to: range.endLocation),
                ))
            }

            override func enumerateTextSegments(
                in range: NSTextRange,
                type _: NSTextLayoutManager.SegmentType,
                options _: NSTextLayoutManager.SegmentOptions,
                using block: (NSTextRange?, CGRect, CGFloat, NSTextContainer) -> Bool,
            ) {
                guard !ensured.isEmpty, let textContainer else { return }
                _ = block(range, CGRect(x: 5, y: 10, width: 40, height: 20), 15, textContainer)
            }
        }

        @Test func newlyVisibleAnnotationGetsLayoutInTheSamePass() throws {
            let tv = MarkdownUITextView()
            tv.frame = CGRect(x: 0, y: 0, width: 390, height: 300)
            let prefix = String(repeating: "Text above the annotation\n", count: 200)
            tv.text = prefix + "badge"
            tv.layoutIfNeeded()
            let target = prefix.utf16.count ..< tv.textStorage.length
            tv.reconcileAnnotations([MarkdownAnnotation(target, highlight: .yellow) {
                Color.red.frame(width: 10, height: 10)
            }])
            let badge = try #require(tv.subviews.first { String(describing: type(of: $0)).contains("UIHostingView") })
            #expect(badge.isHidden)
            #expect(tv.annotationOverlays.hasDeferredOffscreenEntries)

            let content = NSTextContentStorage()
            content.textStorage = NSTextStorage(string: tv.string)
            let layout = DeferredLayout()
            content.addTextLayoutManager(layout)
            layout.textContainer = NSTextContainer(size: tv.bounds.size)
            defer { withExtendedLifetime(content) {} }
            tv.layoutBridge = LayoutBridge(layout)
            tv.setContentOffset(CGPoint(x: 0, y: tv.contentSize.height - tv.bounds.height), animated: false)
            let offset = tv.contentOffset
            try #require(offset.y > 0)
            tv.repositionAnnotationOverlays(forceAll: false)
            #expect(tv.contentOffset == offset)
            #expect(layout.ensured == [NSRange(location: target.lowerBound, length: target.count)])
            #expect(badge.isHidden == false)
            #expect(badge.frame.width > 0)
            #expect(tv.annotationOverlays.hasDeferredOffscreenEntries == false)
        }

        /// Changes a header cell and presses Return, so the hop has to wait for the table to render again.
        private func returnFromAnEditedCell(in grid: TableGridUIView) throws {
            grid.beginEditing(column: 0, row: 0)
            let field = try #require(grid.field)
            field.text = "edited"
            _ = field.delegate?.textFieldShouldReturn?(field)
        }

        @Test func everyTableGetsAGrid() async throws {
            let h = await makeHarness(doc)
            let grid = try #require(h.grid)
            #expect(grid.info.table.header == ["a", "b"])
            snapshot(h, "ios-grid-initial")
        }

        @Test func editingACellAndReturnRewritesTheMarkdown() async throws {
            let h = await makeHarness(doc)
            try #require(h.grid).beginEditing(column: 1, row: 0)
            await h.spin()
            let field = try #require(h.field)
            #expect(field.text == "b")
            field.text = "B *x*"
            field.sendActions(for: .editingChanged) // as typing would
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
            try #require(h.grid).beginEditing(column: 0, row: 1)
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

        /// The caret never moves, so nothing else would collapse a table the change left raw.
        @Test func appearanceChangeCollapsesRevealedSourceAtOnce() async throws {
            let h = await makeHarness(doc)
            try #require(h.grid).revealSource()
            await settleEditor()
            let tv = try #require(h.textView)
            let start = (doc as NSString).range(of: "| a").location
            try #require(tv.isFirstResponder)
            try #require(tv.session.table.revealed == start)
            try #require(tv.textStorage.attribute(.tableRenderInfo, at: start, effectiveRange: nil) == nil)

            let host = try #require(h.window.rootViewController as? UIHostingController<NativeTextViewWrapper>)
            host.rootView.configuration.appearanceRevision = "dark"
            host.view.layoutIfNeeded()
            #expect(tv.session.table.revealed == nil)
            #expect(tv.textStorage.attribute(.tableRenderInfo, at: start, effectiveRange: nil) != nil)
            await settleEditor()
            #expect(h.grid != nil)
            #expect(tv.string == doc)
        }

        /// A cell's field takes first responder, which ends the text view's editing and the reveal with it.
        @Test(arguments: ["| a", "| c"])
        func tappingAnotherTableCollapsesRevealedSourceAtOnce(header: String) async throws {
            let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            let window = UIWindow(windowScene: scene)
            defer { window.isHidden = true }
            window.rootViewController = UIHostingController(rootView: NativeTextViewWrapper(
                text: .constant(
                    "| a | b |\n|---|---|\n| 1 | 2 |\n\nBetween\n\n| c | d |\n|---|---|\n| 3 | 4 |\n\nOutro",
                ),
            ))
            window.makeKeyAndVisible()
            window.layoutIfNeeded()
            await settleEditor()
            let tv = try #require(Harness.find(MarkdownUITextView.self, in: window))
            let start = (tv.string as NSString).range(of: header).location
            try #require(tv.grids.count == 2)
            try #require(tv.grid(at: start)).revealSource()
            await settleEditor()
            try #require(tv.session.table == TableSessionStage(revealed: start))
            try #require(tv.textStorage.attribute(.tableRenderInfo, at: start, effectiveRange: nil) == nil)

            let other = try #require(tv.grids.first)
            other.beginEditing(column: 0, row: 1)
            #expect(tv.editingCellField === other.field)
            #expect(tv.session.table.revealed == nil)
            #expect(tv.textStorage.attribute(.tableRenderInfo, at: start, effectiveRange: nil) != nil)
            await settleEditor()
            #expect(tv.grids.count == 2)
            #expect(other.editingCell?.row == 1)
        }

        @Test func mountingLeavesTheControllerAloneUntilSwiftUIIsDone() async throws {
            let controller = MarkdownEditorController()
            let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            let window = UIWindow(windowScene: scene)
            defer { window.isHidden = true }
            window.rootViewController = UIHostingController(rootView: NativeTextViewWrapper(
                text: .constant("# Heading"), controller: controller,
            ))
            window.makeKeyAndVisible()
            window.layoutIfNeeded()
            try #require(controller.textView?.string == "# Heading")
            #expect(controller.currentBlockStyle == .body)
            await drainMainQueue()
            await drainMainQueue()
            #expect(controller.currentBlockStyle == .title)
        }

        /// The written table only reaches its rendered height once it is restyled.
        @Test func leavingAnEditedTableKeepsTheCaretOnScreen() async throws {
            let rows = (0 ..< 60).map { "| \($0) | x |" }.joined(separator: "\n")
            let h = await makeHarness("| a | b |\n|---|---|\n\(rows)\n\nOutro")
            let tv = try #require(h.textView)
            try #require(h.grid).beginEditing(column: 0, row: 1)
            await settleEditor()
            let grid = try #require(h.grid)
            let field = try #require(grid.field)
            field.text = "edited"
            // UIKit animates the scroll to the caret, and the test asks where it ends.
            UIView.performWithoutAnimation { grid.leaveTable(below: true, commits: true) }
            await settleEditor()
            #expect(tv.string.contains("| edited |"))
            #expect(tv.isFirstResponder)
            let deadline = ContinuousClock.now + .seconds(2)
            while ContinuousClock.now < deadline {
                tv.layoutIfNeeded()
                let visible = tv.bounds.inset(by: tv.adjustedContentInset).insetBy(dx: 0, dy: -1)
                if let range = tv.selectedTextRange,
                   visible.contains(CGPoint(x: visible.midX, y: tv.caretRect(for: range.start).midY))
                {
                    break
                }
                try? await Task.sleep(for: .milliseconds(20))
            }
            let caret = try #require(tv.selectedTextRange.map { tv.caretRect(for: $0.start) })
            let visible = tv.bounds.inset(by: tv.adjustedContentInset)
            #expect(visible.insetBy(dx: 0, dy: -1).contains(CGPoint(x: visible.midX, y: caret.midY)))
        }

        @Test func endEditingClosesAnOpenCell() async throws {
            let controller = MarkdownEditorController()
            let h = await makeHarness(doc, controller: controller)
            try #require(h.grid).beginEditing(column: 1, row: 0)
            await settleEditor()
            try #require(h.field?.isFirstResponder == true)
            controller.endEditing()
            #expect(h.field == nil)
            #expect(controller.tableCell == nil)
            #expect(!controller.isEditingAnything)
        }

        @Test func cellEditIsOneUndoStep() async throws {
            let h = await makeHarness(doc)
            try #require(h.grid).beginEditing(column: 0, row: 1)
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

        /// Holds each drop until the test finishes it. A cancelled task still gets its markdown, as from
        /// an embedder that ignores cancellation, so only the editor can keep it out of the document.
        @MainActor final class PendingDrops {
            private var drops: [CheckedContinuation<String?, Never>] = []

            var count: Int { drops.count }

            func finish(_ index: Int, with markdown: String) { drops[index].resume(returning: markdown) }

            func receive(_: [DroppedFile]) async -> String? {
                await withCheckedContinuation { drops.append($0) }
            }
        }

        private final class FileDropSession: NSObject, UIDropSession {
            let allowsMoveOperation = false
            let isRestrictedToDraggingApplication = false
            let items: [UIDragItem]
            let localDragSession: any UIDragSession? = nil
            let progress = Progress()
            var progressIndicatorStyle: UIDropSessionProgressIndicatorStyle = .none

            init(items: [UIDragItem]) { self.items = items }

            func canLoadObjects(ofClass _: any NSItemProviderReading.Type) -> Bool { false }
            func hasItemsConforming(toTypeIdentifiers _: [String]) -> Bool { false }
            func loadObjects(
                ofClass _: any NSItemProviderReading.Type,
                completion _: @escaping ([any NSItemProviderReading]) -> Void,
            ) -> Progress { progress }
            func location(in _: UIView) -> CGPoint { .zero }
        }

        private final class FileDropRequest: NSObject, UITextDropRequest {
            let dropPosition: UITextPosition
            let dropSession: any UIDropSession
            let isSameView = false
            let suggestedProposal = UITextDropProposal(operation: .copy)

            init(position: UITextPosition) {
                let provider = NSItemProvider()
                provider.suggestedName = "cat.png"
                provider.registerDataRepresentation(for: .png) { completion in
                    completion(Data([0]), nil)
                    return nil
                }
                dropPosition = position
                dropSession = FileDropSession(items: [UIDragItem(itemProvider: provider)])
            }
        }

        @Test(arguments: [false, true])
        func switchingDocumentsMidDropKeepsTheMarkdownOutOfTheNewDocument(handlerStarted: Bool) async throws {
            let drops = PendingDrops()
            let first = Box("First"), second = Box("Second")
            func editor(_ box: Box, documentId: String) -> NativeTextViewWrapper {
                NativeTextViewWrapper(
                    text: Binding(get: { box.text }, set: { box.text = $0 }),
                    documentId: documentId, onDropFiles: drops.receive,
                )
            }
            let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            let window = UIWindow(windowScene: scene)
            window.frame = CGRect(x: 0, y: 0, width: 390, height: 700)
            let host = UIHostingController(rootView: editor(first, documentId: "first"))
            window.rootViewController = host
            window.makeKeyAndVisible()
            let h = Harness(box: first, window: window)
            await h.spin()
            let tv = try #require(h.textView)
            func drop() {
                tv.textDroppableView(tv, willPerformDrop: FileDropRequest(position: tv.beginningOfDocument))
            }

            drop()
            if handlerStarted {
                await h.spin()
                try #require(drops.count == 1)
            }
            host.rootView = editor(second, documentId: "second")
            window.layoutIfNeeded()
            try #require(tv.string == "Second")
            await h.spin()
            #expect(drops.count == (handlerStarted ? 1 : 0))
            for index in 0 ..< drops.count { drops.finish(index, with: "![](one.png)") }
            await h.spin()
            #expect(tv.string == "Second")
            #expect(first.text == "First")
            #expect(second.text == "Second")

            // The new document takes drops of its own.
            let earlier = drops.count
            drop()
            await h.spin()
            try #require(drops.count == earlier + 1)
            drops.finish(earlier, with: "![](two.png)")
            await h.spin()
            #expect(second.text == "![](two.png)Second")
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
            try #require(h.grid).beginEditing(column: 1, row: 0)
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
            let wordRange = word.location ..< NSMaxRange(word)
            let multiRange = 0 ..< content.utf16.count
            let box = Box(content)
            let binding = Binding(get: { box.text }, set: { box.text = $0 })
            let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            let window = UIWindow(windowScene: scene)
            window.frame = CGRect(x: 0, y: 0, width: 390, height: 700)
            window.rootViewController = UIHostingController(rootView: NativeTextViewWrapper(
                text: binding,
                fontSize: 15,
            ) {
                Annotation(
                    wordRange,
                    id: "trailing",
                    highlight: Color(red: 1, green: 0, blue: 1, opacity: 0.5),
                    alignment: .topTrailing,
                ) {
                    Button("Open") {}
                        .frame(width: 48, height: 24)
                }
                Annotation(multiRange, id: "multi", highlight: .greenHighlighter, alignment: .bottomLeading) {
                    Color.blue.frame(width: 20, height: 12)
                }
            })
            window.makeKeyAndVisible()
            let h = Harness(box: box, window: window)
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
            let multiRect = bridge.highlightBoundingRect(forCharacterRange: NSRange(
                location: 0,
                length: content.utf16.count,
            ))
            .offsetBy(dx: tv.textContainerInset.left, dy: tv.textContainerInset.top)

            let hosted = tv.subviews.filter { String(describing: type(of: $0)).contains("UIHostingView") }
            #expect(hosted.count == 2)
            #expect(hosted.allSatisfy { !$0.isHidden })

            let trailingView = try #require(hosted
                .first { abs($0.frame.width - 48) < 1 && abs($0.frame.height - 24) < 1 })
            #expect(abs(trailingView.frame.maxX - wordRect.maxX) < 2)
            #expect(abs(trailingView.frame.minY - wordRect.minY) < 2)

            let leadingView = try #require(hosted
                .first { abs($0.frame.width - 20) < 1 && abs($0.frame.height - 12) < 1 })
            #expect(abs(leadingView.frame.minX - multiRect.minX) < 2)
            #expect(abs(leadingView.frame.maxY - multiRect.maxY) < 2)

            let presets: [Color] = [
                .blueHighlighter,
                .greenHighlighter,
                .orangeHighlighter,
                .pinkHighlighter,
                .yellowHighlighter,
            ]
            for preset in presets {
                #expect(preset == preset)
                #expect(PlatformColor.mdVerbatim(preset) == PlatformColor.mdVerbatim(preset))
            }

            // Removing annotations clears both highlights and hosted views.
            window.rootViewController = UIHostingController(rootView: NativeTextViewWrapper(
                text: binding,
                fontSize: 15,
            ))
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
            func swiftRange(_ r: NSRange) -> Range<Int> { r.location ..< NSMaxRange(r) }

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
            let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            let window = UIWindow(windowScene: scene)
            window.frame = CGRect(x: 0, y: 0, width: 680, height: 720)
            window.overrideUserInterfaceStyle = .light
            window.rootViewController = UIHostingController(rootView: NativeTextViewWrapper(
                text: binding,
                configuration: config,
                fontSize: 16,
                highlightConfig: HighlightConfig(cornerRadius: 2, padding: 2),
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
                        .overlay(Capsule().strokeBorder(
                            Color(red: 0.24, green: 0.58, blue: 0.98).opacity(0.35),
                            lineWidth: 0.75,
                        ))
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
                Annotation(swiftRange(phraseNS), id: "phrase", highlight: .pinkHighlighter,
                           alignment: .bottomTrailing)
                {
                    Text("Review")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.pink)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2.5)
                        .background(Color(red: 0.98, green: 0.36, blue: 0.60).opacity(0.16), in: Capsule())
                        .overlay(Capsule().strokeBorder(
                            Color(red: 0.98, green: 0.36, blue: 0.60).opacity(0.45),
                            lineWidth: 0.75,
                        ))
                        .fixedSize()
                        .offset(x: 6, y: 15)
                }
                Annotation(swiftRange(highlightOnlyNS), id: "plain", highlight: .orangeHighlighter)
            })
            window.makeKeyAndVisible()
            let h = Harness(box: box, window: window)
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

        private struct TestGlassStyle: MarkdownToolbarStyle {
            func makeBar(content: MarkdownToolbarBarContent) -> some View {
                content
                    .padding(6)
                    .background(.ultraThinMaterial, in: Capsule())
            }

            func makeItem(configuration: MarkdownToolbarItemConfiguration) -> some View {
                configuration.label
                    .frame(minWidth: 36, minHeight: 36)
                    .background(configuration.isActive ? Color.accentColor.opacity(0.2) : .clear, in: Circle())
            }
        }

        private func makeToolbarHarness(
            _ text: String,
            controller: MarkdownEditorController,
            includeExternalHost: Bool = false,
            onSelectionAction: @escaping @MainActor () -> Void = {},
        ) async -> Harness {
            let box = Box(text)
            let binding = Binding(get: { box.text }, set: { box.text = $0 })
            let editor = NativeTextViewWrapper(text: binding, fontSize: 15, controller: controller)
                .toolbar(style: TestGlassStyle()) { editor in
                    DefaultFormatting()
                    Spacer(minLength: 0)
                    if editor.hasSelection {
                        ToolbarButton("Selection Action", id: "selection-action") {
                            onSelectionAction()
                        }
                    }
                    Pinned {
                        Format(.find)
                        Format(.dismissKeyboard)
                    }
                }
            let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first!
            let window = UIWindow(windowScene: scene)
            window.frame = CGRect(x: 0, y: 0, width: 390, height: 700)
            if includeExternalHost {
                window.rootViewController = UIHostingController(rootView: VStack(spacing: 0) {
                    editor
                    MarkdownToolbar(controller: controller)
                })
            } else {
                window.rootViewController = UIHostingController(rootView: editor)
            }
            window.makeKeyAndVisible()
            let h = Harness(box: box, window: window)
            await h.spin(0.5)
            return h
        }

        private func builtInToolbarViews(in window: UIWindow) -> [UIView] {
            guard let container = Harness.find(MarkdownEditorUIContainerView.self, in: window) else { return [] }
            return container.subviews.filter { String(describing: type(of: $0)).contains("UIHostingView") }
        }

        private func builtInToolbarCount(in window: UIWindow) -> Int {
            builtInToolbarViews(in: window).count
        }

        @Test func declarativeToolbarMountsReactsToSelectionAndRunsActions() async throws {
            let controller = MarkdownEditorController()
            var customActionCount = 0
            let h = await makeToolbarHarness("Hello world", controller: controller) {
                customActionCount += 1
            }
            let tv = try #require(h.textView)
            let baselineInset = tv.contentInset.bottom
            let baselineIndicatorInset = tv.verticalScrollIndicatorInsets.bottom
            #expect(builtInToolbarCount(in: h.window) == 0)

            tv.becomeFirstResponder()
            await h.spin()
            h.window.layoutIfNeeded()
            #expect(controller.isEditingAnything)
            let bars = builtInToolbarViews(in: h.window)
            #expect(bars.count == 1)
            let bar = try #require(bars.first)
            #expect(bar.frame.width > 300)
            #expect(abs(bar.frame.width - (h.window.bounds.width - 16)) < 2)
            #expect(tv.contentInset.bottom > baselineInset + 30)
            #expect(tv.verticalScrollIndicatorInsets.bottom > baselineIndicatorInset + 30)

            // With empty selection, conditional item is omitted.
            let context = MarkdownToolbarContext(controller: controller)
            let config = try #require(controller.toolbarConfiguration)
            let emptyItems = config.items(context)
            #expect(!emptyItems.contains {
                if case let .button(spec) = $0.kind { return spec.title == "Selection Action" }
                return false
            })

            // Selecting "world" enables the conditional item and triggers bold/custom actions.
            let worldRange = ("Hello world" as NSString).range(of: "world")
            tv.selectedRange = worldRange
            await h.spin()
            #expect(context.hasSelection)
            let selectionItems = config.items(context)
            let selectionButton = selectionItems.compactMap { item -> MarkdownToolbarItem.ButtonSpec? in
                if case let .button(spec) = item.kind, spec.title == "Selection Action" { return spec }
                return nil
            }.first
            try #require(selectionButton).action()
            #expect(customActionCount == 1)

            MarkdownToolbarFormat.bold.trigger(in: context)
            await h.spin()
            #expect(h.box.text == "Hello **world**")
            #expect(MarkdownToolbarFormat.bold.isActive(in: context))

            tv.resignFirstResponder()
            await h.spin()
            h.window.layoutIfNeeded()
            #expect(builtInToolbarCount(in: h.window) == 0)
            #expect(abs(tv.contentInset.bottom - baselineInset) < 0.5)
            #expect(abs(tv.verticalScrollIndicatorInsets.bottom - baselineIndicatorInset) < 0.5)
        }

        @Test func failedTableFocusAndRemoveOverlaysClearTransitionState() async throws {
            let controller = MarkdownEditorController()
            let h = await makeToolbarHarness(doc, controller: controller)
            let tv = try #require(h.textView)

            try returnFromAnEditedCell(in: #require(h.grid))
            #expect(controller.isEditingAnything)
            #expect(tv.keyboardKeeper.isFirstResponder)
            // Typing above the table before it renders again makes the hop stale.
            tv.mdReplace(NSRange(location: 0, length: 0), with: "!")
            tv.performTableOverlayUpdate()
            #expect(tv.session.table.pending == nil)
            #expect(!tv.keyboardKeeper.isFirstResponder)
            // UIKit hands focus back to the text view once the keeper lets go.
            #expect(controller.isEditingAnything == tv.isFirstResponder)
            #expect(!controller.isEditingTableCell)

            // Removing overlays while a cell is focused clears tableCell and keeps controller.isEditing synced with
            // UIKit focus.
            try #require(h.grid).beginEditing(column: 1, row: 0)
            await h.spin()
            #expect(controller.tableCell != nil)
            #expect(!controller.isEditing)

            tv.removeAllTableOverlays()
            #expect(controller.tableCell == nil)
            #expect(controller.isEditing == tv.isFirstResponder)
            if tv.isFirstResponder {
                tv.resignFirstResponder()
                await h.spin()
            }
            #expect(!controller.isEditingAnything)
        }

        @Test func vanishedSingleTableOverlayClearsTableCellState() async throws {
            let controller = MarkdownEditorController()
            let h = await makeToolbarHarness(doc, controller: controller)
            let tv = try #require(h.textView)

            try #require(h.grid).beginEditing(column: 1, row: 0)
            await h.spin()
            #expect(controller.tableCell != nil)

            // Strip table attributes and run overlay reconciliation so the single edited overlay vanishes.
            let fullRange = NSRange(location: 0, length: tv.textStorage.length)
            tv.textStorage.removeAttribute(.scrollableBlockSourceID, range: fullRange)
            tv.textStorage.removeAttribute(.tableRenderInfo, range: fullRange)
            tv.performTableOverlayUpdate()

            #expect(tv.tableOverlays.isEmpty)
            #expect(controller.tableCell == nil)
            if tv.isFirstResponder {
                tv.resignFirstResponder()
                await h.spin()
            }
            #expect(!controller.isEditingAnything)
        }

        @Test func externalMarkdownToolbarSuppressesBuiltInHost() async throws {
            let controller = MarkdownEditorController()
            let h = await makeToolbarHarness("Hello world", controller: controller, includeExternalHost: true)
            let tv = try #require(h.textView)
            tv.becomeFirstResponder()
            await h.spin()

            #expect(controller.hasExternalToolbarHost)
            #expect(builtInToolbarCount(in: h.window) == 0)
        }

        @Test func externalMarkdownToolbarSwapAndUnmountUpdateHostCounts() async throws {
            let controllerA = MarkdownEditorController()
            let controllerB = MarkdownEditorController()
            controllerA.setToolbarConfiguration(MarkdownToolbarConfiguration(
                items: { _ in [Format(.bold)] },
                style: nil,
            ))
            controllerB.setToolbarConfiguration(MarkdownToolbarConfiguration(
                items: { _ in [Format(.italic)] },
                style: nil,
            ))

            let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            let window = UIWindow(windowScene: scene)
            window.frame = CGRect(x: 0, y: 0, width: 390, height: 120)
            let host = UIHostingController(rootView: AnyView(MarkdownToolbar(controller: controllerA)))
            window.rootViewController = host
            window.makeKeyAndVisible()
            let h = Harness(box: Box(""), window: window)
            await h.spin(0.2)
            #expect(controllerA.externalToolbarHostCount == 1)
            #expect(controllerB.externalToolbarHostCount == 0)

            host.rootView = AnyView(MarkdownToolbar(controller: controllerB))
            await h.spin(0.2)
            #expect(controllerA.externalToolbarHostCount == 0)
            #expect(controllerB.externalToolbarHostCount == 1)

            host.rootView = AnyView(EmptyView())
            await h.spin(0.2)
            #expect(controllerA.externalToolbarHostCount == 0)
            #expect(controllerB.externalToolbarHostCount == 0)
        }

        @Test func hostsToolbarExternallyAndNilStyleWorkCleanly() async throws {
            let controller = MarkdownEditorController()
            controller.hostsToolbarExternally = true
            let box = Box("Nil style test")
            let binding = Binding(get: { box.text }, set: { box.text = $0 })
            let editor = NativeTextViewWrapper(text: binding, fontSize: 15, controller: controller)
                .toolbar(style: nil) { _ in
                    DefaultFormatting()
                }
            let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            let window = UIWindow(windowScene: scene)
            window.frame = CGRect(x: 0, y: 0, width: 390, height: 700)
            window.rootViewController = UIHostingController(rootView: VStack(spacing: 0) {
                editor
                if false {
                    MarkdownToolbar(controller: controller)
                }
            })
            window.makeKeyAndVisible()
            let h = Harness(box: box, window: window)
            await h.spin(0.5)

            let tv = try #require(h.textView)
            tv.becomeFirstResponder()
            await h.spin()
            #expect(controller.toolbarConfiguration != nil)
            #expect(controller.toolbarConfiguration?.style == nil)
            #expect(controller.hasExternalToolbarHost)
            #expect(builtInToolbarCount(in: h.window) == 0)
        }

        @Test func tableCellHopKeepsIsEditingAnythingTrueAndClearsSelection() async throws {
            let controller = MarkdownEditorController()
            let h = await makeToolbarHarness(doc, controller: controller)
            let tv = try #require(h.textView)
            tv.becomeFirstResponder()
            tv.selectedRange = NSRange(location: 0, length: 5)
            await h.spin()
            #expect(controller.selection.length == 5)

            var sawFalseDuringHop = false
            let monitor = Task { @MainActor in
                while !Task.isCancelled {
                    if !controller.isEditingAnything {
                        sawFalseDuringHop = true
                    }
                    await Task.yield()
                }
            }

            try #require(h.grid).beginEditing(column: 1, row: 0)
            await h.spin()
            let field = try #require(h.field)
            #expect(controller.tableCell == MarkdownEditorController.TableCell(row: 0, column: 1))
            #expect(!MarkdownToolbarContext(controller: controller).hasSelection)
            #expect(controller.selection == NSRange(location: 0, length: 0))

            // Commit cell edit that rewrites the table and hops to row 1, col 1.
            field.text = "B updated"
            field.sendActions(for: .editingChanged)
            _ = field.delegate?.textFieldShouldReturn?(field)
            await h.spin()
            monitor.cancel()

            #expect(!sawFalseDuringHop)
            #expect(controller.isEditingAnything)
            #expect(controller.tableCell == MarkdownEditorController.TableCell(row: 1, column: 1))
            #expect(!MarkdownToolbarContext(controller: controller).hasSelection)
        }

        @Test func appearanceChangePreservesDirtyTableEdit() async throws {
            let controller = MarkdownEditorController()
            let box = Box(doc)
            let binding = Binding(get: { box.text }, set: { box.text = $0 })
            let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            let window = UIWindow(windowScene: scene)
            window.frame = CGRect(x: 0, y: 0, width: 390, height: 700)
            let anyHost = UIHostingController(rootView: AnyView(
                NativeTextViewWrapper(text: binding, fontSize: 15, documentId: "doc-1", controller: controller)
                    .toolbar(style: TestGlassStyle()) { _ in DefaultFormatting() },
            ))
            window.rootViewController = anyHost
            window.makeKeyAndVisible()
            let h = Harness(box: box, window: window)
            await h.spin(0.5)

            try #require(h.grid).beginEditing(column: 0, row: 1)
            await h.spin()
            let field = try #require(h.field)
            field.text = "DIRTY"
            field.sendActions(for: .editingChanged)

            var updatedConfig = MarkdownEditorConfiguration()
            updatedConfig.appearanceRevision = "rev-2"
            anyHost.rootView = AnyView(
                NativeTextViewWrapper(
                    text: binding,
                    configuration: updatedConfig,
                    fontSize: 15,
                    documentId: "doc-1",
                    controller: controller,
                )
                .toolbar(style: TestGlassStyle()) { _ in DefaultFormatting() },
            )
            await h.spin(0.4)
            let tv = try #require(h.textView)
            #expect(tv.string.contains("DIRTY"))
            #expect(box.text.contains("DIRTY"))
        }

        @Test func boundTextShrinkTearsDownOutOfBoundsCellCleanly() async throws {
            let largeDoc = "Intro\n\n| a | b | c |\n|---|---|---|\n| 1 | 2 | 3 |\n| 4 | 5 | 6 |\n\nOutro"
            let smallDoc = "Intro\n\n| a | b |\n|---|---|\n| 1 | 2 |\n\nOutro"
            let controller = MarkdownEditorController()
            let box = Box(largeDoc)
            let binding = Binding(get: { box.text }, set: { box.text = $0 })
            let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            let window = UIWindow(windowScene: scene)
            window.frame = CGRect(x: 0, y: 0, width: 390, height: 700)
            let host = UIHostingController(rootView: AnyView(
                NativeTextViewWrapper(text: binding, fontSize: 15, documentId: "doc-1", controller: controller)
                    .toolbar(style: TestGlassStyle()) { _ in DefaultFormatting() },
            ))
            window.rootViewController = host
            window.makeKeyAndVisible()
            let h = Harness(box: box, window: window)
            await h.spin(0.5)

            try #require(h.grid).beginEditing(column: 2, row: 2)
            await h.spin()
            #expect(controller.tableCell == MarkdownEditorController.TableCell(row: 2, column: 2))

            box.text = smallDoc
            host.rootView = AnyView(
                NativeTextViewWrapper(text: binding, fontSize: 15, documentId: "doc-1", controller: controller)
                    .toolbar(style: TestGlassStyle()) { _ in DefaultFormatting() },
            )
            await h.spin(0.4)
            window.layoutIfNeeded()
            #expect(controller.tableCell == nil)
        }

        @Test func controllerSwapWhileEditingTableCellPreservesSession() async throws {
            let controllerA = MarkdownEditorController()
            let controllerB = MarkdownEditorController()
            let box = Box(doc)
            let binding = Binding(get: { box.text }, set: { box.text = $0 })
            let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            let window = UIWindow(windowScene: scene)
            window.frame = CGRect(x: 0, y: 0, width: 390, height: 700)
            let host = UIHostingController(rootView: AnyView(
                NativeTextViewWrapper(text: binding, fontSize: 15, documentId: "doc-1", controller: controllerA)
                    .toolbar(style: TestGlassStyle()) { _ in DefaultFormatting() },
            ))
            window.rootViewController = host
            window.makeKeyAndVisible()
            let h = Harness(box: box, window: window)
            await h.spin(0.5)

            try #require(h.grid).beginEditing(column: 0, row: 1)
            await h.spin()
            #expect(controllerA.tableCell == MarkdownEditorController.TableCell(row: 1, column: 0))

            host.rootView = AnyView(
                NativeTextViewWrapper(text: binding, fontSize: 15, documentId: "doc-1", controller: controllerB)
                    .toolbar(style: TestGlassStyle()) { _ in DefaultFormatting() },
            )
            await h.spin(0.4)
            #expect(controllerA.tableCell == nil)
            #expect(!controllerA.isEditingAnything)
            #expect(controllerB.tableCell == MarkdownEditorController.TableCell(row: 1, column: 0))
            #expect(controllerB.isEditingAnything)
        }

        @Test func endEditingCancelsPendingTableFocus() async throws {
            let controller = MarkdownEditorController()
            let h = await makeToolbarHarness(doc, controller: controller)
            let tv = try #require(h.textView)

            try returnFromAnEditedCell(in: #require(h.grid))
            #expect(tv.session.table.pending != nil)
            controller.endEditing()
            #expect(tv.session.table.pending == nil)
            #expect(!tv.keyboardKeeper.isFirstResponder)

            tv.performTableOverlayUpdate()
            #expect(controller.tableCell == nil)
            #expect(!controller.isEditingAnything)
        }

        @Test func conditionalSelectionBarUpdatesBottomInset() async throws {
            let controller = MarkdownEditorController()
            let box = Box("Hello world")
            let binding = Binding(get: { box.text }, set: { box.text = $0 })
            let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            let window = UIWindow(windowScene: scene)
            window.frame = CGRect(x: 0, y: 0, width: 390, height: 700)
            window.rootViewController = UIHostingController(rootView:
                NativeTextViewWrapper(text: binding, fontSize: 15, controller: controller)
                    .toolbar(style: TestGlassStyle()) { editor in
                        if editor.hasSelection {
                            Format(.bold)
                        }
                    })
            window.makeKeyAndVisible()
            let h = Harness(box: box, window: window)
            await h.spin(0.5)

            let tv = try #require(h.textView)
            let baselineInset = tv.contentInset.bottom
            tv.becomeFirstResponder()
            tv.selectedRange = NSRange(location: 0, length: 0)
            await h.spin()
            window.layoutIfNeeded()
            #expect(abs(tv.contentInset.bottom - baselineInset) < 0.5)

            tv.selectedRange = NSRange(location: 0, length: 5)
            await h.spin()
            window.layoutIfNeeded()
            #expect(tv.contentInset.bottom > baselineInset + 20)

            tv.selectedRange = NSRange(location: 0, length: 0)
            await h.spin()
            window.layoutIfNeeded()
            #expect(abs(tv.contentInset.bottom - baselineInset) < 0.5)
        }

        @Test func overlayUpdateDuringDeferredControllerSwapPreservesSessionRestoration() async throws {
            let controllerA = MarkdownEditorController()
            let controllerB = MarkdownEditorController()
            let h = await makeToolbarHarness(doc, controller: controllerA)
            let tv = try #require(h.textView)

            try #require(h.grid).beginEditing(column: 0, row: 1)
            await h.spin()
            #expect(controllerA.tableCell == MarkdownEditorController.TableCell(row: 1, column: 0))

            controllerA.detachTextView(tv, deferUpdates: true)
            controllerB.attachTextView(tv, deferUpdates: true)
            tv.performTableOverlayUpdate()
            await h.spin(0.2)

            #expect(controllerB.tableCell == MarkdownEditorController.TableCell(row: 1, column: 0))
            #expect(controllerB.isEditingAnything)
        }

        @Test func appearanceChangePublishesOnceAndDocSwitchCancelsPendingPublish() async throws {
            let controller = MarkdownEditorController()
            let box = Box(doc)
            var writes: [String] = []
            let binding = Binding(get: { box.text }, set: { next in
                writes.append(next)
                box.text = next
            })
            let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            let window = UIWindow(windowScene: scene)
            window.frame = CGRect(x: 0, y: 0, width: 390, height: 700)
            let host = UIHostingController(rootView: AnyView(
                NativeTextViewWrapper(text: binding, fontSize: 15, documentId: "doc-1", controller: controller)
                    .toolbar(style: TestGlassStyle()) { _ in DefaultFormatting() },
            ))
            window.rootViewController = host
            window.makeKeyAndVisible()
            let h = Harness(box: box, window: window)
            await h.spin(0.5)

            try #require(h.grid).beginEditing(column: 0, row: 1)
            await h.spin()
            writes.removeAll()
            let field = try #require(h.field)
            field.text = "DIRTY"
            field.sendActions(for: .editingChanged)

            var updatedConfig = MarkdownEditorConfiguration()
            updatedConfig.appearanceRevision = "rev-2"
            host.rootView = AnyView(
                NativeTextViewWrapper(
                    text: binding,
                    configuration: updatedConfig,
                    fontSize: 15,
                    documentId: "doc-1",
                    controller: controller,
                )
                .toolbar(style: TestGlassStyle()) { _ in DefaultFormatting() },
            )
            await h.spin(0.4)
            #expect(writes.count == 1)
            #expect(writes.first?.contains("DIRTY") == true)

            try #require(h.grid).beginEditing(column: 0, row: 1)
            await h.spin()
            writes.removeAll()
            let fieldTwo = try #require(h.field)
            fieldTwo.text = "CANCELLED"
            fieldTwo.sendActions(for: .editingChanged)

            var thirdConfig = MarkdownEditorConfiguration()
            thirdConfig.appearanceRevision = "rev-3"
            host.rootView = AnyView(
                NativeTextViewWrapper(
                    text: binding,
                    configuration: thirdConfig,
                    fontSize: 15,
                    documentId: "doc-1",
                    controller: controller,
                )
                .toolbar(style: TestGlassStyle()) { _ in DefaultFormatting() },
            )
            host.view.setNeedsLayout()
            host.view.layoutIfNeeded()
            let tv = try #require(h.textView)
            #expect(tv.string.contains("CANCELLED"))
            #expect(!box.text.contains("CANCELLED"))

            box.text = "New document"
            host.rootView = AnyView(
                NativeTextViewWrapper(
                    text: binding,
                    configuration: thirdConfig,
                    fontSize: 15,
                    documentId: "doc-2",
                    controller: controller,
                )
                .toolbar(style: TestGlassStyle()) { _ in DefaultFormatting() },
            )
            await h.spin(0.4)
            #expect(tv.string == "New document")
            #expect(writes.filter { $0.contains("CANCELLED") }.isEmpty)
        }

        @Test func deferredPublishDoesNotOverwriteNewerLiveBinding() async throws {
            let controller = MarkdownEditorController()
            let box = Box(doc)
            let binding = Binding(get: { box.text }, set: { box.text = $0 })
            let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            let window = UIWindow(windowScene: scene)
            window.frame = CGRect(x: 0, y: 0, width: 390, height: 700)
            let host = UIHostingController(rootView: AnyView(
                NativeTextViewWrapper(text: binding, fontSize: 15, documentId: "doc-1", controller: controller)
                    .toolbar(style: TestGlassStyle()) { _ in DefaultFormatting() },
            ))
            window.rootViewController = host
            window.makeKeyAndVisible()
            let h = Harness(box: box, window: window)
            await h.spin(0.5)

            try #require(h.grid).beginEditing(column: 0, row: 1)
            await h.spin()
            let field = try #require(h.field)
            field.text = "STALE"
            field.sendActions(for: .editingChanged)

            var updatedConfig = MarkdownEditorConfiguration()
            updatedConfig.appearanceRevision = "rev-2"
            host.rootView = AnyView(
                NativeTextViewWrapper(
                    text: binding,
                    configuration: updatedConfig,
                    fontSize: 15,
                    documentId: "doc-1",
                    controller: controller,
                )
                .toolbar(style: TestGlassStyle()) { _ in DefaultFormatting() },
            )
            host.view.setNeedsLayout()
            host.view.layoutIfNeeded()
            let tv = try #require(h.textView)
            #expect(tv.string.contains("STALE"))
            #expect(!box.text.contains("STALE"))

            box.text = "EXTERNAL"
            await h.spin(0.4)
            #expect(box.text == "EXTERNAL")
        }

        @Test func endEditingDuringDeferredAttachResignsFocusedTableCell() async throws {
            let controllerA = MarkdownEditorController()
            let controllerB = MarkdownEditorController()
            let h = await makeToolbarHarness(doc, controller: controllerA)
            let tv = try #require(h.textView)

            try #require(h.grid).beginEditing(column: 0, row: 1)
            await h.spin()
            let field = try #require(h.field)
            #expect(field.isFirstResponder)

            controllerA.detachTextView(tv, deferUpdates: true)
            controllerB.attachTextView(tv, deferUpdates: true)
            #expect(controllerB.tableCell == nil)

            controllerB.endEditing()
            #expect(!field.isFirstResponder)
            #expect(controllerB.tableCell == nil)
            #expect(!controllerB.isEditingAnything)

            await h.spin(0.2)
            #expect(!field.isFirstResponder)
            #expect(controllerB.tableCell == nil)
            #expect(!controllerB.isEditingAnything)
        }

        @Test func switchingToDistinctBindingPublishesToNewBindingOnly() async throws {
            let controller = MarkdownEditorController()
            let boxA = Box("Document A")
            let boxB = Box(doc)
            let bindingA = Binding(get: { boxA.text }, set: { boxA.text = $0 })
            let bindingB = Binding(get: { boxB.text }, set: { boxB.text = $0 })
            let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            let window = UIWindow(windowScene: scene)
            window.frame = CGRect(x: 0, y: 0, width: 390, height: 700)
            let host = UIHostingController(rootView: AnyView(
                NativeTextViewWrapper(text: bindingA, fontSize: 15, documentId: "doc-a", controller: controller)
                    .toolbar(style: TestGlassStyle()) { _ in DefaultFormatting() },
            ))
            window.rootViewController = host
            window.makeKeyAndVisible()
            let h = Harness(box: boxB, window: window)
            await h.spin(0.4)

            host.rootView = AnyView(
                NativeTextViewWrapper(text: bindingB, fontSize: 15, documentId: "doc-b", controller: controller)
                    .toolbar(style: TestGlassStyle()) { _ in DefaultFormatting() },
            )
            await h.spin(0.4)

            try #require(h.grid).beginEditing(column: 0, row: 1)
            await h.spin()
            let field = try #require(h.field)
            field.text = "DIRTYB"
            field.sendActions(for: .editingChanged)

            var updatedConfig = MarkdownEditorConfiguration()
            updatedConfig.appearanceRevision = "rev-2"
            host.rootView = AnyView(
                NativeTextViewWrapper(
                    text: bindingB,
                    configuration: updatedConfig,
                    fontSize: 15,
                    documentId: "doc-b",
                    controller: controller,
                )
                .toolbar(style: TestGlassStyle()) { _ in DefaultFormatting() },
            )
            await h.spin(0.4)
            #expect(boxB.text.contains("DIRTYB"))
            #expect(boxA.text == "Document A")
        }

        @Test func externalWriteMatchingPendingNativeEditAllowsSubsequentRevert() async throws {
            let controller = MarkdownEditorController()
            let box = Box(doc)
            let binding = Binding(get: { box.text }, set: { box.text = $0 })
            let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            let window = UIWindow(windowScene: scene)
            window.frame = CGRect(x: 0, y: 0, width: 390, height: 700)
            let host = UIHostingController(rootView: AnyView(
                NativeTextViewWrapper(text: binding, fontSize: 15, documentId: "doc-1", controller: controller)
                    .toolbar(style: TestGlassStyle()) { _ in DefaultFormatting() },
            ))
            window.rootViewController = host
            window.makeKeyAndVisible()
            let h = Harness(box: box, window: window)
            await h.spin(0.5)

            try #require(h.grid).beginEditing(column: 0, row: 1)
            await h.spin()
            let field = try #require(h.field)
            field.text = "MATCHING"
            field.sendActions(for: .editingChanged)

            var updatedConfig = MarkdownEditorConfiguration()
            updatedConfig.appearanceRevision = "rev-2"
            host.rootView = AnyView(
                NativeTextViewWrapper(
                    text: binding,
                    configuration: updatedConfig,
                    fontSize: 15,
                    documentId: "doc-1",
                    controller: controller,
                )
                .toolbar(style: TestGlassStyle()) { _ in DefaultFormatting() },
            )
            host.view.setNeedsLayout()
            host.view.layoutIfNeeded()
            let tv = try #require(h.textView)
            let committed = tv.string
            #expect(committed.contains("MATCHING"))
            #expect(box.text == doc)

            box.text = committed
            host.rootView = AnyView(
                NativeTextViewWrapper(
                    text: binding,
                    configuration: updatedConfig,
                    fontSize: 15,
                    documentId: "doc-1",
                    controller: controller,
                )
                .toolbar(style: TestGlassStyle()) { _ in DefaultFormatting() },
            )
            host.view.setNeedsLayout()
            host.view.layoutIfNeeded()
            await h.spin(0.4)

            box.text = doc
            host.rootView = AnyView(
                NativeTextViewWrapper(
                    text: binding,
                    configuration: updatedConfig,
                    fontSize: 15,
                    documentId: "doc-1",
                    controller: controller,
                )
                .toolbar(style: TestGlassStyle()) { _ in DefaultFormatting() },
            )
            await h.spin(0.4)
            #expect(tv.string == doc)
        }

        @Test func documentSwitchClearsUndoHistoryEvenWhenContentsMatch() async throws {
            let controller = MarkdownEditorController()
            let boxA = Box(doc)
            let bindingA = Binding(get: { boxA.text }, set: { boxA.text = $0 })
            let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            let window = UIWindow(windowScene: scene)
            window.frame = CGRect(x: 0, y: 0, width: 390, height: 700)
            let host = UIHostingController(rootView: AnyView(
                NativeTextViewWrapper(text: bindingA, fontSize: 15, documentId: "doc-a", controller: controller)
                    .toolbar(style: TestGlassStyle()) { _ in DefaultFormatting() },
            ))
            window.rootViewController = host
            window.makeKeyAndVisible()
            let h = Harness(box: boxA, window: window)
            await h.spin(0.5)

            try #require(h.grid).beginEditing(column: 0, row: 1)
            await h.spin()
            let field = try #require(h.field)
            field.text = "COMMITTED"
            field.sendActions(for: .editingChanged)

            var updatedConfig = MarkdownEditorConfiguration()
            updatedConfig.appearanceRevision = "rev-2"
            host.rootView = AnyView(
                NativeTextViewWrapper(
                    text: bindingA,
                    configuration: updatedConfig,
                    fontSize: 15,
                    documentId: "doc-a",
                    controller: controller,
                )
                .toolbar(style: TestGlassStyle()) { _ in DefaultFormatting() },
            )
            await h.spin(0.4)
            let tv = try #require(h.textView)
            let committed = boxA.text
            #expect(committed.contains("COMMITTED"))
            #expect(tv.undoManager?.canUndo == true)

            let boxB = Box(committed)
            let bindingB = Binding(get: { boxB.text }, set: { boxB.text = $0 })
            host.rootView = AnyView(
                NativeTextViewWrapper(
                    text: bindingB,
                    configuration: updatedConfig,
                    fontSize: 15,
                    documentId: "doc-b",
                    controller: controller,
                )
                .toolbar(style: TestGlassStyle()) { _ in DefaultFormatting() },
            )
            await h.spin(0.4)
            #expect(tv.undoManager?.canUndo == false)

            tv.undoManager?.undo()
            await h.spin(0.2)
            #expect(tv.string == committed)
            #expect(boxB.text == committed)
        }
    }

    // MARK: - Components

    private struct Callout: MarkdownComponent {
        static let name = "callout"
        var label: String?
    }

    /// Shows as a card that is one big button.
    private struct Card: MarkdownComponent {
        static let name = "card"
    }

    private struct Pill: MarkdownComponent {
        static let name = "pill"
        var height: Double?
        var label: String
    }

    private struct Video: MarkdownComponent {
        static let name = "video"
        let id: String
    }

    /// Waits for UIKit to act on a gesture, which it does whenever its run loop gets there.
    @MainActor
    private final class GestureTurn: NSObject {
        private var acted: CheckedContinuation<Void, Never>?

        func move(_ gesture: UIGestureRecognizer, to state: UIGestureRecognizer.State) async {
            await withCheckedContinuation { continuation in
                acted = continuation
                gesture.addTarget(self, action: #selector(act))
                gesture.state = state
            }
            gesture.removeTarget(self, action: #selector(act))
        }

        @objc private func act() {
            acted?.resume()
            acted = nil
        }
    }

    /// One finger that stays where it is.
    private final class StillTouch: UITouch {
        private let point: CGPoint

        /// `point` is in the window's coordinates.
        init(at point: CGPoint) {
            self.point = point
            super.init()
        }

        override func location(in view: UIView?) -> CGPoint {
            view?.convert(point, from: nil) ?? point
        }
    }

    /// Directives shown as SwiftUI views in the real wrapper.
    @MainActor
    @Suite("Components in the UIKit editor", .serialized)
    struct ComponentUIKitTests {
        @MainActor
        @Observable
        final class Model {
            @ObservationIgnored fileprivate var callout: MarkdownContainerContext<Callout>?
            var calloutHeight: CGFloat = 60
            @ObservationIgnored var cardTaps = 0
            var configuration = MarkdownEditorConfiguration.default
            var documentId = "a"
            /// Identities SwiftUI gave the callouts, which only survive an update in place.
            @ObservationIgnored var identities: [UUID] = []
            var isRegistered = true
            @ObservationIgnored fileprivate var pill: MarkdownComponentContext<Pill>?
            var text: String
            @ObservationIgnored fileprivate var video: MarkdownComponentContext<Video>?

            init(_ text: String) {
                self.text = text
            }
        }

        private struct CalloutView: View {
            let bodyText: String
            @State private var identity = UUID()
            let model: Model
            let update: @MainActor @Sendable (String) -> Void

            var body: some View {
                model.identities.append(identity)
                return VStack(alignment: .leading, spacing: 0) {
                    Color.orange.frame(height: model.calloutHeight)
                    NativeTextViewWrapper(text: Binding(get: { bodyText }, set: update), fontSize: 15)
                }
            }
        }

        private struct CardButton: UIViewRepresentable {
            let model: Model

            func makeUIView(context _: Context) -> UIButton {
                let model = model
                return UIButton(primaryAction: UIAction(title: "Tap") { _ in model.cardTaps += 1 })
            }

            func updateUIView(_: UIButton, context _: Context) {}
        }

        private struct Root: View {
            let controller: MarkdownEditorController
            let model: Model

            var body: some View {
                let isRegistered = model.isRegistered
                NativeTextViewWrapper(
                    text: Bindable(model).text,
                    configuration: model.configuration,
                    fontSize: 15,
                    documentId: model.documentId,
                    controller: controller,
                )
                .components {
                    if isRegistered {
                        Component(Card.self) { _, _ in
                            CardButton(model: model).frame(height: 300)
                        }
                        Component(Pill.self) { pill, context in
                            model.pill = context
                            return Text(pill.label).frame(height: pill.height ?? 12)
                        }
                        Component(Video.self) { video, context in
                            model.video = context
                            return Color.blue.aspectRatio(4, contentMode: .fit).overlay { Text(video.id) }
                        }
                        Component(Callout.self) { callout, body, context in
                            model.callout = context
                            return CalloutView(bodyText: body, model: model) { context.update(callout, body: $0) }
                        }
                    }
                }
            }
        }

        @MainActor
        private struct Mounted {
            let model: Model
            var ns: NSString { tv.string as NSString }
            let tv: MarkdownUITextView
            let window: UIWindow

            func attribute<Value>(_ key: NSAttributedString.Key, at location: Int) -> Value? {
                guard location < tv.textStorage.length else { return nil }
                return tv.textStorage.attribute(key, at: location, effectiveRange: nil) as? Value
            }

            func box(at location: Int) -> any HostedComponentBox? {
                attribute(.componentID, at: location).flatMap { tv.componentOverlays.box($0) }
            }

            /// Draws the paragraph at `location` the way its fragment does on screen.
            func draw(at location: Int) throws {
                let manager = try #require(tv.textLayoutManager)
                let range = try textRange(NSRange(location: location, length: 0))
                manager.ensureLayout(for: range)
                let fragment = try #require(manager.textLayoutFragment(for: range.location))
                _ = UIGraphicsImageRenderer(size: fragment.layoutFragmentFrame.size).image { context in
                    fragment.draw(at: .zero, in: context.cgContext)
                }
            }

            /// Where UIKit puts a caret that is dropped at `point`.
            func drop(at point: CGPoint) throws -> NSRange {
                let position = try #require(tv.closestPosition(to: point))
                return NSRange(location: tv.offset(from: tv.beginningOfDocument, to: position), length: 0)
            }

            func isHidden(_ range: NSRange) -> Bool {
                guard range.location != NSNotFound else { return false }
                return (range.location ..< NSMaxRange(range)).allSatisfy { index in
                    let color: UIColor? = attribute(.foregroundColor, at: index)
                    let font: UIFont? = attribute(.font, at: index)
                    return color == .clear && ((font?.pointSize ?? 15) <= 0.2 || space(at: index) != nil)
                }
            }

            /// Whether the syntax in `range` shows, like the asterisks around a caret in bold text.
            func isMarkerShown(_ range: NSRange) -> Bool {
                (attribute(.font, at: range.location) as UIFont?).map { $0.pointSize > 0.2 } ?? false
            }

            /// Marks `range` where UIKit's spell checker does, on top of the text instead of in it. The checker
            /// itself only runs for a real keyboard.
            func markMisspelled(_ range: NSRange) throws {
                let manager = try #require(tv.textLayoutManager)
                try manager.addRenderingAttribute(.testSpellingMark, value: true, for: textRange(range))
            }

            func range(of string: String) -> NSRange {
                ns.range(of: string)
            }

            func space(at location: Int) -> CGSize? {
                (attribute(.componentAnchor, at: location) as NSValue?)?.cgRectValue.size
            }

            /// Presses Return or, without `text`, Backspace. The keyboard asks the delegate first.
            func press(_ text: String = "") {
                var range = tv.selectedRange
                if text.isEmpty, range.length == 0 { range = NSRange(location: range.location - 1, length: 1) }
                guard tv.delegate?.textView?(tv, shouldChangeTextIn: range, replacementText: text) != false
                else { return }
                if text.isEmpty { tv.deleteBackward() } else { tv.insertText(text) }
            }

            /// What is drawn on top of the text at `location`.
            func renderingAttributes(at location: Int) throws -> [NSAttributedString.Key: Any] {
                let manager = try #require(tv.textLayoutManager)
                let position = try textRange(NSRange(location: location, length: 0)).location
                var found: [NSAttributedString.Key: Any] = [:]
                manager.enumerateRenderingAttributes(from: position, reverse: false) { _, attributes, range in
                    if range.contains(position) { found = attributes }
                    return false
                }
                return found
            }

            /// Runs whatever SwiftUI and the pipe have put off, without waiting on the clock.
            func settle() async {
                for _ in 0 ..< 4 {
                    window.layoutIfNeeded()
                    for _ in 0 ..< 2 {
                        await Task { @MainActor in }.value
                    }
                }
            }

            func textRange(_ range: NSRange) throws -> NSTextRange {
                let manager = try #require(tv.textLayoutManager)
                let start = try #require(manager.location(manager.documentRange.location, offsetBy: range.location))
                return try #require(NSTextRange(location: start, end: manager.location(start, offsetBy: range.length)))
            }
        }

        private func mount(_ text: String) async throws -> Mounted {
            let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            let window = UIWindow(windowScene: scene)
            window.frame = CGRect(x: 0, y: 0, width: 390, height: 700)
            let controller = MarkdownEditorController()
            let model = Model(text)
            window.rootViewController = UIHostingController(rootView: Root(controller: controller, model: model))
            window.makeKeyAndVisible()
            window.layoutIfNeeded()
            let mounted = try Mounted(model: model, tv: #require(controller.textView), window: window)
            await mounted.settle()
            return mounted
        }

        private let sources = ["See :pill[x] here", "::video{id=abc}", ":::callout[A]\nbody\n:::"]

        @Test func everyFormShowsAsItsView() async throws {
            let h = try await mount("Intro\n\n" + sources.joined(separator: "\n\n") + "\n\n::unknown\n\nOutro")
            defer { h.window.isHidden = true }
            let column = h.tv.textContainer.size.width
            for (source, isBlock) in [
                (":pill[x]", false),
                ("::video{id=abc}", true),
                (":::callout[A]\nbody\n:::", true),
            ] {
                let range = h.range(of: source)
                #expect(h.isHidden(range))
                let anchor = source.hasPrefix(":::") ? NSMaxRange(range) - 3 : range.location
                let box = try #require(h.box(at: anchor))
                let view = try #require(box.viewController.view)
                #expect(h.space(at: anchor) == box.size)
                #expect(isBlock ? abs(box.size.width - column) < 1 : box.size.width < 60)
                #expect(view.isHidden == false)
                #expect(view.superview === h.tv)
                #expect(view.frame.size == box.size)
                let segment = try #require(h.tv.layoutBridge?.segment(at: anchor))
                #expect(abs(view.frame.minX - h.tv.textContainerInset.left - segment.rect.minX) < 0.5)
                if isBlock {
                    #expect(abs(segment.rect.height - box.size.height) < 0.5)
                    #expect(abs(view.frame.minY - h.tv.textContainerInset.top - segment.rect.minY) < 0.5)
                }
                // Its touches are not for the text underneath.
                let point = CGPoint(x: view.frame.minX + 4, y: view.frame.midY)
                #expect(h.tv.componentOverlays.containsOverlay(at: point, in: h.tv))
            }
            #expect(!h.isHidden(h.range(of: "::unknown")))
            #expect((h.attribute(.componentID, at: h.range(of: "::unknown").location) as Int?) == nil)
            let video = try #require(h.box(at: h.range(of: "::video").location))
            #expect(video.size.height == (column / 4).rounded(.up))
        }

        @Test func malformedPropsStayAndSayWhy() async throws {
            let h = try await mount("::video{start=1}\n\nOutro")
            defer { h.window.isHidden = true }
            #expect(!h.isHidden(h.range(of: "::video{start=1}")))
            let message: String = try #require(h.attribute(.componentError, at: h.range(of: "}").location))
            #expect(message.contains("“id”"))
        }

        @Test(arguments: ["::video{id=abc}", ":::callout[A]\nbody\n:::"])
        func startEditingOpensTheSourceUntilFocusIsLost(source: String) async throws {
            let h = try await mount("Intro\n\n\(source)\n\nOutro")
            defer { h.window.isHidden = true }
            let range = h.range(of: source)
            let view = try #require(h.box(at: range.location)?.viewController.view)
            if source.hasPrefix(":::") { h.model.callout?.startEditing() } else { h.model.video?.startEditing() }
            #expect(h.tv.isFirstResponder)
            #expect(h.tv.session.component.revealed == range.location)
            #expect(h.tv.selectedRange.length == 0)
            #expect(h.tv.selectedRange.location > range.location && h.tv.selectedRange.location < NSMaxRange(range))
            #expect(!h.isHidden(range))
            #expect(view.isHidden)
            await h.settle()
            #expect(!h.isHidden(range))

            try #require(h.tv.resignFirstResponder())
            #expect(h.tv.session.component.revealed == nil)
            #expect(h.isHidden(range))
            await h.settle()
            #expect(h.box(at: range.location)?.viewController.view === view)
            #expect(view.isHidden == false)

            // The caret is still in there, so coming back opens it again.
            try #require(h.tv.becomeFirstResponder())
            #expect(h.tv.session.component.revealed == range.location)
            #expect(!h.isHidden(range))
            h.tv.selectedRange = NSRange(location: 0, length: 0)
            await h.settle()
            #expect(h.isHidden(range))
            #expect(view.isHidden == false)
        }

        @Test func aTapLeavesTheKeyboardWhereItIs() async throws {
            let h = try await mount("Intro\n\n\(sources[2])\n\nOutro")
            defer { h.window.isHidden = true }
            let range = h.range(of: sources[2])
            let id: Int = try #require(h.attribute(.componentID, at: range.location))
            h.tv.touchedComponent(id)
            #expect(h.tv.selectedRange == NSRange(location: NSMaxRange(range), length: 0))
            #expect(!h.tv.isFirstResponder)
            let view = try #require(h.box(at: range.location)?.viewController.view)
            let nested = try #require(EditorUIKitTests.Harness.find(MarkdownUITextView.self, in: view))
            try #require(nested.becomeFirstResponder())
            h.tv.touchedComponent(id)
            await h.settle()
            #expect(nested.isFirstResponder)
            #expect(h.isHidden(range))
            #expect(view.isHidden == false)
        }

        /// The focus a component takes from a cell above it writes that cell, which moves the component.
        @Test func aCellThatIsWrittenFirstMovesNothingElse() async throws {
            let source = "::video{id=abc}"
            let h = try await mount("| a | b |\n|---|---|\n| 1 | 2 |\n\n\(source)\n\nOutro")
            defer { h.window.isHidden = true }
            let before = h.range(of: source)
            let grid = try #require(h.tv.tableOverlays.values.first?.gridView)
            grid.beginEditing(column: 0, row: 1)
            let field = try #require(grid.field)
            try #require(field.isFirstResponder)
            field.text = "a longer cell"
            h.model.video?.startEditing()
            #expect(h.tv.string.contains("a longer cell"))
            let after = h.range(of: source)
            #expect(after.location > before.location)
            #expect(h.tv.isFirstResponder)
            #expect(h.tv.session.component.revealed == after.location)
            let caret = h.tv.selectedRange
            #expect(caret.length == 0 && NSLocationInRange(caret.location, after))
            #expect(!h.isHidden(after))
            await h.settle()
            #expect(h.tv.selectedRange == caret)
            #expect(!h.isHidden(after))
        }

        /// What a drag must not change on its way: the height of the text, and what shows as a component.
        private struct DragStep: Equatable {
            let height: CGFloat
            let isComponentShown: Bool
            let isSourceHidden: Bool

            @MainActor
            init(_ h: Mounted, source: NSRange, view: UIView) {
                h.window.layoutIfNeeded()
                height = h.tv.contentSize.height
                isComponentShown = !view.isHidden
                isSourceHidden = h.isHidden(source)
            }
        }

        /// Corners of a component, and the text's own margin beside it, which leads to the end of the line.
        private nonisolated static let dropPoints = [
            UnitPoint(x: 0.02, y: 0.02), UnitPoint(x: 0.02, y: 0.98), UnitPoint(x: 0.98, y: 0.02),
            UnitPoint(x: 0.98, y: 0.98), UnitPoint(x: 1.03, y: 0.5),
        ]

        private nonisolated static let tallSources = ["::pill[x]{height=300}", ":::callout[A]\nbody\n:::"]

        /// Mounts a component of about 300 points with the caret in the text `above` it, or else below.
        private func mountTall(
            _ source: String, above: String = "# Intro\n\nAbove\n\n",
        ) async throws -> (Mounted, NSRange, UIView) {
            let h = try await mount("\(above)\(source)\n\nBelow **bold**\n\nOutro")
            h.model.calloutHeight = 300
            await h.settle()
            let range = h.range(of: source)
            let view = try #require(h.box(at: range.location)?.viewController.view)
            try #require(view.frame.height >= 300)
            try #require(h.tv.becomeFirstResponder())
            let start = h.range(of: above.isEmpty ? "Outro" : "Above").location
            h.tv.selectedRange = NSRange(location: start, length: 0)
            await h.settle()
            return (h, range, view)
        }

        /// The component is over its space in the same turn, so that no frame is without it.
        private func expectComponentInPlace(_ h: Mounted, source: NSRange, view: UIView) throws {
            #expect(!view.isHidden)
            #expect(h.isHidden(source))
            let anchor = try #require((source.location ..< NSMaxRange(source)).first { h.space(at: $0) != nil })
            let segment = try #require(h.tv.layoutBridge?.segment(at: anchor))
            #expect(abs(view.frame.minY - h.tv.textContainerInset.top - segment.rect.minY) < 0.5)
        }

        @Test(arguments: tallSources)
        func aDragAcrossAComponentChangesNothing(source: String) async throws {
            let (h, range, view) = try await mountTall(source)
            defer { h.window.isHidden = true }
            let identities = Set(h.model.identities)
            let before = DragStep(h, source: range, view: view)
            h.tv.beginFloatingCursor(at: .zero)
            for location in [
                h.range(of: "Intro").location, range.location, range.location + 3, NSMaxRange(range) - 1,
                NSMaxRange(range), h.range(of: "bold").location,
            ] {
                // The keyboard may begin again without having ended.
                h.tv.beginFloatingCursor(at: .zero)
                h.tv.selectedRange = NSRange(location: location, length: 0)
                await h.settle()
                #expect(DragStep(h, source: range, view: view) == before)
                #expect(h.tv.session.component.revealed == nil)
            }
            h.tv.endFloatingCursor()
            try expectComponentInPlace(h, source: range, view: view)
            #expect(h.tv.session.component.revealed == nil)
            // What the drag held back.
            #expect(h.isMarkerShown(NSRange(location: h.range(of: "bold").location - 2, length: 2)))
            await h.settle()
            #expect(h.box(at: range.location)?.viewController.view === view)
            #expect(Set(h.model.identities) == identities)
        }

        private func point(_ unit: UnitPoint, in frame: CGRect) -> CGPoint {
            CGPoint(x: frame.minX + unit.x * frame.width, y: frame.minY + unit.y * frame.height)
        }

        /// The source is open, once and for all, with the caret among its characters.
        private func expectOpened(_ h: Mounted, before: DragStep, source: NSRange, view: UIView) async {
            let after = DragStep(h, source: source, view: view)
            #expect(!after.isComponentShown && !after.isSourceHidden && after.height < before.height)
            #expect(h.tv.session.component.revealed == source.location)
            let caret = h.tv.selectedRange
            #expect(caret.length == 0 && caret.location > source.location && caret.location < NSMaxRange(source))
            await h.settle()
            #expect(DragStep(h, source: source, view: view) == after)
            #expect(h.tv.selectedRange == caret)
        }

        @Test(arguments: tallSources, dropPoints)
        func aDragOntoAComponentOpensItOnRelease(source: String, unit: UnitPoint) async throws {
            for above in ["# Intro\n\nAbove\n\n", ""] {
                let (h, range, view) = try await mountTall(source, above: above)
                defer { h.window.isHidden = true }
                let before = DragStep(h, source: range, view: view)
                h.tv.beginFloatingCursor(at: .zero)
                h.tv.selectedRange = try h.drop(at: point(unit, in: view.frame))
                await h.settle()
                #expect(DragStep(h, source: range, view: view) == before)
                h.tv.endFloatingCursor()
                await expectOpened(h, before: before, source: range, view: view)
            }
        }

        /// UIKit has a place on either side of a block's hidden source.
        @Test(arguments: tallSources)
        func aCaretDroppedBesideABlockOpensIt(source: String) async throws {
            for (above, isBehind) in [("", false), ("", true), ("Above\n\n", false), ("Above\n\n", true)] {
                let (h, range, view) = try await mountTall(source, above: above)
                defer { h.window.isHidden = true }
                let before = DragStep(h, source: range, view: view)
                let caret = NSRange(location: isBehind ? NSMaxRange(range) : range.location, length: 0)
                h.tv.beginFloatingCursor(at: .zero)
                h.tv.selectedRange = caret
                h.tv.endFloatingCursor()
                await expectOpened(h, before: before, source: range, view: view)

                // Only a drag does.
                h.tv.selectedRange = NSRange(location: h.range(of: "Outro").location, length: 0)
                h.tv.selectedRange = NSRange(location: NSMaxRange(range), length: 0)
                h.tv.beginFloatingCursor(at: .zero)
                h.tv.endFloatingCursor()
                await h.settle()
                #expect(DragStep(h, source: range, view: view) == before)
            }
        }

        /// Text goes right beside a component inside a line.
        @Test func aCaretDroppedBesideAPillStaysThere() async throws {
            let h = try await mount("See :pill[x] here")
            defer { h.window.isHidden = true }
            let range = h.range(of: ":pill[x]")
            try #require(h.tv.becomeFirstResponder())
            for location in [range.location, NSMaxRange(range)] {
                h.tv.beginFloatingCursor(at: .zero)
                h.tv.selectedRange = NSRange(location: location, length: 0)
                h.tv.endFloatingCursor()
                await h.settle()
                #expect(h.tv.selectedRange == NSRange(location: location, length: 0))
                #expect(h.isHidden(range))
            }
        }

        /// A component can take another size at any time, which restyles text around a caret that is elsewhere.
        @Test func aComponentThatResizesDuringADragOpensAndClosesNothing() async throws {
            let h = try await mount("::pill[x]{height=300}\n\n:::callout[A]\nbody\n:::\n\nOutro")
            defer { h.window.isHidden = true }
            let open = h.range(of: "::pill[x]{height=300}"), resized = h.range(of: ":::callout[A]\nbody\n:::")
            let pill = try #require(h.box(at: open.location)?.viewController.view)
            let callout = try #require(h.box(at: resized.location)?.viewController.view)
            try #require(h.tv.becomeFirstResponder())
            h.tv.selectedRange = NSRange(location: open.location + 3, length: 0)
            await h.settle()
            try #require(!h.isHidden(open) && pill.isHidden)
            h.tv.beginFloatingCursor(at: .zero)
            for location in [resized.location + 3, h.range(of: "Outro").location] {
                h.tv.selectedRange = NSRange(location: location, length: 0)
                let height = callout.frame.height
                h.model.calloutHeight += 80
                await h.settle()
                #expect(callout.frame.height == height + 80)
                #expect(!callout.isHidden && h.isHidden(resized))
                #expect(pill.isHidden && !h.isHidden(open))
                #expect(h.tv.session.component.revealed == open.location)
            }
            h.tv.endFloatingCursor()
            #expect(h.tv.session.component.revealed == nil)
            try expectComponentInPlace(h, source: open, view: pill)
            try expectComponentInPlace(h, source: resized, view: callout)
        }

        @Test(arguments: [(0, "Above"), (2, "Below")])
        func aDragIntoATableEntersItFromTheSideItCameFrom(row: Int, start: String) async throws {
            let table = "| a | b |\n|---|---|\n| 1 | 2 |\n| 3 | 4 |"
            let h = try await mount("Above\n\n\(table)\n\nBelow")
            defer { h.window.isHidden = true }
            let range = h.range(of: table)
            let grid = try #require(h.tv.tableOverlays.values.first?.gridView)
            try #require(h.tv.becomeFirstResponder())
            h.tv.selectedRange = NSRange(location: h.range(of: start).location, length: 0)
            await h.settle()
            h.tv.beginFloatingCursor(at: .zero)
            for location in [NSMaxRange(range), range.location + 12, range.location + 4] {
                h.tv.selectedRange = NSRange(location: location, length: 0)
                await h.settle()
                #expect(grid.editingCell == nil)
            }
            h.tv.endFloatingCursor()
            await h.settle()
            #expect(grid.editingCell?.row == row)
            #expect(grid.field?.isFirstResponder == true)
        }

        @Test(arguments: tallSources)
        func aDragOutOfOpenSourceClosesItOnRelease(source: String) async throws {
            let (h, range, view) = try await mountTall(source)
            defer { h.window.isHidden = true }
            h.tv.selectedRange = NSRange(location: range.location + 3, length: 0)
            await h.settle()
            let before = DragStep(h, source: range, view: view)
            try #require(!before.isComponentShown && !before.isSourceHidden)
            h.tv.beginFloatingCursor(at: .zero)
            for location in [range.location + 5, NSMaxRange(range) + 1, h.range(of: "Outro").location] {
                h.tv.selectedRange = NSRange(location: location, length: 0)
                await h.settle()
                #expect(DragStep(h, source: range, view: view) == before)
                #expect(h.tv.session.component.revealed == range.location)
            }
            h.tv.endFloatingCursor()
            try expectComponentInPlace(h, source: range, view: view)
            #expect(h.tv.session.component.revealed == nil)
            let after = DragStep(h, source: range, view: view)
            await h.settle()
            #expect(DragStep(h, source: range, view: view) == after)
        }

        private func loupe(of tv: UITextView) throws -> UIGestureRecognizer {
            try #require(tv.gestureRecognizers?.first {
                $0.delegate is UITextInteraction && $0 is UILongPressGestureRecognizer
            })
        }

        /// UIKit's own loupe gesture puts the caret under the finger, which without a touch is in the middle of
        /// the view, and so on the component.
        @Test(.timeLimit(.minutes(1)), arguments: [UIGestureRecognizer.State.ended, .cancelled], tallSources)
        func aFingerDragsTheCaretLikeTheKeyboard(end: UIGestureRecognizer.State, source: String) async throws {
            let (h, range, view) = try await mountTall(source)
            defer { h.window.isHidden = true }
            let loupe = try loupe(of: h.tv)
            let before = DragStep(h, source: range, view: view)
            await GestureTurn().move(loupe, to: .began)
            await h.settle()
            try #require(view.frame.contains(loupe.location(in: h.tv)))
            for start in ["Intro", "Outro"] {
                h.tv.selectedRange = NSRange(location: h.range(of: start).location, length: 0)
                await GestureTurn().move(loupe, to: .changed)
                await h.settle()
                let caret = h.tv.selectedRange
                #expect(caret.length == 0 && caret.location >= range.location && caret.location <= NSMaxRange(range))
                #expect(h.tv.isCaretDragged)
                #expect(DragStep(h, source: range, view: view) == before)
            }
            await GestureTurn().move(loupe, to: end)
            await h.settle()
            #expect(!h.tv.isCaretDragged)
            await expectOpened(h, before: before, source: range, view: view)
        }

        /// UIKit doesn't end the drag then, and the next caret is no part of it.
        @Test func aDragEndsWithTheFocus() async throws {
            let (h, range, _) = try await mountTall(Self.tallSources[0])
            defer { h.window.isHidden = true }
            h.tv.beginFloatingCursor(at: .zero)
            try #require(h.tv.resignFirstResponder())
            try #require(h.tv.becomeFirstResponder())
            h.tv.selectedRange = NSRange(location: range.location + 3, length: 0)
            #expect(h.tv.session.component.revealed == range.location)
        }

        /// How a drag can be left without an end.
        enum Drag: CaseIterable {
            case cancelledFinger
            case finger
            case keyboard
        }

        /// The next document has the same text view, and nobody is dragging in it.
        @Test(.timeLimit(.minutes(1)), arguments: Drag.allCases, [false, true])
        func aDragEndsWithItsDocument(drag: Drag, isSwitch: Bool) async throws {
            let (h, range, _) = try await mountTall(Self.tallSources[0])
            defer { h.window.isHidden = true }
            let loupe = try loupe(of: h.tv)
            if drag == .keyboard {
                h.tv.beginFloatingCursor(at: .zero)
            } else {
                await GestureTurn().move(loupe, to: .began)
            }
            h.tv.selectedRange = NSRange(location: range.location + 3, length: 0)
            #expect(h.tv.isCaretDragged)
            #expect(h.tv.session.component.revealed == nil)
            if drag == .cancelledFinger { await GestureTurn().move(loupe, to: .cancelled) }
            if isSwitch { h.model.documentId = "b" }
            h.model.text = "New\n\n\(Self.tallSources[0])\n\nOutro"
            await h.settle()
            try #require(h.tv.string == h.model.text)
            #expect(!h.tv.isCaretDragged && !h.tv.isCursorFloating && !h.tv.followCaretDrag())
            #expect(h.tv.session.component.revealed == nil)
            // The end UIKit may still report is that of the old drag.
            h.tv.endFloatingCursor()
            #expect(h.tv.selectedRange == NSRange(location: 0, length: 0))
            try #require(h.tv.isFirstResponder)
            h.tv.selectedRange = NSRange(location: h.range(of: Self.tallSources[0]).location + 3, length: 0)
            #expect(h.tv.session.component.revealed == h.range(of: Self.tallSources[0]).location)
        }

        @Test func aDragEndsWithItsEditor() async throws {
            let (h, range, _) = try await mountTall(Self.tallSources[0])
            defer { h.window.isHidden = true }
            h.tv.beginFloatingCursor(at: .zero)
            h.tv.selectedRange = NSRange(location: range.location + 3, length: 0)
            let coordinator = try #require(h.tv.markdownCoordinator)
            try #require(h.tv.isCaretDragged && h.tv.isCursorFloating && coordinator.runtime.heldCaret != nil)
            #expect(h.tv.session.component.revealed == nil)
            let container = try #require(h.tv.superview as? MarkdownEditorUIContainerView)
            NativeTextViewWrapper.dismantleUIView(container, coordinator: coordinator)
            #expect(!h.tv.isCaretDragged && !h.tv.isCursorFloating)
            #expect(coordinator.runtime.heldCaret == nil)
            // The next caret is no part of the drag, so it opens what it lands in.
            h.tv.selectedRange = NSRange(location: range.location + 4, length: 0)
            #expect(coordinator.runtime.heldCaret == nil)
            #expect(h.tv.session.component.revealed == range.location)
        }

        /// A width, an appearance or a font can change at any time, which styles the whole text anew.
        @Test func aRebuildDuringADragKeepsTheStyling() async throws {
            let h = try await mount("**start** here\n\n**passed** there\n\n- item\n\n- [ ] task\n\n---\n\nOutro")
            defer { h.window.isHidden = true }
            try #require(h.tv.becomeFirstResponder())
            h.tv.selectedRange = NSRange(location: h.range(of: "start").location, length: 0)
            await h.settle()
            let before = NSAttributedString(attributedString: h.tv.textStorage)
            let passed = NSRange(location: h.range(of: "passed").location - 2, length: 2)
            let start = NSRange(location: 0, length: 2)
            try #require(h.isMarkerShown(start) && !h.isMarkerShown(passed))
            h.tv.beginFloatingCursor(at: .zero)
            for location in ["passed", "- item", "- [ ] task", "---"].map({ h.range(of: $0).location }) {
                h.tv.selectedRange = NSRange(location: location, length: 0)
                h.tv.textStorage.addAttribute(
                    .testSpellingMark, value: true, range: NSRange(location: 0, length: h.tv.textStorage.length),
                )
                h.window.overrideUserInterfaceStyle = h.tv.traitCollection.userInterfaceStyle == .dark ? .light : .dark
                await h.settle()
                // Without the mark, so it has been rebuilt.
                #expect(h.tv.textStorage.isEqual(to: before))
                h.tv.markdownCoordinator?.restyleParagraphs(
                    [NSRange(location: 0, length: h.tv.textStorage.length)], in: h.tv,
                )
                #expect(h.tv.textStorage.isEqual(to: before))
            }
            h.tv.selectedRange = NSRange(location: passed.location + 3, length: 0)
            h.tv.endFloatingCursor()
            #expect(h.isMarkerShown(passed) && !h.isMarkerShown(start))
        }

        /// Nothing keeps an app from taking more off a line than there is.
        @Test(arguments: [CGFloat(-1000), -20, -5])
        func negativeExtraSpacingLeavesTheCaretItsHeight(spacing: CGFloat) async throws {
            let (h, range, _) = try await mountTall(Self.tallSources[0])
            defer { h.window.isHidden = true }
            h.model.configuration.paragraph.lineHeightExtraSpacing = spacing
            h.model.configuration.appearanceRevision = "spaced"
            await h.settle()
            try #require(h.tv.configuration.paragraph.lineHeightExtraSpacing == spacing)
            func caret(at location: Int) throws -> CGRect {
                try h.tv.caretRect(for: #require(h.tv.position(from: h.tv.beginningOfDocument, offset: location)))
            }
            let line = try caret(at: h.range(of: "Above").location)
            for location in [range.location, NSMaxRange(range)] {
                // `CGRect.height` hides a negative one.
                let height = try caret(at: location).size.height
                #expect(height > 0)
                #expect(abs(height - line.size.height) < 1.5)
            }
        }

        @Test(arguments: tallSources)
        func theCaretBesideAComponentIsAsTallAsALine(source: String) async throws {
            let (h, range, view) = try await mountTall(source)
            defer { h.window.isHidden = true }
            func caret(at location: Int) throws -> CGRect {
                try h.tv.caretRect(for: #require(h.tv.position(from: h.tv.beginningOfDocument, offset: location)))
            }
            let line = try caret(at: h.range(of: "Above").location)
            let behind = try caret(at: NSMaxRange(range))
            #expect(abs(behind.height - line.height) < 0.5)
            #expect(abs(behind.maxY - view.frame.maxY) < 2)
            let front = try caret(at: range.location)
            #expect(front.height < line.height + 0.5)
            #expect(abs(front.minY - view.frame.minY) < line.height)
        }

        /// The line of a component can be shorter than the component until it has been laid out.
        @Test func aShortCaretStaysInItsLine() async throws {
            let (h, _, _) = try await mountTall(Self.tallSources[0])
            defer { h.window.isHidden = true }
            let above = h.range(of: "Above")
            let position = try #require(h.tv.position(from: h.tv.beginningOfDocument, offset: NSMaxRange(above)))
            let line = h.tv.caretRect(for: position)
            h.tv.markdownCoordinator?.withStorageMutation {
                h.tv.textStorage.addAttribute(
                    .componentAnchor, value: NSValue(cgRect: CGRect(x: 0, y: 0, width: 10, height: 300)), range: above,
                )
            }
            let caret = h.tv.caretRect(for: position)
            #expect(caret.size.height > 0 && caret.size.height <= line.size.height)
            #expect(abs(caret.maxY - line.maxY) < 0.5)
        }

        /// UIKit can ask for a position that is older than the text, or for the one place in no text at all.
        @Test func theCaretHasAPlaceAtTheEdgesOfTheText() async throws {
            let (h, _, _) = try await mountTall(Self.tallSources[0])
            defer { h.window.isHidden = true }
            let stale = h.tv.endOfDocument
            #expect(h.tv.caretRect(for: h.tv.beginningOfDocument).height > 0)
            #expect(h.tv.caretRect(for: stale).height > 0)
            h.tv.markdownCoordinator?.withStorageMutation {
                h.tv.textStorage.replaceCharacters(in: NSRange(location: 0, length: h.tv.textStorage.length), with: "")
            }
            try #require(!h.tv.componentOverlays.isEmpty)
            for position in [stale, h.tv.beginningOfDocument, h.tv.endOfDocument] {
                #expect(h.tv.caretRect(for: position).size.height >= 0)
            }
        }

        /// The whole way of a finger, from what it hits to the action of a button.
        @Test func aTapOnAButtonActsAndLeavesItsCardOnShow() async throws {
            let (h, range, view) = try await mountTall("::card")
            defer { h.window.isHidden = true }
            let before = DragStep(h, source: range, view: view)
            let button = try #require(EditorUIKitTests.Harness.find(UIButton.self, in: view))
            for taps in 1 ... 3 {
                // The third one comes after the caret has been dragged elsewhere.
                if taps == 3 {
                    h.tv.beginFloatingCursor(at: .zero)
                    h.tv.selectedRange = NSRange(location: h.range(of: "Outro").location, length: 0)
                    h.tv.endFloatingCursor()
                    await h.settle()
                }
                let point = button.convert(CGPoint(x: button.bounds.midX, y: button.bounds.maxY - 20), to: nil)
                try #require(h.window.hitTest(point, with: nil) === button)
                let touch = StillTouch(at: point), event = UIEvent()
                // Those between the button and the text, which come before the button itself.
                let recognizers = sequence(first: button as UIView, next: \.superview).prefix { $0 !== h.tv }
                    .flatMap { $0.gestureRecognizers ?? [] }
                for recognizer in recognizers { recognizer.touchesBegan([touch], with: event) }
                #expect(DragStep(h, source: range, view: view) == before)
                for recognizer in recognizers { recognizer.touchesEnded([touch], with: event) }
                // The card is still under the finger, so UIKit lets the button act.
                try #require(h.window.hitTest(point, with: nil) === button)
                button.sendActions(for: .touchUpInside)
                #expect(h.model.cardTaps == taps)
                #expect(h.tv.selectedRange == NSRange(location: NSMaxRange(range), length: 0))
                #expect(DragStep(h, source: range, view: view) == before)
                await h.settle()
                #expect(DragStep(h, source: range, view: view) == before)
                #expect(h.tv.session.component.revealed == nil)
            }
        }

        /// Swift says that both labels are equal, but only one of them has two UTF-16 units.
        @Test func aLabelIsAsLongAsItIsWritten() async throws {
            for label in ["e\u{301}", "\u{E9}", "e\u{301}"] {
                let source = ":pill[\(label)]"
                let h = try await mount(source)
                defer { h.window.isHidden = true }
                try #require(h.ns.length == source.utf16.count)
                #expect(h.isHidden(NSRange(location: 0, length: h.ns.length)))
            }
        }

        @Test func openOrInvalidSourceIgnoresItsComponent() async throws {
            let h = try await mount("Intro\n\n::pill[b]{height=20}\n\nOutro")
            defer { h.window.isHidden = true }
            let pill = try #require(h.model.pill)
            pill.startEditing()
            h.tv.selectedRange = NSRange(location: h.range(of: "}").location, length: 0)
            h.press("x")
            pill.update(Pill(label: "new"))
            await h.settle()
            pill.update(Pill(label: "new"))
            #expect(h.tv.string == "Intro\n\n::pill[b]{height=20x}\n\nOutro")
            h.tv.selectedRange = NSRange(location: 0, length: 0)
            await h.settle()
            #expect(h.tv.session.component.revealed == nil)
            try #require(h.attribute(.componentError, at: h.range(of: "}").location) as String? != nil)
            pill.update(Pill(label: "new"))
            #expect(h.tv.string == "Intro\n\n::pill[b]{height=20x}\n\nOutro")
        }

        @Test func typingBetweenTwoBlocksLeavesBothAlone() async throws {
            let h = try await mount("::video{id=a}\n::video{id=b}")
            defer { h.window.isHidden = true }
            try #require(h.tv.becomeFirstResponder())
            h.tv.selectedRange = NSRange(location: NSMaxRange(h.range(of: "::video{id=a}")), length: 0)
            h.press("x")
            #expect(h.tv.string == "::video{id=a}\nx\n::video{id=b}")
            await h.settle()
            #expect(h.isHidden(h.range(of: "::video{id=a}")))
            #expect(h.isHidden(h.range(of: "::video{id=b}")))
        }

        @Test func keysStepInSelectAndDelete() async throws {
            let text = "Intro\n\n::video{id=abc}\n\nOutro"
            let h = try await mount(text)
            defer { h.window.isHidden = true }
            let range = h.range(of: "::video{id=abc}")
            try #require(h.tv.becomeFirstResponder())
            let behind = NSRange(location: NSMaxRange(range), length: 0)
            h.tv.selectedRange = behind
            #expect(h.isHidden(range))
            let keys = try #require(h.tv.keyCommands).filter(\.wantsPriorityOverSystemBehavior)
            #expect(Set(keys.compactMap(\.input)) == [UIKeyCommand.inputLeftArrow, UIKeyCommand.inputUpArrow])
            let left = try #require(keys.first { $0.input == UIKeyCommand.inputLeftArrow })
            _ = h.tv.perform(left.action, with: left)
            #expect(h.tv.selectedRange == NSRange(location: NSMaxRange(range) - 1, length: 0))
            #expect(!h.isHidden(range))
            #expect(h.tv.keyCommands?.contains(where: \.wantsPriorityOverSystemBehavior) != true)

            h.tv.selectedRange = NSRange(location: 0, length: 0)
            h.tv.selectedRange = behind
            h.press()
            #expect(h.tv.string == text)
            #expect(h.tv.selectedRange == range)
            h.press("\n")
            #expect(h.tv.string == text)
            #expect(!h.isHidden(range))
            h.tv.selectedRange = NSRange(location: 0, length: 0)
            h.tv.selectedRange = behind
            h.press("x")
            #expect(h.tv.string == "Intro\n\n::video{id=abc}\nx\nOutro")
            h.press()
            h.tv.selectedRange = behind
            h.press()
            h.press()
            // UIKit takes a blank line along with a whole paragraph.
            #expect(h.tv.string.split(separator: "\n") == ["Intro", "Outro"])
            await h.settle()
            #expect(h.model.text == h.tv.string)
            #expect(h.tv.componentOverlays.isEmpty)
        }

        @Test func updatesRewriteTheDirective() async throws {
            let h = try await mount("Intro :pill[a]{gone=1} on\n\n:::callout[A]{gone=1}\nold\n:::\n\nOutro")
            defer { h.window.isHidden = true }
            let pill = try #require(h.box(at: h.range(of: ":pill").location))
            h.model.pill?.update(Pill(height: 40, label: "b"))
            #expect(h.tv.string.hasPrefix("Intro :pill[b]{height=40.0} on\n"))
            // Not yet: a button's action runs while SwiftUI still hands out the old text.
            #expect(h.model.text.hasPrefix("Intro :pill[a]{gone=1} on\n"))
            await h.settle()
            #expect(h.model.text == h.tv.string)
            #expect(h.box(at: h.range(of: ":pill").location) === pill)
            #expect(pill.viewController.view.frame.height == 40)

            let callout = try #require(h.box(at: h.range(of: ":::callout").location))
            let before = h.tv.string
            h.model.callout?.update(Callout(), body: "new\n:::")
            #expect(h.tv.string == "Intro :pill[b]{height=40.0} on\n\n::::callout\nnew\n:::\n::::\n\nOutro")
            await h.settle()
            #expect(h.model.text == h.tv.string)
            let written = h.range(of: "::::callout\nnew\n:::\n::::")
            #expect(h.isHidden(written))
            #expect(h.box(at: written.location) === callout)
            h.tv.undoManager?.undo()
            #expect(h.tv.string == before)
            #expect(h.isHidden(h.range(of: ":::callout[A]{gone=1}\nold\n:::")))
            await h.settle()
            #expect(h.box(at: h.range(of: ":::callout").location)?.viewController.view.isHidden == false)
            #expect(h.model.text == before)
        }

        /// The caret stays with its text, on either side of what a component rewrites.
        @Test(arguments: [false, true], ["a", "longer"])
        func updatesLeaveTheCaretWithItsText(isFocused: Bool, label: String) async throws {
            let text = "Intro\n\n::pill[b]\n\nOutro"
            for location in [3, NSMaxRange((text as NSString).range(of: "::pill[b]")), text.utf16.count - 2] {
                let h = try await mount(text)
                defer { h.window.isHidden = true }
                if isFocused { try #require(h.tv.becomeFirstResponder()) }
                h.tv.selectedRange = NSRange(location: location, length: 0)
                h.model.pill?.update(Pill(label: label))
                let expected = location == 3 ? 3 : location + label.count - 1
                #expect(h.tv.selectedRange == NSRange(location: expected, length: 0))
                await h.settle()
                #expect(h.tv.string == "Intro\n\n::pill[\(label)]\n\nOutro")
                #expect(h.tv.selectedRange == NSRange(location: expected, length: 0))
            }
        }

        /// Keeps the text the way most apps do, and shows where the caret is.
        private struct StatefulRoot: View {
            let controller: MarkdownEditorController
            let model: Model
            @State var text: String

            var body: some View {
                VStack {
                    Text("\(controller.selection.location)")
                    NativeTextViewWrapper(text: $text, fontSize: 15, controller: controller).components {
                        Component(Pill.self) { pill, context in
                            model.pill = context
                            return Text(pill.label)
                        }
                    }
                }
            }
        }

        /// SwiftUI still hands out the old text for a moment after a component has written a new one.
        @Test func anUpdateFromASwiftUIActionIsNoNewDocument() async throws {
            let h = try await mount("")
            defer { h.window.isHidden = true }
            let controller = MarkdownEditorController()
            h.window.rootViewController = UIHostingController(
                rootView: StatefulRoot(controller: controller, model: h.model, text: "Intro\n\n::pill[b]\n\nOutro"),
            )
            h.window.layoutIfNeeded()
            await h.settle()
            let tv = try #require(controller.textView)
            try #require(tv.becomeFirstResponder())
            @MainActor final class Edits { var ranges: [NSRange] = [] }
            let edits = Edits()
            let observer = NotificationCenter.default.addObserver(
                forName: NSTextStorage.didProcessEditingNotification, object: tv.textStorage, queue: nil,
            ) { _ in
                MainActor.assumeIsolated {
                    if tv.textStorage.editedMask
                        .contains(.editedCharacters) { edits.ranges.append(tv.textStorage.editedRange) }
                }
            }
            defer { NotificationCenter.default.removeObserver(observer) }
            let id = try #require(tv.textStorage.attribute(.componentID, at: 7, effectiveRange: nil) as? Int)
            let pill = try #require(h.model.pill)
            // As a tap does, whose caret SwiftUI has yet to show when the component acts.
            tv.touchedComponent(id)
            // In a transaction of its own, so SwiftUI shows that caret with the old text first.
            withAnimation { pill.update(Pill(label: "c")) }
            await h.settle()
            #expect(tv.string == "Intro\n\n::pill[c]\n\nOutro")
            #expect(tv.selectedRange == NSRange(location: 16, length: 0))
            #expect(edits.ranges.count == 1)
        }

        @Test func anEditorInAContainerWritesItsBodyAndGrows() async throws {
            let h = try await mount("Intro\n\n:::callout[A]\nbody\n:::\n\nOutro")
            defer { h.window.isHidden = true }
            let source = h.range(of: ":::callout").location
            let box = try #require(h.box(at: source))
            let nested = try #require(EditorUIKitTests.Harness.find(
                MarkdownUITextView.self,
                in: box.viewController.view,
            ))
            #expect(nested.string == "body")
            let height = box.size.height
            try #require(nested.becomeFirstResponder())
            nested.selectedRange = NSRange(location: 4, length: 0)
            for (typed, body) in [(" **a**", "body **a**"), ("\nb\nc", "body **a**\nb\nc")] {
                nested.insertText(typed)
                await h.settle()
                #expect(h.tv.string == "Intro\n\n:::callout[A]\n\(body)\n:::\n\nOutro")
                #expect(h.model.text == h.tv.string)
                #expect(nested.isFirstResponder)
                #expect(nested.string == body)
                #expect(nested.selectedRange == NSRange(location: body.utf16.count, length: 0))
            }
            #expect(EditorUIKitTests.Harness.find(MarkdownUITextView.self, in: box.viewController.view) === nested)
            #expect(h.box(at: source) === box)
            #expect(Set(h.model.identities).count == 1)
            #expect(box.size.height > height + 20)
            #expect(h.space(at: h.ns.range(of: ":::", options: .backwards).location) == box.size)
            #expect(box.viewController.view.frame.size == box.size)
        }

        @Test func viewsGrowWithTheirContentAndTheColumn() async throws {
            let h = try await mount("Intro\n\n:::callout[A]\nbody\n:::\n\n::video{id=a}\n\nOutro")
            defer { h.window.isHidden = true }
            let anchor = h.ns.range(of: ":::\n\n").location
            let callout = try #require(h.box(at: anchor)),
                video = try #require(h.box(at: h.range(of: "::video").location))
            let height = callout.size.height, top = video.viewController.view.frame.minY
            h.model.calloutHeight += 80
            await h.settle()
            #expect(h.space(at: anchor)?.height == height + 80)
            #expect(callout.viewController.view.frame.height == height + 80)
            #expect(abs(video.viewController.view.frame.minY - top - 80) < 1)
            h.window.frame.size.width = 600
            await h.settle()
            let column = h.tv.textContainer.size.width
            #expect(column > 500)
            #expect(video.size == CGSize(width: column, height: (column / 4).rounded(.up)))
            #expect(video.viewController.view.frame.size == video.size)
        }

        @Test func registrationsModesAndDocumentsTakeTheirViewsAway() async throws {
            let h = try await mount("::video{id=a}\n\nOutro")
            defer { h.window.isHidden = true }
            func view() -> UIView? { h.box(at: 0)?.viewController.view }
            h.model.isRegistered = false
            await h.settle()
            #expect(h.tv.componentOverlays.isEmpty)
            #expect(!h.isHidden(h.range(of: "::video{id=a}")))
            h.model.isRegistered = true
            await h.settle()
            #expect(view()?.isHidden == false)
            h.model.video?.startEditing()
            try #require(h.tv.session.component.revealed == 0)
            h.model.configuration.renderingMode = .source
            await h.settle()
            #expect(h.tv.session.component.revealed == nil)
            #expect(h.tv.componentOverlays.isEmpty)
            h.model.configuration.renderingMode = .formatted
            await h.settle()
            let first = try #require(view())
            h.model.documentId = "b"
            h.model.text = "::video{id=b}"
            await h.settle()
            #expect(first.superview == nil)
            #expect(view() != nil && view() !== first)
        }

        @Test func viewsFarFromTheViewportStayHidden() async throws {
            let filler = String(repeating: "A line of text that takes some space.\n\n", count: 120)
            let h = try await mount("::video{id=a}\n\n\(filler)::video{id=b}")
            defer { h.window.isHidden = true }
            let near = try #require(h.box(at: 0)?.viewController.view)
            let far = try #require(h.box(at: h.range(of: "::video{id=b}").location)?.viewController.view)
            #expect(near.isHidden == false)
            #expect(far.isHidden)
            h.tv.setContentOffset(CGPoint(x: 0, y: h.tv.contentSize.height - h.tv.bounds.height), animated: false)
            await h.settle()
            // Laying out the end can move it.
            h.tv.setContentOffset(CGPoint(x: 0, y: h.tv.contentSize.height - h.tv.bounds.height), animated: false)
            await h.settle()
            #expect(far.isHidden == false)
            #expect(far.frame.intersects(h.tv.bounds))
            #expect(near.isHidden)
        }

        /// UIKit marks words without asking what they are, so whatever isn't prose loses the mark when it is drawn.
        @Test func onlyProseKeepsItsSpellingMarks() async throws {
            let h = try await mount("I recieve\n\n::video{id=/parrott-counter}\n\nRun `wrnogg` alwyas")
            defer { h.window.isHidden = true }
            let block = h.range(of: "::video{id=/parrott-counter}")
            let code = h.range(of: "`wrnogg`")
            let prose = [h.range(of: "recieve"), h.range(of: "alwyas")]
            try #require(h.isHidden(block))
            try h.markMisspelled(h.range(of: "parrott"))
            try h.markMisspelled(prose[0])
            // One mark over code and prose alike only leaves the code.
            try h.markMisspelled(NSUnionRange(code, prose[1]))
            for range in [block, code, prose[0]] { try h.draw(at: range.location) }
            for location in [block.location ..< NSMaxRange(block), code.location ..< NSMaxRange(code)].joined() {
                #expect(try h.renderingAttributes(at: location).isEmpty)
            }
            for location in prose.flatMap({ $0.location ..< NSMaxRange($0) }) {
                #expect(try h.renderingAttributes(at: location)[.testSpellingMark] as? Bool == true)
            }
        }

        @Test func publicAttributesOutliveTheSpellingMarkUnderThem() async throws {
            let h = try await mount("Run `wrnogg` or `teh`, see [example](https://example.com) alwyas")
            defer { h.window.isHidden = true }
            let code = h.range(of: "wrnogg"), link = h.range(of: "example"), prose = h.range(of: "alwyas")
            let unmarked = h.range(of: "teh")
            let url: URL? = h.attribute(.link, at: link.location)
            #expect(url == URL(string: "https://example.com"))
            let manager = try #require(h.tv.textLayoutManager)
            for range in [code, link, prose, unmarked] {
                let textRange = try h.textRange(range)
                manager.addRenderingAttribute(.backgroundColor, value: UIColor.yellow, for: textRange)
                manager.addRenderingAttribute(.foregroundColor, value: UIColor.green, for: textRange)
                manager.addRenderingAttribute(
                    .underlineStyle, value: NSUnderlineStyle.double.rawValue, for: textRange,
                )
            }
            for range in [code, link, prose] { try h.markMisspelled(range) }
            try h.draw(at: 0)
            for range in [code, link, prose, unmarked] {
                for location in range.location ..< NSMaxRange(range) {
                    let attributes = try h.renderingAttributes(at: location)
                    #expect(attributes[.backgroundColor] as? UIColor == .yellow)
                    #expect(attributes[.foregroundColor] as? UIColor == .green)
                    #expect(attributes[.underlineStyle] as? Int == NSUnderlineStyle.double.rawValue)
                    #expect(attributes[.testSpellingMark] as? Bool == (range == prose ? true : nil))
                }
            }
        }

        /// The word is marked while the directive is still source, before its component takes the place.
        @Test func aTypedDirectiveLosesTheMarkItsSourceGot() async throws {
            let source = "::video{id=/parrott-counter}"
            let h = try await mount("")
            defer { h.window.isHidden = true }
            try #require(h.tv.becomeFirstResponder())
            for character in source { h.press(String(character)) }
            try h.markMisspelled(h.range(of: "parrott"))
            for character in "\n\nI recieve" { h.press(String(character)) }
            try h.markMisspelled(h.range(of: "recieve"))
            await h.settle()
            let directive = h.range(of: source), prose = h.range(of: "recieve")
            try #require(h.isHidden(directive))
            for range in [directive, prose] { try h.draw(at: range.location) }
            for location in directive.location ..< NSMaxRange(directive) {
                #expect(try h.renderingAttributes(at: location).isEmpty)
            }
            #expect(try h.renderingAttributes(at: prose.location)[.testSpellingMark] as? Bool == true)
        }
    }
#endif
