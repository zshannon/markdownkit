//
//  RebuildSelectionReplayTests.swift
//  MarkdownEngineTests
//
//  Ported from swift-markdown-engine #107.
//
//  A document rebuild suppresses the re-entrant textViewDidChangeSelection
//  (isMutatingStorage) that `textView.string =` and the styled-string transfer
//  fire synchronously. These prove the rebuild still leaves the selection-derived
//  state that suppressed handler used to produce: the spell/grammar toggles for the
//  loaded caret, and the previous* bookkeeping the next selection change diffs
//  against.
//

#if os(macOS)
    import AppKit
    @testable import MarkdownEngineCore
    import SwiftUI
    import Testing

    @MainActor
    @Suite("Rebuild replays selection-derived state")
    struct RebuildSelectionReplayTests {
        private func makeEditor() -> (NativeTextViewCoordinator, NativeTextView) {
            _ = NSApplication.shared // selection path reads NSApp.currentEvent
            let coordinator = NativeTextViewCoordinator(
                text: .constant(""), fontName: "SF Pro Text", fontSize: 14, onLinkClick: nil,
            )
            let textView = NativeTextView(frame: NSRect(x: 0, y: 0, width: 600, height: 400))
            textView.isEditable = true
            textView.configuration = .default
            textView.delegate = coordinator
            coordinator.textView = textView
            return (coordinator, textView)
        }

        @Test func undoRecoveryThenImmediateEditPublishesOnlyTheFinalStorage() async {
            let (coordinator, view) = makeEditor()
            var value = "Initial"
            var writes: [String] = []
            coordinator.updateTextBinding(Binding(get: { value }, set: { value = $0; writes.append($0) }))
            coordinator.rebuildTextStorageAndStyle(view, from: value)
            coordinator.textViewWritingToolsWillBegin(view)
            coordinator.recordWritingToolsUndo("Restored")
            view.string = "Stale acceptance"
            coordinator.textViewWritingToolsDidEnd(view)
            #expect(view.string == "Restored")
            view.mdReplace(NSRange(location: 8, length: 0), with: "!")
            #expect(writes.isEmpty)
            await drainEditorCallbacks()
            #expect(writes == ["Restored!"])
            #expect(coordinator.lastSyncedText == "Restored!")
        }

        @Test func pendingEditUsesNewSetterAndRespectsLiteralExternalText() async {
            let (coordinator, view) = makeEditor()
            let original = "\u{e9}"
            var first = original
            var second = original
            let binding = Binding(get: { second }, set: { second = $0 })
            coordinator.updateTextBinding(Binding(get: { first }, set: { first = $0 }))
            coordinator.rebuildTextStorageAndStyle(view, from: original)
            view.mdReplace(NSRange(location: 1, length: 0), with: "!")
            coordinator.receiveBinding(binding, documentId: "same", in: view, systemWritingTools: false)
            await drainEditorCallbacks()
            #expect(first == original)
            #expect(second == original + "!")
            view.mdReplace(NSRange(location: 2, length: 0), with: "?")
            second = "e\u{301}!"
            await drainEditorCallbacks()
            #expect((second as NSString).isEqual(to: "e\u{301}!"))
            #expect((coordinator.lastSyncedText as NSString).isEqual(to: original + "!"))
        }

        @Test(arguments: [false, true])
        func menuRestylesInteriorParagraphsAndUndoesInOneStep(unwrap: Bool) throws {
            let (coordinator, tv) = makeEditor()
            let window = NSWindow(contentRect: tv.frame, styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            defer { window.close() }
            window.contentView = tv
            tv.allowsUndo = true
            window.makeFirstResponder(tv)
            let prefix = "🌍 "
            // U+2029 separates TextKit paragraphs while allowing one inline emphasis token.
            let body = "first\u{2029}second\u{2029}middle 🌈\u{2029}fourth\u{2029}last"
            let plain = prefix + body
            let bold = prefix + "**" + body + "**"
            let original = unwrap ? bold : plain
            let expected = unwrap ? plain : bold
            coordinator.rebuildTextStorageAndStyle(tv, from: original)
            let storage = try #require(tv.textStorage)
            let undo = try #require(tv.undoManager)
            undo.removeAllActions()
            tv.setSelectedRange((original as NSString).range(of: body))
            coordinator.didMarkdownBold(nil)
            try #require(tv.string == expected)
            #expect(tv.selectedRange() == (expected as NSString).range(of: body))
            let middle = (expected as NSString).range(of: "middle").location
            let font = try #require(storage.attribute(.font, at: middle, effectiveRange: nil) as? NSFont)
            #expect(font.fontDescriptor.symbolicTraits.contains(.bold) == !unwrap)
            try #require(undo.canUndo)
            undo.undo()
            #expect(tv.string == original)
            #expect(undo.canUndo == false)
        }

        @Test func menuWrapReappliesInteriorMarkupAcrossNewlines() throws {
            let (coordinator, tv) = makeEditor()
            let body = "first\nsecond\n*middle 🌈*\nfourth\nlast"
            coordinator.rebuildTextStorageAndStyle(tv, from: body)
            tv.setSelectedRange(NSRange(location: 0, length: body.utf16.count))
            coordinator.didMarkdownBold(nil)
            try #require(tv.string == "**" + body + "**")
            let middle = (tv.string as NSString).range(of: "middle").location
            let font = try #require(tv.textStorage?.attribute(.font, at: middle, effectiveRange: nil) as? NSFont)
            #expect(font.fontDescriptor.symbolicTraits.contains(.italic))
        }

        enum MenuAction: CaseIterable {
            case bold, empty, heading, italic, ordered, unordered, unwrap
        }

        @Test(arguments: MenuAction.allCases)
        func menuPublishesOnceAndRespectsNewerBindings(_ action: MenuAction) async {
            for externalWrite in [false, true] {
                let (coordinator, tv) = makeEditor()
                let original = action == .unwrap ? "**Hi🌈**" : "Hi🌈"
                var value = original
                var writes = 0
                coordinator.updateTextBinding(Binding(get: { value }, set: { value = $0; writes += 1 }))
                coordinator.rebuildTextStorageAndStyle(tv, from: original)
                tv.setSelectedRange(NSRange(location: 0, length: action == .empty ? 0 : original.utf16.count))
                let expected: String
                switch action {
                case .bold:
                    coordinator.didMarkdownBold(nil)
                    expected = "**Hi🌈**"
                case .empty:
                    coordinator.didMarkdownBold(nil)
                    expected = "****Hi🌈"
                case .heading:
                    let item = NSMenuItem()
                    item.tag = 2
                    coordinator.didMarkdownHeading(item)
                    expected = "## Hi🌈"
                case .italic:
                    coordinator.didMarkdownItalic(nil)
                    expected = "*Hi🌈*"
                case .ordered:
                    coordinator.didMarkdownOrderedList(nil)
                    expected = "1. Hi🌈"
                case .unordered:
                    coordinator.didMarkdownUnorderedList(nil)
                    expected = "- Hi🌈"
                case .unwrap:
                    coordinator.didMarkdownBold(nil)
                    expected = "Hi🌈"
                }
                #expect(tv.string == expected)
                let selection = action == .empty
                    ? NSRange(location: 2, length: 0)
                    : (expected as NSString).range(of: "Hi🌈")
                #expect(tv.selectedRange() == selection)
                #expect(writes == 0)
                if externalWrite { value = "external" }
                await drainEditorCallbacks()
                #expect(value == (externalWrite ? "external" : expected))
                #expect(writes == (externalWrite ? 0 : 1))
                #expect(coordinator.lastSyncedText == (externalWrite ? original : expected))
                #expect(tv.string == expected)
            }
        }

        /// After a rebuild the previous* fields must describe the LOADED document, not the
        /// one open before — the first real selection change diffs against them, and a
        /// stale caret mis-scopes its restyle. Poisoned here as a prior document would.
        @Test func rebuildSeedsSelectionBookkeeping() {
            let (coord, tv) = makeEditor()
            coord.runtime.send(RebuiltDocument(
                activeTokens: [7, 8, 9], caret: CaretContext(location: 9999), fences: FenceCensus(backticks: 2),
                selection: TextSpan(location: 9999),
            ))

            coord.rebuildTextStorageAndStyle(tv, from: "Hello **world** and `code`.\n")

            #expect(coord.isMutatingStorage == false) // defer cleared it
            let parsed = coord.parsedDocument(for: tv.string)
            let expected = coord.activeIndices(
                in: tv.string as NSString, revealed: RevealedSource(), selection: tv.selectedRange(),
                tokens: parsed.tokens,
            )
            #expect(coord.session.activeTokens == expected)
        }

        /// updateAutocorrectSettings is the one side effect nothing else runs after a
        /// rebuild; the replay must apply the toggles for the loaded caret. Starting the
        /// cache at nil proves the call ran — it only early-returns when the cache already
        /// matches the decision. Expectations derive from the handler's own logic against
        /// the actual final caret, so this tracks the replay's inputs exactly.
        @Test func rebuildAppliesAutocorrectForLoadedCaret() {
            let (coord, tv) = makeEditor()
            coord.cachedSpellingDisabled = nil

            coord.rebuildTextStorageAndStyle(tv, from: "```\nlet x = 1\n```\nprose here\n")

            let caret = tv.selectedRange().location
            let parsed = coord.parsedDocument(for: tv.string)
            let inCode = MarkdownDetection.isInsideCodeBlock(location: caret, codeTokens: parsed.codeTokens)
            let inLatex = MarkdownDetection.isInsideLatex(location: caret, latexTokens: parsed.latexTokens)
            let inLink = parsed.tokens.contains {
                ($0.kind == .link || $0.kind == .imageLink)
                    && NSLocationInRange(caret, $0.range)
            }
            let expectedDisabled = inCode || inLatex || inLink

            #expect(coord.cachedSpellingDisabled == expectedDisabled) // the replay ran
            #expect(tv.isContinuousSpellCheckingEnabled
                == (expectedDisabled ? false : coord.userPrefersContinuousSpellChecking))
            #expect(tv.isAutomaticQuoteSubstitutionEnabled == !expectedDisabled)
        }

        /// A rebuild from the SAME text (font/theme change) must restyle in place:
        /// transferring the detached styled string replaces every character, which
        /// moved the caret to the end of the document.
        @Test func sameTextRebuildKeepsTheSelection() {
            let (coord, tv) = makeEditor()
            let text = "Hello **world** and more text here.\n\nSecond paragraph.\n"
            coord.rebuildTextStorageAndStyle(tv, from: text)
            tv.setSelectedRange(NSRange(location: 8, length: 3))

            coord.rebuildTextStorageAndStyle(tv, from: text, invalidateLayout: true)

            #expect(tv.selectedRange() == NSRange(location: 8, length: 3))
            #expect(tv.string == text)
        }

        /// A dragged caret is only passing by, so what it crosses stays as it is through a rebuild and a restyle.
        @Test func aRebuildDuringADragKeepsTheStyling() throws {
            let (coord, tv) = makeEditor()
            let text = "**start** here\n\n**passed** there\n\n- item\n\n---\n\nOutro\n"
            coord.rebuildTextStorageAndStyle(tv, from: text)
            tv.setSelectedRange(NSRange(location: 4, length: 0))
            let storage = try #require(tv.textStorage)
            let before = NSAttributedString(attributedString: storage)
            for passed in ["passed", "- item", "---"] {
                coord.withStorageMutation { tv.setSelectedRange((text as NSString).range(of: passed)) }
                coord.runtime.send(coord.selectionChange(
                    in: tv, interaction: .drag, tokens: coord.documentTokens(in: tv),
                ))
                coord.rebuildTextStorageAndStyle(tv, from: text, held: coord.runtime.heldCaret)
                #expect(storage.isEqual(to: before))
                coord.restyleParagraphs([NSRange(location: 0, length: storage.length)], in: tv)
                #expect(storage.isEqual(to: before))
            }
            tv.setSelectedRange(NSRange(location: storage.length, length: 0))
            #expect(coord.runtime.heldCaret == nil)
            #expect(!storage.isEqual(to: before))
        }

        @Test func aDragEndsWithTheFocus() throws {
            let (coord, tv) = makeEditor()
            let window = NSWindow(contentRect: tv.frame, styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            defer { window.close() }
            window.contentView = tv
            coord.rebuildTextStorageAndStyle(tv, from: "**start** here\n")
            try #require(window.makeFirstResponder(tv))
            coord.runtime.send(coord.selectionChange(
                in: tv, interaction: .drag, tokens: coord.documentTokens(in: tv),
            ))
            try #require(coord.runtime.heldCaret != nil)
            try #require(window.makeFirstResponder(nil))
            #expect(coord.runtime.heldCaret == nil)
        }

        /// The guard is scoped to the rebuild only — a genuine caret move afterwards must
        /// still run the full handler (here: disabling spelling inside a code block).
        @Test func selectionChangeAfterRebuildStillRuns() {
            let (coord, tv) = makeEditor()
            coord.rebuildTextStorageAndStyle(tv, from: "prose\n```\ncode line\n```\n")
            #expect(coord.isMutatingStorage == false)

            let ns = tv.string as NSString
            let codeInner = ns.range(of: "code line")
            #expect(codeInner.location != NSNotFound)
            tv.setSelectedRange(NSRange(location: codeInner.location + 1, length: 0))

            #expect(tv.isContinuousSpellCheckingEnabled == false) // handler ran, caret is in code
        }
    }
#endif
