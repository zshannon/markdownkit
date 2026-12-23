//
//  TableGridEditingTests.swift
//  MarkdownEngineTests
//
//  End-to-end table grid editing on macOS: the real SwiftUI wrapper in a
//  window, driven through the grid the way a user would (focus a cell,
//  type, press Tab / Return / Up), asserting on the markdown binding.
//

#if os(macOS)
    import AppKit
    @testable import MarkdownEngineCore
    import SwiftUI
    import Testing

    @MainActor
    @Suite("Table grid editing", .serialized)
    struct TableGridEditingTests {
        final class Box { var text: String; init(_ t: String) { text = t } }

        /// The editor hosted in an off-screen window; keep it alive for the test.
        @MainActor
        struct Harness {
            let window: NSWindow
            let box: Box

            var textView: NativeTextView? { window.contentView.flatMap { Self.find(NativeTextView.self, in: $0) } }

            static func find<T: NSView>(_ type: T.Type, in view: NSView) -> T? {
                if let match = view as? T { return match }
                for sub in view.subviews { if let match = find(type, in: sub) { return match } }
                return nil
            }

            var grid: TableGridView? { textView.flatMap { Self.find(TableGridView.self, in: $0) } }
            var field: TableCellField? { grid.flatMap { Self.find(TableCellField.self, in: $0) } }

            /// Types into the focused cell and sends a key command (`insertTab:` …).
            func type(_ text: String, then command: Selector?) async {
                guard let field, let editor = field.currentEditor() as? NSTextView else {
                    Issue.record("no cell is being edited")
                    return
                }
                editor.insertText(text, replacementRange: editor.selectedRange())
                if let command { editor.doCommand(by: command) }
                await drainEditorCallbacks()
            }
        }

        /// Mounts the editor and lays it out until it shows `grids` tables, for at most 5 seconds.
        private func makeHarness(
            _ text: String, controller: MarkdownEditorController? = nil, grids: Int = 1,
        ) async -> Harness {
            let harness = mount(text, controller: controller)
            let deadline = ContinuousClock.now + .seconds(5)
            while harness.textView?.grids.count != grids, ContinuousClock.now < deadline {
                harness.window.layoutIfNeeded()
                harness.textView?.layoutSubtreeIfNeeded()
                try? await Task.sleep(for: .milliseconds(20))
            }
            await drainEditorCallbacks()
            return harness
        }

        private func mount(_ text: String, controller: MarkdownEditorController? = nil) -> Harness {
            _ = NSApplication.shared
            let box = Box(text)
            let binding = Binding(get: { box.text }, set: { box.text = $0 })
            var root = NativeTextViewWrapper(text: binding, fontName: "Helvetica", fontSize: 14)
            root.controller = controller
            let window = NSWindow(
                contentRect: CGRect(x: 0, y: 0, width: 640, height: 480),
                styleMask: [.titled, .resizable], backing: .buffered, defer: false,
            )
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: root)
            window.orderFrontRegardless()
            return Harness(window: window, box: box)
        }

        /// Writes the window's content to `path` for visual inspection when
        /// `MDE_SNAPSHOT_DIR` is set.
        private func snapshot(_ h: Harness, _ name: String) {
            guard let dir = ProcessInfo.processInfo.environment["MDE_SNAPSHOT_DIR"],
                  let view = h.window.contentView,
                  let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
            view.cacheDisplay(in: view.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?
                .write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(name).png"))
        }

        private let doc = "Intro\n\n| a | b |\n|---|---|\n| 1 | 2 |\n\nOutro"

        @Test func everyTableGetsAGrid() async throws {
            let h = await makeHarness(doc)
            defer { h.window.close() }
            let grid = try #require(h.grid)
            #expect(grid.info.table.header == ["a", "b"])
            snapshot(h, "grid-initial")
        }

        enum Commit: CaseIterable {
            case leave, move, teardown
        }

        @Test(arguments: Commit.allCases, [false, true])
        func tableWriteBackResolvesShiftedOrDeletedTable(commit: Commit, deleted: Bool) async throws {
            let h = await makeHarness(doc)
            defer { h.window.close() }
            let view = try #require(h.textView)
            let storage = try #require(view.textStorage)
            let grid = try #require(h.grid)
            grid.beginEditing(column: 0, row: 1)
            let editor = try #require(grid.field?.currentEditor() as? NSTextView)
            editor.string = "edited"
            var expected = grid.info.table
            expected[1, 0] = "edited"

            // Commit before the scheduled overlay update, with the stale range still in bounds.
            let prefix = "Another paragraph 🌍\n"
            let prose = "This paragraph replaces the table and must survive intact."
            if deleted {
                storage.replaceCharacters(in: grid.info.sourceRange, with: prose)
            } else {
                storage.insert(NSAttributedString(string: prefix), at: 0)
            }
            switch commit {
            case .leave:
                editor.doCommand(by: #selector(NSResponder.moveDown(_:)))
            case .move:
                editor.doCommand(by: #selector(NSResponder.insertTab(_:)))
                #expect(view.session.table.pending?
                    .tableLocation == (deleted ? nil : (prefix + "Intro\n\n").utf16.count))
            case .teardown:
                view.removeAllWideTableOverlays(commitPendingEdits: true)
            }
            let body = deleted ? prose : expected.markdown()
            #expect(view.string == (deleted ? "" : prefix) + "Intro\n\n" + body + "\n\nOutro")
        }

        @Test func tableCellCommitSurvivesTypingImmediatelyAboveTable() async throws {
            let h = await makeHarness(doc.replacingOccurrences(of: "Intro\n\n", with: "Intro\n"))
            defer { h.window.close() }
            let view = try #require(h.textView)
            let grid = try #require(h.grid)
            h.window.makeFirstResponder(view)
            view.insertText("!", replacementRange: NSRange(location: "Intro".utf16.count, length: 0))
            try #require(view.string.hasPrefix("Intro!\n"))
            grid.beginEditing(column: 0, row: 0)
            let editor = try #require(grid.field?.currentEditor() as? NSTextView)
            editor.string = "edited"
            var expected = grid.info.table
            expected[0, 0] = "edited"
            editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
            #expect(view.string == "Intro!\n" + expected.markdown() + "\n\nOutro")
        }

        @Test func editingACellRewritesTheMarkdown() async throws {
            let h = await makeHarness(doc)
            defer { h.window.close() }
            let grid = try #require(h.grid)
            grid.beginEditing(column: 0, row: 1)
            await drainEditorCallbacks()
            #expect(h.field?.stringValue == "1")
            snapshot(h, "grid-editing")

            await h.type("0 **bold**", then: #selector(NSResponder.insertTab(_:)))
            #expect(h.box
                .text == "Intro\n\n| a           | b   |\n| ----------- | --- |\n| 10 **bold** | 2   |\n\nOutro")
            // Tab moved on to the next cell of the re-rendered table.
            #expect(h.grid?.editingCell?.row == 1)
            #expect(h.grid?.editingCell?.column == 1)
            snapshot(h, "grid-after-tab")
        }

        @Test func tabFromAnUnchangedCellMovesAtOnceWithoutRewriting() async throws {
            let h = await makeHarness(doc)
            defer { h.window.close() }
            let view = try #require(h.textView)
            let grid = try #require(h.grid)
            grid.beginEditing(column: 0, row: 1)
            let editor = try #require(grid.field?.currentEditor() as? NSTextView)
            editor.doCommand(by: #selector(NSResponder.insertTab(_:)))
            #expect(grid.editingCell?.row == 1)
            #expect(grid.editingCell?.column == 1)
            #expect(view.session.table == TableSessionStage(cell: .editing(
                TableCellFocus(column: 1, row: 1, tableLocation: grid.info.sourceRange.location),
            )))
            #expect(view.string == doc)
        }

        @Test func tabPastLastCellAddsARow() async throws {
            let h = await makeHarness(doc)
            defer { h.window.close() }
            try #require(h.grid).beginEditing(column: 1, row: 1)
            await drainEditorCallbacks()
            await h.type("", then: #selector(NSResponder.insertTab(_:)))
            let table = try #require(MarkdownTable(source: h.box.text.components(separatedBy: "\n\n")[1]))
            #expect(table.rows == [["1", "2"], ["", ""]])
            #expect(h.grid?.editingCell?.row == 2)
        }

        @Test func escapeDiscardsTheCellEdit() async throws {
            let h = await makeHarness(doc)
            defer { h.window.close() }
            try #require(h.grid).beginEditing(column: 0, row: 1)
            await drainEditorCallbacks()
            await h.type("changed", then: #selector(NSResponder.cancelOperation(_:)))
            #expect(h.box.text == doc)
            #expect(h.window.firstResponder === h.textView)
        }

        @Test func editIsOneUndoStep() async throws {
            let h = await makeHarness(doc)
            defer { h.window.close() }
            try #require(h.grid).beginEditing(column: 1, row: 0)
            await drainEditorCallbacks()
            await h.type("B", then: #selector(NSResponder.insertNewline(_:)))
            #expect(h.box.text.contains("| a   | bB  |"))
            h.window.makeFirstResponder(h.textView)
            #expect(h.textView?.undoManager?.undoActionName == "Edit Table")
            h.textView?.undoManager?.undo()
            await drainEditorCallbacks()
            #expect(h.box.text == doc, "\(h.box.text.debugDescription)")
        }

        @Test func arrowKeyIntoTableFocusesTheGrid() async {
            let h = await makeHarness(doc)
            defer { h.window.close() }
            h.window.makeFirstResponder(h.textView)
            h.textView?.setSelectedRange(NSRange(location: 0, length: 0))
            await drainEditorCallbacks()
            // Move the caret onto the table's first line, as Down-arrow would.
            h.textView?.setSelectedRange(NSRange(location: (doc as NSString).range(of: "| a").location, length: 0))
            await drainEditorCallbacks()
            #expect(h.grid?.editingCell?.row == 0)
            #expect(h.field != nil)
        }

        /// Runs the grid's context-menu item `title` for `cell`.
        private func runMenu(_ h: Harness, _ title: String, row: Int, column: Int) throws {
            let grid = try #require(h.grid)
            let cell = grid.info.layout.cellRect(row: row, column: column)
            let point = grid.convert(CGPoint(x: cell.midX, y: cell.midY), to: nil)
            let event = try #require(NSEvent.mouseEvent(
                with: .rightMouseDown, location: point, modifierFlags: [], timestamp: 0,
                windowNumber: h.window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1,
            ))
            let item = try #require(grid.menu(for: event)?.items.first { $0.title == title })
            #expect(item.isEnabled)
            _ = (item.target as? NSObject)?.perform(item.action, with: item)
        }

        @Test func contextMenuInsertsAColumnAndSetsAlignment() async throws {
            let h = await makeHarness(doc)
            defer { h.window.close() }
            try runMenu(h, "Insert Column Right", row: 1, column: 0)
            await drainEditorCallbacks()
            try runMenu(h, "Align Right", row: 0, column: 2)
            await drainEditorCallbacks()
            let table = try #require(MarkdownTable(source: h.box.text.components(separatedBy: "\n\n")[1]))
            #expect(table.header == ["a", "", "b"])
            #expect(table.alignments == [.none, .none, .right])
            #expect(table.rows == [["1", "", "2"]])
        }

        @Test func editAsMarkdownRevealsSourceUntilTheCaretLeaves() async throws {
            let h = await makeHarness(doc)
            defer { h.window.close() }
            try runMenu(h, "Edit as Markdown", row: 1, column: 0)
            await drainEditorCallbacks()
            let tv = try #require(h.textView)
            let start = (doc as NSString).range(of: "| a").location
            #expect(tv.session.table.revealed == start)
            #expect(h.grid == nil) // raw source, no overlay
            #expect(h.window.firstResponder === tv)
            snapshot(h, "edit-as-markdown")

            tv.setSelectedRange(NSRange(location: 0, length: 0))
            await drainEditorCallbacks()
            #expect(tv.session.table.revealed == nil)
            #expect(h.grid != nil)
        }

        /// AppKit moves the caret into the table while the deletion is still pending.
        @Test func deletingBackwardIntoATableOpensItsLastRow() async throws {
            let h = await makeHarness("| a | b |\n|---|---|\n| 1 | 2 |\n\nOutro")
            defer { h.window.close() }
            let tv = try #require(h.textView)
            h.window.makeFirstResponder(tv)
            tv.setSelectedRange(NSRange(location: (tv.string as NSString).range(of: "\n\n").location + 1, length: 0))
            await drainEditorCallbacks()
            tv.deleteBackward(nil)
            #expect(tv.string == "| a | b |\n|---|---|\n| 1 | 2 |\nOutro")
            #expect(tv.session.table.active == TableCellFocus(column: 0, row: 1, tableLocation: 0))
        }

        private let twoTables = "| a | b |\n|---|---|\n| 1 | 2 |\n\nBetween\n\n| c | d |\n|---|---|\n| 3 | 4 |\n\nOutro"

        /// Mounts without waiting on the clock: the main queue is all an editor needs to settle.
        private func mountTwoTables() async -> Harness {
            let h = mount(twoTables)
            h.window.contentView?.layoutSubtreeIfNeeded()
            await drainEditorCallbacks()
            return h
        }

        /// Presses the mouse in a grid's cell.
        private func click(_ grid: TableGridView, column: Int, row: Int) throws {
            let cell = grid.info.layout.cellRect(row: row, column: column)
            let window = try #require(grid.window)
            try grid.mouseDown(with: #require(NSEvent.mouseEvent(
                with: .leftMouseDown, location: grid.convert(CGPoint(x: cell.midX, y: cell.midY), to: nil),
                modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
                eventNumber: 0, clickCount: 1, pressure: 1,
            )))
        }

        private func showsGrid(_ tv: NativeTextView, at location: Int) -> Bool {
            tv.textStorage?.attribute(.tableRenderInfo, at: location, effectiveRange: nil) != nil
        }

        /// Shows the table with `header` as Markdown and starts editing a cell of the other one.
        private func editBesideRevealedSource(_ h: Harness, header: String) async throws -> TableGridView {
            let tv = try #require(h.textView)
            let start = (tv.string as NSString).range(of: header).location
            try #require(tv.grids.count == 2)
            try #require(tv.grid(at: start)).revealSource()
            await drainEditorCallbacks()
            try #require(tv.session.table == TableSessionStage(revealed: start))
            try #require(!showsGrid(tv, at: start))
            let other = try #require(tv.grids.first)
            try click(other, column: 0, row: 1)
            #expect(tv.editingCellField === other.field)
            #expect(tv.session.table.revealed == start)
            #expect(!showsGrid(tv, at: start))
            await drainEditorCallbacks()
            #expect(tv.grids.count == 1)
            return other
        }

        /// Only a caret that leaves the source closes it, and a click on another table leaves the
        /// caret behind. Editing the table above moves the revealed one without closing it.
        @Test(arguments: ["| a", "| c"])
        func clickingAnotherTableKeepsRevealedSourceOpen(header: String) async throws {
            let h = await mountTwoTables()
            defer { h.window.close() }
            let other = try await editBesideRevealedSource(h, header: header)
            let tv = try #require(h.textView)
            let editor = try #require(other.field?.currentEditor() as? NSTextView)
            editor.insertText("0 **bold**", replacementRange: editor.selectedRange())
            editor.doCommand(by: #selector(NSResponder.insertTab(_:)))
            let start = (tv.string as NSString).range(of: header).location
            #expect(tv.string.contains("0 **bold** |"))
            #expect(tv.session.table.revealed == start)
            #expect(!showsGrid(tv, at: start))
            await drainEditorCallbacks()
            #expect(tv.session.table.revealed == start)
            #expect(!showsGrid(tv, at: start))
            #expect(tv.grids.count == 1)

            // Clicking back into the source keeps it open under the caret.
            h.window.makeFirstResponder(tv)
            tv.setSelectedRange(NSRange(location: start + 3, length: 0))
            await drainEditorCallbacks()
            #expect(tv.session.table == TableSessionStage(revealed: start))
            #expect(!showsGrid(tv, at: start))

            tv.setSelectedRange(NSRange(location: (tv.string as NSString).range(of: "Between").location, length: 0))
            #expect(tv.session.table == TableSessionStage())
            #expect(showsGrid(tv, at: start))
            await drainEditorCallbacks()
            #expect(tv.grids.count == 2)
        }

        /// Leaving a grid puts the caret beside it, outside the revealed source.
        @Test(arguments: ["| a", "| c"])
        func leavingAnotherTableCollapsesRevealedSourceAtOnce(header: String) async throws {
            let h = await mountTwoTables()
            defer { h.window.close() }
            let other = try await editBesideRevealedSource(h, header: header)
            let tv = try #require(h.textView)
            let editor = try #require(other.field?.currentEditor() as? NSTextView)
            editor.insertText("0 **bold**", replacementRange: editor.selectedRange())
            editor.doCommand(by: #selector(NSResponder.moveDown(_:)))
            #expect(tv.string.contains("0 **bold** |"))
            #expect(tv.session.table == TableSessionStage())
            #expect(showsGrid(tv, at: (tv.string as NSString).range(of: header).location))
            await drainEditorCallbacks()
            #expect(tv.grids.count == 2)
        }

        /// Showing another table as Markdown moves the caret, so only one is ever open.
        @Test func revealingAnotherTableCollapsesTheFirst() async throws {
            let h = await mountTwoTables()
            defer { h.window.close() }
            let other = try await editBesideRevealedSource(h, header: "| a")
            let tv = try #require(h.textView)
            other.revealSource()
            let start = (tv.string as NSString).range(of: "| c").location
            #expect(tv.session.table == TableSessionStage(revealed: start))
            #expect(!showsGrid(tv, at: start))
            #expect(showsGrid(tv, at: 0))
            await drainEditorCallbacks()
            #expect(tv.grids.map(\.info.sourceRange.location) == [0])
        }

        private struct ReplacedImages: ImageProvider {
            func fingerprint() -> AnyHashable { "replaced" }
            func image(for _: ImageRequest) -> PlatformImage? { nil }
        }

        /// The caret never moves, so nothing else would collapse a table the change left raw.
        @Test(arguments: [false, true])
        func appearanceChangeCollapsesRevealedSourceAtOnce(alsoReplacesImages: Bool) async throws {
            let h = await makeHarness(doc)
            defer { h.window.close() }
            try runMenu(h, "Edit as Markdown", row: 1, column: 0)
            await drainEditorCallbacks()
            let tv = try #require(h.textView)
            let start = (doc as NSString).range(of: "| a").location
            try #require(tv.session.table.revealed == start)
            try #require(tv.textStorage?.attribute(.tableRenderInfo, at: start, effectiveRange: nil) == nil)

            let host = try #require(h.window.contentView as? NSHostingView<NativeTextViewWrapper>)
            host.rootView.configuration.appearanceRevision = "dark"
            if alsoReplacesImages { host.rootView.configuration.services.images = ReplacedImages() }
            host.layoutSubtreeIfNeeded()
            #expect(tv.session.table.revealed == nil)
            #expect(tv.textStorage?.attribute(.tableRenderInfo, at: start, effectiveRange: nil) != nil)
            await drainEditorCallbacks()
            #expect(h.grid != nil)
            #expect(tv.string == doc)
        }

        /// Both fields are open while focus moves, and neither direction may read the wrong one.
        @Test func movingToAnotherTableShowsTheNewCellsFormattingAtOnce() async throws {
            let controller = MarkdownEditorController()
            let h = await makeHarness(
                "| plain |\n|---|\n| x |\n\nBetween\n\n| **bold** |\n|---|\n| y |\n\nOutro", controller: controller,
                grids: 2,
            )
            defer { h.window.close() }
            let tv = try #require(h.textView)
            let grids = tv.grids.sorted { $0.info.sourceRange.location < $1.info.sourceRange.location }
            try #require(grids.count == 2)
            for (from, to) in [(grids[0], grids[1]), (grids[1], grids[0])] {
                from.beginEditing(column: 0, row: 0)
                var seen: [ObjectIdentifier?] = []
                let watcher = NotificationCenter.default.addObserver(
                    forName: NSControl.textDidEndEditingNotification, object: from.field, queue: nil,
                ) { _ in
                    MainActor.assumeIsolated {
                        #expect(tv.grids.compactMap(\.field).count == 2)
                        seen.append(tv.editingCellField.map(ObjectIdentifier.init))
                    }
                }
                defer { NotificationCenter.default.removeObserver(watcher) }
                to.beginEditing(column: 0, row: 0)
                let field = try #require(to.field)
                #expect(seen == [ObjectIdentifier(field)])
                #expect(tv.editingCellField === field)
                #expect(from.field == nil)
                let editor = try #require(field.currentEditor() as? NSTextView)
                #expect(controller.currentInlineStyles == MarkdownFormatting.inlineStyles(
                    for: editor.selectedRange(), inInlineText: editor.string,
                ))
            }
        }
    }
#endif
