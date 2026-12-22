//
//  CodeBlockSelectionStaleCacheTests.swift
//  MarkdownEngineTests
//
//  Ported from swift-markdown-engine #151 / #162.
//
//  `updateCodeBlockSelection` cuts each block's code out of the CURRENT text
//  with ranges from `cachedCodeBlockTokens` — a cache only the typing/caret
//  delegate paths refresh. A programmatic content swap (document switch, an
//  external binding change) goes through `rebuildTextStorageAndStyle`, which
//  used to leave the cache untouched; the deferred no-`parsed` refresh in
//  `updateNSView` then indexed the new (shorter) string with the old
//  document's ranges and died in `-[NSString substringWithRange:]`.
//

#if os(macOS)
    import AppKit
    @testable import MarkdownEngineCore
    import SwiftUI
    import Testing

    @MainActor
    @Suite("Code block selection survives a programmatic content swap")
    struct CodeBlockSelectionStaleCacheTests {
        private func makeEditor(_ text: String) -> (NativeTextViewCoordinator, NativeTextView) {
            _ = NSApplication.shared
            let coordinator = NativeTextViewCoordinator(
                text: .constant(text),
                fontName: "SF Pro",
                fontSize: 16,
                onLinkClick: nil,
            )
            let tv = NativeTextView(frame: NSRect(x: 0, y: 0, width: 600, height: 400))
            tv.isEditable = true
            tv.delegate = coordinator
            let scrollView = NSScrollView(frame: NSRect(x: 0, y: 0, width: 600, height: 400))
            scrollView.documentView = tv
            coordinator.textView = tv
            // The wrapper wires a layout bridge in makeNSView; without it,
            // `viewRect(forCharacterRange:)` bails to nil and the substring under
            // test is never reached.
            if let tlm = tv.textLayoutManager {
                let bridge = LayoutBridge(tlm)
                coordinator.layoutBridge = bridge
                tv.layoutBridge = bridge
            }
            coordinator.rebuildTextStorageAndStyle(tv, from: text)
            coordinator.lastSyncedText = text
            return (coordinator, tv)
        }

        @Test("rebuild refreshes the token cache, so the deferred refresh reads the new document")
        func rebuildRefreshesCache() {
            let docA = "intro\n```swift\nlet alpha = 1\n```\ntrailing prose that pads the old document out well beyond the next one"
            let docB = "```python\nbeta = 2\n```\n"
            let (coordinator, tv) = makeEditor(docA)
            coordinator.updateCodeBlockSelection(tokens: coordinator.parsedDocument(for: docA).tokens)

            // The programmatic swap `updateNSView` performs, followed by its
            // deferred no-`parsed` refresh (closure #7 in the crash report).
            coordinator.rebuildTextStorageAndStyle(tv, from: docB)
            var received: [CodeBlockSelection]?
            coordinator.onCodeBlockSelectionChange = { received = $0 }
            coordinator.updateCodeBlockSelection()

            let codes = (received ?? []).map(\.code)
            #expect(codes.contains(where: { $0.contains("beta") }))
            #expect(!codes.contains(where: { $0.contains("alpha") }))
        }

        @Test("a longer replacement document is not given the old document's blocks")
        func longerReplacementDocument() {
            // The length guard only catches ranges that no longer FIT. When the
            // incoming document is LONGER, the previous document's ranges are still
            // in bounds and nothing stops them — the block is reported against text
            // that holds no code at all, with a slice of that text as its code.
            let docA = "```swift\nlet alpha = 1\n```\n"
            let docB = "This is an ordinary prose document with no code block at all. "
                + String(repeating: "More filler so it runs comfortably longer than the last one. ", count: 4)
            let (coordinator, tv) = makeEditor(docA)
            coordinator.updateCodeBlockSelection(tokens: coordinator.parsedDocument(for: docA).tokens)

            coordinator.rebuildTextStorageAndStyle(tv, from: docB)
            var received: [CodeBlockSelection]?
            coordinator.onCodeBlockSelectionChange = { received = $0 }
            coordinator.updateCodeBlockSelection()

            #expect(received?.isEmpty == true)
        }

        @Test("a rebuild replaces the cached code blocks with the new text's")
        func rebuildReplacesTheCache() {
            let docA = "intro\n```swift\nlet alpha = 1\n```\nmore"
            let (coordinator, tv) = makeEditor(docA)
            coordinator.updateCodeBlockSelection(tokens: coordinator.parsedDocument(for: docA).tokens)
            #expect(coordinator.cachedCodeBlockTokens.count == 1)

            coordinator.rebuildTextStorageAndStyle(tv, from: "no code here")
            #expect(coordinator.cachedCodeBlockTokens.isEmpty)
        }

        @Test func codeBlockSubscriberEditReachesTheBinding() async throws {
            let controller = MarkdownEditorController()
            let original = "intro\n```swift\nlet alpha = 1\n```\n"
            var text = original
            var editor = NativeTextViewWrapper(text: Binding(get: { text }, set: { text = $0 }))
            editor.controller = controller
            var inserted = false
            editor.onCodeBlockSelectionChange = { blocks in
                guard !inserted, !blocks.isEmpty else { return }
                inserted = true
                controller.insertText("Inserted ")
            }
            let host = NSHostingView(rootView: editor)
            host.frame = CGRect(x: 0, y: 0, width: 600, height: 400)
            host.layoutSubtreeIfNeeded()
            let view = try #require(controller.textView)
            view.setSelectedRange(NSRange(location: 0, length: 0))
            // The selection replay triggers a second effect for the native edit.
            await drainEditorCallbacks()
            await drainEditorCallbacks()
            #expect(view.string == "Inserted " + original)
            #expect(host.rootView.text == "Inserted " + original)
        }

        @Test(arguments: [false, true])
        func attachingHandlerDuringExternalReplacementOnlyDeliversNewBlocks(changeInsets: Bool) async throws {
            let controller = MarkdownEditorController()
            var original = NativeTextViewWrapper(text: .constant("intro\n```swift\nlet old = 1\n```\n"))
            original.controller = controller
            let host = NSHostingView(rootView: original)
            host.frame = CGRect(x: 0, y: 0, width: 600, height: 400)
            host.layoutSubtreeIfNeeded()
            await drainEditorCallbacks()
            let tv = try #require(controller.textView)
            try #require(tv.coordinator?.cachedCodeBlockTokens.count == 1)

            var deliveries: [[String]] = []
            var replacement = NativeTextViewWrapper(text: .constant("intro\n```swift\nlet new = 2\n```\n"))
            replacement.controller = controller
            // Updating the insets can synchronously notify the clip view's bounds observer.
            if changeInsets { replacement.configuration.safeAreaInsets.top = 12 }
            replacement.onCodeBlockSelectionChange = { blocks in
                deliveries.append(blocks.map { $0.code.trimmingCharacters(in: .newlines) })
            }
            host.rootView = replacement
            host.layoutSubtreeIfNeeded()
            #expect(controller.textView === tv)
            #expect(tv.string == replacement.text)
            #expect(deliveries.isEmpty)
            await drainEditorCallbacks()
            #expect(deliveries == [["let new = 2"]])
        }

        @Test func attachingHandlerDuringUnicodeReplacementDeliversLiteralCode() async throws {
            let controller = MarkdownEditorController()
            var original = NativeTextViewWrapper(text: .constant("intro\n```swift\né\n```\n"))
            original.controller = controller
            let host = NSHostingView(rootView: original)
            host.frame = CGRect(x: 0, y: 0, width: 600, height: 400)
            host.layoutSubtreeIfNeeded()
            await drainEditorCallbacks()
            let tv = try #require(controller.textView)
            try #require(tv.string.utf16.elementsEqual(original.text.utf16))

            let decomposed = "e\u{0301}"
            var received: [CodeBlockSelection] = []
            var replacement = NativeTextViewWrapper(text: .constant("intro\n```swift\n\(decomposed)\n```\n"))
            replacement.controller = controller
            replacement.onCodeBlockSelectionChange = { blocks in
                received.append(contentsOf: blocks)
            }
            host.rootView = replacement
            host.layoutSubtreeIfNeeded()
            await drainEditorCallbacks()
            #expect(controller.textView === tv)
            #expect(tv.string.utf16.elementsEqual(replacement.text.utf16))
            #expect(received.count == 1)
            let code = try #require(received.first?.code)
            #expect(code.trimmingCharacters(in: .newlines).utf16.elementsEqual(decomposed.utf16))
        }

        @Test func existingHandlerDuringExternalReplacementAndInsetChangeOnlyReceivesNewBlocks() async throws {
            let controller = MarkdownEditorController()
            var deliveries: [[String]] = []
            var original = NativeTextViewWrapper(text: .constant("intro\n```swift\nlet old = 1\n```\n"))
            original.controller = controller
            original.onCodeBlockSelectionChange = { blocks in
                deliveries.append(blocks.map { $0.code.trimmingCharacters(in: .newlines) })
            }
            let host = NSHostingView(rootView: original)
            host.frame = CGRect(x: 0, y: 0, width: 600, height: 400)
            host.layoutSubtreeIfNeeded()
            await drainEditorCallbacks()
            let tv = try #require(controller.textView)
            try #require(deliveries.last == ["let old = 1"])
            deliveries.removeAll()

            var replacement = NativeTextViewWrapper(text: .constant("intro\n```swift\nlet new = 2\n```\n"))
            replacement.configuration.safeAreaInsets.top = 12
            replacement.controller = controller
            replacement.onCodeBlockSelectionChange = original.onCodeBlockSelectionChange
            host.rootView = replacement
            host.layoutSubtreeIfNeeded()
            #expect(controller.textView === tv)
            #expect(deliveries.isEmpty)
            await drainEditorCallbacks()
            #expect(deliveries == [["let new = 2"]])
        }

        /// Taking the toolbar away removes its bottom inset, which scrolls the outgoing document in the same update.
        @Test func detachingTheToolbarDuringADocumentSwitchOnlyDeliversNewBlocks() async throws {
            let controller = MarkdownEditorController()
            let filler = String(repeating: "More text\n\n", count: 60)
            var original = NativeTextViewWrapper(text: .constant(filler + "```swift\nlet old = 1\n```\n"))
                .toolbar { _ in Format(.bold) }
            original.configuration.overscroll.percent = 0
            original.configuration.overscroll.minPoints = 0
            original.controller = controller
            original.documentId = "A"
            let host = NSHostingView(rootView: original)
            let window = NSWindow(
                contentRect: CGRect(x: 0, y: 0, width: 600, height: 400), styleMask: [.titled], backing: .buffered,
                defer: false,
            )
            window.isReleasedWhenClosed = false
            defer { window.close() }
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            await drainEditorCallbacks()
            let tv = try #require(controller.textView)
            try #require(window.makeFirstResponder(tv))
            await drainEditorCallbacks()
            try #require(tv.toolbarBottomInset > 0)
            let clipView = try #require(tv.enclosingScrollView?.contentView)
            clipView.scroll(to: CGPoint(x: 0, y: CGFloat.greatestFiniteMagnitude))
            await drainEditorCallbacks()

            var deliveries: [[String]] = []
            var replacement = NativeTextViewWrapper(text: .constant("intro\n```swift\nlet new = 2\n```\n"))
            replacement.controller = controller
            replacement.documentId = "B"
            replacement.onCodeBlockSelectionChange = { blocks in
                deliveries.append(blocks.map { $0.code.trimmingCharacters(in: .newlines) })
            }
            host.rootView = replacement
            host.layoutSubtreeIfNeeded()
            #expect(controller.textView === tv)
            #expect(tv.string == replacement.text)
            #expect(tv.toolbarBottomInset == 0)
            #expect(deliveries.isEmpty)
            await drainEditorCallbacks()
            #expect(deliveries == [["let new = 2"]])
        }

        @Test func identicalDocumentsAndReplacementHandlersReplaySelections() async throws {
            let controller = MarkdownEditorController()
            let text = "intro\n```swift\nlet alpha = 1\n```\n"
            var deliveries: [String] = []
            func editor(_ id: String) -> NativeTextViewWrapper {
                var editor = NativeTextViewWrapper(text: .constant(text))
                editor.controller = controller
                editor.documentId = id
                editor.onCodeBlockSelectionChange = { blocks in
                    if blocks.first?.code.contains("alpha") == true { deliveries.append(id) }
                }
                return editor
            }
            let host = NSHostingView(rootView: editor("A"))
            host.frame = CGRect(x: 0, y: 0, width: 600, height: 400)
            host.layoutSubtreeIfNeeded()
            let tv = try #require(controller.textView)
            let coordinator = try #require(tv.coordinator)
            await drainEditorCallbacks()
            try #require(deliveries.last == "A")
            deliveries.removeAll()
            host.rootView = editor("B")
            host.layoutSubtreeIfNeeded()
            await drainEditorCallbacks()
            #expect(controller.textView === tv)
            #expect(deliveries == ["B"])
            host.rootView = editor("B")
            host.layoutSubtreeIfNeeded()
            coordinator.updateCodeBlockSelection()
            coordinator.updateCodeBlockSelection()
            #expect(deliveries == ["B"])

            var disconnected = editor("B")
            disconnected.onCodeBlockSelectionChange = nil
            host.rootView = disconnected
            host.layoutSubtreeIfNeeded()
            host.rootView = editor("B")
            host.layoutSubtreeIfNeeded()
            #expect(deliveries == ["B"])
            await drainEditorCallbacks()
            #expect(deliveries == ["B", "B"])

            var counts: [Int] = []
            coordinator.onCodeBlockSelectionChange = { counts.append($0.count) }
            #expect(counts == [1])
            coordinator.onCodeBlockSelectionChange = nil
            coordinator.onCodeBlockSelectionChange = { counts.append($0.count) }
            #expect(counts == [1, 1])
            coordinator.updateCodeBlockSelection()
            #expect(counts == [1, 1])
            coordinator.rebuildTextStorageAndStyle(tv, from: text)
            coordinator.updateCodeBlockSelection()
            #expect(counts == [1, 1, 1])
        }

        @Test func scrollingMovesCopyButtonsInTheSameTurn() async throws {
            let controller = MarkdownEditorController()
            var deliveries: [CGFloat] = []
            let text = "intro\n```swift\nlet alpha = 1\n```\n" + String(repeating: "More text\n\n", count: 100)
            var editor = NativeTextViewWrapper(text: .constant(text))
            editor.controller = controller
            editor.onCodeBlockSelectionChange = { deliveries += $0.map(\.rect.minY) }
            let host = NSHostingView(rootView: editor)
            host.frame = CGRect(x: 0, y: 0, width: 600, height: 400)
            host.layoutSubtreeIfNeeded()
            await drainEditorCallbacks()
            let scrollView = try #require(controller.textView?.enclosingScrollView)
            let before = try #require(deliveries.last)
            deliveries = []
            let y = scrollView.contentView.bounds.origin.y
            scrollView.contentView.scroll(to: CGPoint(x: 0, y: y + 60))
            let moved = scrollView.contentView.bounds.origin.y - y
            try #require(moved > 0)
            #expect(deliveries.last == before - moved)
        }

        @Test func unchangedSelectionsAreDeliveredOnlyOnce() {
            let text = "intro\n```swift\nlet alpha = 1\n```\n"
            let (coordinator, tv) = makeEditor(text)
            let tokens = coordinator.parsedDocument(for: text).tokens
            coordinator.updateCodeBlockSelection(tokens: tokens)
            #expect(coordinator.cachedCodeBlockTokens.count == 1)
            var counts: [Int] = []
            coordinator.onCodeBlockSelectionChange = { counts.append($0.count) }
            coordinator.updateCodeBlockSelection()
            coordinator.updateCodeBlockSelection()
            coordinator.updateCodeBlockSelection(tokens: [])
            coordinator.updateCodeBlockSelection()
            #expect(counts == [1, 0])
        }

        @Test("a stale range past the end of the text is skipped, not substringed")
        func staleRangeIsSkipped() {
            let (coordinator, tv) = makeEditor("short")
            // A cache entry whose contentRange outlives the text it was parsed
            // from: block starts inside the current string, content runs past it.
            coordinator.cachedCodeBlockTokens = [(
                index: 0,
                token: MarkdownToken(
                    kind: .codeBlock,
                    range: NSRange(location: 0, length: 5),
                    contentRange: NSRange(location: 2, length: 200),
                    markerRanges: [],
                ),
            )]
            var received: [CodeBlockSelection]?
            coordinator.onCodeBlockSelectionChange = { received = $0 }
            coordinator.updateCodeBlockSelection()
            #expect(received?.isEmpty == true)
        }
    }
#endif
