//
//  CollaborativeEditingTests.swift
//  MarkdownEngineTests
//
//  Batch UTF-16 edits (`applyEdits`), pure selection shifting, binding round-trip
//  preservation, and collaborative `UndoManager` proxying.
//

import Foundation
@testable import MarkdownEngineCore
import SwiftUI
import Testing

#if os(macOS)
    import AppKit
#elseif os(iOS) || os(visionOS)
    import UIKit
#endif

// MARK: - Pure edit & selection helpers

@Suite("MarkdownTextEdit pure helpers")
struct MarkdownTextEditPureTests {
    @Test func validatedDescendingSortsAndPreservesAdjacentOrder() throws {
        let edits = [
            MarkdownTextEdit(range: NSRange(location: 2, length: 0), replacement: "A"),
            MarkdownTextEdit(range: NSRange(location: 8, length: 2), replacement: "Z"),
            MarkdownTextEdit(range: NSRange(location: 2, length: 3), replacement: "B"),
            MarkdownTextEdit(range: NSRange(location: 0, length: 2), replacement: "X"),
        ]
        let sorted = try #require(MarkdownTextEdit.validatedDescending(documentLength: 10, edits: edits))
        #expect(sorted == [
            MarkdownTextEdit(range: NSRange(location: 8, length: 2), replacement: "Z"),
            MarkdownTextEdit(range: NSRange(location: 2, length: 3), replacement: "B"),
            MarkdownTextEdit(range: NSRange(location: 2, length: 0), replacement: "A"),
            MarkdownTextEdit(range: NSRange(location: 0, length: 2), replacement: "X"),
        ])
    }

    @Test func validatedDescendingPreservesCallerOrderForSameLocationInsertions() throws {
        let edits = [
            MarkdownTextEdit(range: NSRange(location: 3, length: 0), replacement: "A"),
            MarkdownTextEdit(range: NSRange(location: 3, length: 0), replacement: "B"),
        ]
        let sorted = try #require(MarkdownTextEdit.validatedDescending(documentLength: 5, edits: edits))
        let mutable = NSMutableString(string: "01234")
        for edit in sorted {
            mutable.replaceCharacters(in: edit.range, with: edit.replacement)
        }
        #expect(mutable as String == "012AB34")
    }

    @Test func validatedDescendingRejectsOutOfBoundsAndOverlaps() {
        #expect(MarkdownTextEdit.validatedDescending(
            documentLength: 5,
            edits: [MarkdownTextEdit(range: NSRange(location: -1, length: 1), replacement: "x")],
        ) == nil)
        #expect(MarkdownTextEdit.validatedDescending(
            documentLength: 5,
            edits: [MarkdownTextEdit(range: NSRange(location: 0, length: -1), replacement: "x")],
        ) == nil)
        #expect(MarkdownTextEdit.validatedDescending(
            documentLength: 5,
            edits: [MarkdownTextEdit(range: NSRange(location: 6, length: 0), replacement: "x")],
        ) == nil)
        #expect(MarkdownTextEdit.validatedDescending(
            documentLength: 5,
            edits: [MarkdownTextEdit(range: NSRange(location: 3, length: 3), replacement: "x")],
        ) == nil)
        #expect(MarkdownTextEdit.validatedDescending(
            documentLength: 5,
            edits: [MarkdownTextEdit(range: NSRange(location: NSNotFound, length: 0), replacement: "x")],
        ) == nil)
        #expect(MarkdownTextEdit.validatedDescending(
            documentLength: 10,
            edits: [
                MarkdownTextEdit(range: NSRange(location: 1, length: 4), replacement: "a"),
                MarkdownTextEdit(range: NSRange(location: 4, length: 2), replacement: "b"),
            ],
        ) == nil)
        #expect(MarkdownTextEdit.validatedDescending(
            documentLength: 10,
            edits: [
                MarkdownTextEdit(range: NSRange(location: 2, length: 3), replacement: "a"),
                MarkdownTextEdit(range: NSRange(location: 3, length: 0), replacement: "b"),
            ],
        ) == nil)
        #expect(MarkdownTextEdit.validatedDescending(
            documentLength: 10,
            edits: [
                MarkdownTextEdit(range: NSRange(location: 2, length: 2), replacement: "a"),
                MarkdownTextEdit(range: NSRange(location: 2, length: 2), replacement: "b"),
            ],
        ) == nil)
    }

    @Test func shiftedSelectionHandlesCaretBeforeInsideAndAfterEdits() throws {
        // Original: "Hello world" (len 11), replace "world" (6..<11) with "everyone" (len 8, resulting len 14)
        let replaceWorld = try #require(MarkdownTextEdit.validatedDescending(
            documentLength: 11,
            edits: [MarkdownTextEdit(range: NSRange(location: 6, length: 5), replacement: "everyone")],
        ))
        // Before edit
        #expect(MarkdownTextEdit.shiftedSelection(
            applying: replaceWorld,
            resultingLength: 14,
            to: NSRange(location: 2, length: 0),
        ) == NSRange(location: 2, length: 0))
        // At start of non-empty replacement
        #expect(MarkdownTextEdit.shiftedSelection(
            applying: replaceWorld,
            resultingLength: 14,
            to: NSRange(location: 6, length: 0),
        ) == NSRange(location: 6, length: 0))
        // Strictly inside replacement snaps to end of replacement (never splits surrogate pairs)
        #expect(MarkdownTextEdit.shiftedSelection(
            applying: replaceWorld,
            resultingLength: 14,
            to: NSRange(location: 8, length: 0),
        ) == NSRange(location: 14, length: 0))
        // After edit
        let replaceHello = try #require(MarkdownTextEdit.validatedDescending(
            documentLength: 11,
            edits: [MarkdownTextEdit(range: NSRange(location: 0, length: 5), replacement: "Hi")],
        ))
        #expect(MarkdownTextEdit.shiftedSelection(
            applying: replaceHello,
            resultingLength: 8,
            to: NSRange(location: 9, length: 0),
        ) == NSRange(location: 6, length: 0))
    }

    @Test func shiftedSelectionHandlesNonEmptySelectionsAndEmojiSurrogates() throws {
        // "Hi 👋 there 🎉!" (UTF-16 len 15): "Hi "=3, "👋"=2, " there "=7, "🎉"=2, "!"=1
        // Selection "there" is (6, 5)
        let edits = try #require(MarkdownTextEdit.validatedDescending(
            documentLength: 15,
            edits: [
                MarkdownTextEdit(range: NSRange(location: 12, length: 2), replacement: "🚀✨"),
                MarkdownTextEdit(range: NSRange(location: 0, length: 2), replacement: "Hello"),
            ],
        ))
        // Resulting length = 15 + (4 - 2) + (5 - 2) = 20
        let shifted = MarkdownTextEdit.shiftedSelection(
            applying: edits,
            resultingLength: 20,
            to: NSRange(location: 6, length: 5),
        )
        #expect(shifted == NSRange(location: 9, length: 5))

        // Caret strictly inside emoji replacement never lands inside a surrogate pair
        let emojiEdit = try #require(MarkdownTextEdit.validatedDescending(
            documentLength: 6,
            edits: [MarkdownTextEdit(range: NSRange(location: 1, length: 4), replacement: "😀🎉")],
        ))
        #expect(MarkdownTextEdit.shiftedSelection(
            applying: emojiEdit,
            resultingLength: 6,
            to: NSRange(location: 2, length: 0),
        ) == NSRange(location: 5, length: 0))
    }

    @Test func inverseEditsRoundTripMultiEditEmojiBatch() throws {
        let original = "Hi 👋 there 🎉!"
        let edits = [
            MarkdownTextEdit(range: NSRange(location: 12, length: 2), replacement: "🚀✨"),
            MarkdownTextEdit(range: NSRange(location: 3, length: 2), replacement: "🌍"),
            MarkdownTextEdit(range: NSRange(location: 0, length: 2), replacement: "Hello"),
        ]
        let descending = try #require(MarkdownTextEdit.validatedDescending(
            documentLength: original.utf16.count,
            edits: edits,
        ))
        let inverses = MarkdownTextEdit.inverseEdits(for: descending, in: original as NSString)

        let forward = NSMutableString(string: original)
        for edit in descending {
            forward.replaceCharacters(in: edit.range, with: edit.replacement)
        }
        #expect(forward as String == "Hello 🌍 there 🚀✨!")

        let descendingInverses = try #require(MarkdownTextEdit.validatedDescending(
            documentLength: forward.length,
            edits: inverses,
        ))
        for edit in descendingInverses {
            forward.replaceCharacters(in: edit.range, with: edit.replacement)
        }
        #expect(forward as String == original)
    }

    @Test func affectedParagraphRangesCoversSplitParagraphsOnly() {
        let text = "First\nSecond\nThird\nFourth" as NSString
        // Inserted newline at index 5 ("First\nSecond")
        let paragraphs = MarkdownTextEdit.affectedParagraphRanges(
            for: [NSRange(location: 5, length: 1)],
            in: text,
        )
        #expect(paragraphs == [
            NSRange(location: 0, length: 6),
            NSRange(location: 6, length: 7),
        ])
    }
}

// MARK: - CollaborativeUndoManagerProxy unit tests

@MainActor
private final class UndoSpyState {
    var canRedo = false
    var canUndo = false
    var redoCalls = 0
    var sawIsRedoing = false
    var sawIsUndoing = false
    var undoCalls = 0
}

@MainActor
@Suite("CollaborativeUndoManagerProxy")
struct CollaborativeUndoManagerProxyTests {
    @Test func proxyDelegatesUndoRedoAndSuppressesRawRegistration() {
        let state = UndoSpyState()
        weak var proxyRef: CollaborativeUndoManagerProxy?

        let hooks = MarkdownCollaborativeUndo(
            canRedo: { state.canRedo },
            canUndo: { state.canUndo },
            redo: {
                state.redoCalls += 1
                state.sawIsRedoing = proxyRef?.isRedoing == true
            },
            undo: {
                state.undoCalls += 1
                state.sawIsUndoing = proxyRef?.isUndoing == true
            },
        )
        let proxy = CollaborativeUndoManagerProxy(collaborativeUndo: hooks)
        proxyRef = proxy

        #expect(!proxy.canUndo)
        #expect(!proxy.canRedo)
        #expect(!proxy.isUndoRegistrationEnabled)

        // Attempting to re-enable registration and register raw undo is completely ignored
        proxy.enableUndoRegistration()
        #expect(!proxy.isUndoRegistrationEnabled)

        final class Target: NSObject {
            var called = false
            @objc func rawUndo(_: Any?) { called = true }
        }
        let target = Target()
        proxy.registerUndo(withTarget: target) { $0.called = true }
        proxy.registerUndo(withTarget: target, selector: #selector(Target.rawUndo(_:)), object: nil)
        #expect(!proxy.canUndo)
        #expect(!target.called)

        state.canUndo = true
        state.canRedo = true
        #expect(proxy.canUndo)
        #expect(proxy.canRedo)

        proxy.undo()
        proxy.redo()
        #expect(state.undoCalls == 1)
        #expect(state.redoCalls == 1)
        #expect(state.sawIsUndoing)
        #expect(state.sawIsRedoing)
        #expect(!proxy.isUndoing)
        #expect(!proxy.isRedoing)
        #expect(!target.called)

        proxy.removeAllActions()
        proxy.removeAllActions(withTarget: target)
        #expect(proxy.canUndo)
        #expect(proxy.canRedo)
    }
}

// MARK: - AppKit end-to-end tests

#if os(macOS)
    @MainActor
    @Suite("Collaborative editing & applyEdits (AppKit)", .serialized)
    struct CollaborativeEditingAppKitTests {
        private func makeEditor(_ text: Binding<String>) -> (
            controller: MarkdownEditorController,
            coordinator: NativeTextViewCoordinator,
            view: NativeTextView,
        ) {
            _ = NSApplication.shared
            let controller = MarkdownEditorController()
            let coordinator = NativeTextViewCoordinator(
                text: text,
                fontName: "Helvetica",
                fontSize: 14,
                onLinkClick: nil,
            )
            let view = NativeTextView(frame: NSRect(x: 0, y: 0, width: 600, height: 400))
            view.isEditable = true
            view.allowsUndo = true
            view.delegate = coordinator
            coordinator.textView = view
            controller.attachTextView(view)
            coordinator.rebuildTextStorageAndStyle(view, from: text.wrappedValue)
            return (controller, coordinator, view)
        }

        @Test func applyEditsMultiEditOrderAndEmojiSurrogatePairs() {
            var value = "Hi 👋 there 🎉!"
            let (controller, coordinator, view) = makeEditor(Binding(get: { value }, set: { value = $0 }))
            view.setSelectedRange(NSRange(location: 8, length: 0)) // "Hi 👋 th|ere 🎉!"

            let applied = controller.applyEdits([
                MarkdownTextEdit(range: NSRange(location: 0, length: 2), replacement: "Hello"),
                MarkdownTextEdit(range: NSRange(location: 12, length: 2), replacement: "🚀✨"),
                MarkdownTextEdit(range: NSRange(location: 3, length: 2), replacement: "🌍"),
            ])

            #expect(applied)
            #expect(view.string == "Hello 🌍 there 🚀✨!")
            #expect(controller.text == "Hello 🌍 there 🚀✨!")
            #expect(value == "Hello 🌍 there 🚀✨!")
            #expect(coordinator.lastSyncedText == "Hello 🌍 there 🚀✨!")
            #expect(view.selectedRange() == NSRange(location: 11, length: 0))
            #expect(controller.selection == NSRange(location: 11, length: 0))
            withExtendedLifetime(coordinator) {}
        }

        @Test func applyEditsPreservesCaretBeforeInsideAndAfter() {
            var value = "alpha beta gamma"
            let (controller, coordinator, view) = makeEditor(Binding(get: { value }, set: { value = $0 }))

            // Caret before edit
            view.setSelectedRange(NSRange(location: 2, length: 0))
            #expect(controller.applyEdits([
                MarkdownTextEdit(range: NSRange(location: 11, length: 5), replacement: "delta"),
            ]))
            #expect(view.string == "alpha beta delta")
            #expect(view.selectedRange() == NSRange(location: 2, length: 0))

            // Caret inside edit snaps to end of replacement
            view.setSelectedRange(NSRange(location: 8, length: 0))
            #expect(controller.applyEdits([
                MarkdownTextEdit(range: NSRange(location: 6, length: 4), replacement: "epsilon"),
            ]))
            #expect(view.string == "alpha epsilon delta")
            #expect(view.selectedRange() == NSRange(location: 13, length: 0))

            // Caret after edit shifts by delta
            view.setSelectedRange(NSRange(location: 16, length: 0))
            #expect(controller.applyEdits([
                MarkdownTextEdit(range: NSRange(location: 0, length: 5), replacement: "a"),
            ]))
            #expect(view.string == "a epsilon delta")
            #expect(view.selectedRange() == NSRange(location: 12, length: 0))
            withExtendedLifetime(coordinator) {}
        }

        @Test func applyEditsRejectsDetachedMarkedTextTableEditingOutOfBoundsAndOverlaps() throws {
            let detached = MarkdownEditorController()
            #expect(!detached.applyEdits([MarkdownTextEdit(range: NSRange(location: 0, length: 0), replacement: "x")]))

            var value = "Hello world"
            let (controller, coordinator, view) = makeEditor(Binding(get: { value }, set: { value = $0 }))
            view.setSelectedRange(NSRange(location: 4, length: 0))

            // Empty edits returns true without mutating
            #expect(controller.applyEdits([]))
            #expect(view.string == "Hello world")

            // Out-of-bounds rejected without mutation
            #expect(!controller.applyEdits([
                MarkdownTextEdit(range: NSRange(location: 0, length: 1), replacement: "h"),
                MarkdownTextEdit(range: NSRange(location: 10, length: 5), replacement: "!"),
            ]))
            #expect(view.string == "Hello world")
            #expect(view.selectedRange() == NSRange(location: 4, length: 0))

            // Overlapping ranges rejected without mutation
            #expect(!controller.applyEdits([
                MarkdownTextEdit(range: NSRange(location: 0, length: 5), replacement: "Hi"),
                MarkdownTextEdit(range: NSRange(location: 3, length: 4), replacement: "yo"),
            ]))
            #expect(view.string == "Hello world")

            // Active IME marked text rejected without mutation
            view.setMarkedText("ni", selectedRange: NSRange(location: 2, length: 0), replacementRange: NSRange(
                location: 11,
                length: 0,
            ))
            #expect(view.hasMarkedText())
            let markedSnapshot = view.string
            #expect(!controller.applyEdits([
                MarkdownTextEdit(range: NSRange(location: 0, length: 1), replacement: "h"),
            ]))
            #expect(view.string == markedSnapshot)
            view.unmarkText()

            // Active table editing rejected without mutation (keep window offscreen to avoid stealing focus)
            let tableController = MarkdownEditorController()
            var tableValue = "| a | b |\n|---|---|\n| 1 | 2 |"
            let tableHost = NSHostingView(rootView: NativeTextViewWrapper(
                text: Binding(get: { tableValue }, set: { tableValue = $0 }),
                fontName: "Helvetica",
                fontSize: 14,
                documentId: "table-doc",
                controller: tableController,
            ))
            let window = NSWindow(
                contentRect: CGRect(x: 0, y: 0, width: 600, height: 400),
                styleMask: [.titled, .resizable],
                backing: .buffered,
                defer: false,
            )
            window.isReleasedWhenClosed = false
            window.contentView = tableHost
            defer { window.close() }
            window.layoutIfNeeded()
            tableHost.layoutSubtreeIfNeeded()
            let tableView = try #require(tableController.textView)
            tableView.performTableOverlayUpdate()
            let grid = try #require(tableView.grid(at: 0))
            grid.beginEditing(column: 0, row: 1)
            defer {
                grid.closeField(resignsFocus: true)
                tableView.sendTable(.dismiss)
            }
            #expect(tableView.session.table.isEditing)
            #expect(!tableController.applyEdits([
                MarkdownTextEdit(range: NSRange(location: 0, length: 1), replacement: "X"),
            ]))
            #expect(tableView.string == "| a | b |\n|---|---|\n| 1 | 2 |")
            grid.closeField(resignsFocus: true)
            tableView.sendTable(.dismiss)
            #expect(!tableView.session.table.isEditing)
            withExtendedLifetime(coordinator) {}
        }

        @Test func applyEditsBypassesSmartQuotesAndDashesAndRestylesOnlyAffectedParagraphs() throws {
            var value = "First paragraph\n\nSecond paragraph\n\nThird paragraph"
            let (controller, coordinator, view) = makeEditor(Binding(get: { value }, set: { value = $0 }))
            view.isAutomaticQuoteSubstitutionEnabled = true
            view.isAutomaticDashSubstitutionEnabled = true

            let storage = try #require(view.textStorage)
            let untouchedRange = (view.string as NSString).range(of: "Third paragraph")
            let sentinelFont = NSFont.systemFont(ofSize: 3)
            storage.addAttribute(.font, value: sentinelFont, range: untouchedRange)

            let applied = controller.applyEdits([
                MarkdownTextEdit(range: NSRange(location: 0, length: 5), replacement: "# \"--\""),
            ])
            #expect(applied)
            #expect(view.string.hasPrefix("# \"--\" paragraph"))

            // First paragraph restyled as H1 (larger than base 14pt)
            let headingFont = try #require(storage.attribute(.font, at: 3, effectiveRange: nil) as? NSFont)
            #expect(headingFont.pointSize > 14)

            // Untouched third paragraph was NOT restyled
            let shiftedUntouched = (view.string as NSString).range(of: "Third paragraph")
            let afterFont = storage.attribute(.font, at: shiftedUntouched.location, effectiveRange: nil) as? NSFont
            #expect(afterFont == sentinelFont)
            withExtendedLifetime(coordinator) {}
        }

        @Test func swiftUIBindingRoundTripDoesNotReloadOrResetSelection() async throws {
            _ = NSApplication.shared
            let controller = MarkdownEditorController()
            let host = NSHostingView(rootView: AnyView(EmptyView()))
            host.frame = CGRect(x: 0, y: 0, width: 600, height: 400)

            var value = "Paragraph one\n\nParagraph two"
            func render() {
                host.rootView = AnyView(NativeTextViewWrapper(
                    text: Binding(get: { value }, set: { value = $0 }),
                    fontName: "Helvetica",
                    fontSize: 14,
                    documentId: "collab-doc",
                    controller: controller,
                ))
                host.layoutSubtreeIfNeeded()
            }

            render()
            let view = try #require(controller.textView)
            let coordinator = try #require(view.delegate as? NativeTextViewCoordinator)
            let storage = try #require(view.textStorage)

            // Place caret inside paragraph two and put a sentinel font on paragraph two
            let paraTwo = (view.string as NSString).range(of: "Paragraph two")
            let sentinelFont = NSFont.systemFont(ofSize: 3)
            storage.addAttribute(.font, value: sentinelFont, range: paraTwo)
            view.setSelectedRange(NSRange(location: paraTwo.location + 4, length: 0))

            // Queue a stale deferred publication from a prior native edit to verify applyEdits cancels it
            coordinator.syncNative(deferred: true, in: view)

            let applied = controller.applyEdits([
                MarkdownTextEdit(range: NSRange(location: 0, length: 9), replacement: "Intro"),
            ])
            #expect(applied)
            #expect(value == "Intro one\n\nParagraph two")
            #expect(coordinator.publication == nil)
            #expect(coordinator.lastSyncedText == value)

            let expectedCaret = NSRange(location: paraTwo.location - 4 + 4, length: 0)
            #expect(view.selectedRange() == expectedCaret)

            // Trigger a SwiftUI update cycle with the updated binding
            render()
            await drainEditorCallbacks()

            // Must NOT reload (sentinel font still intact) and must NOT reset selection to (0, 0)
            let updatedParaTwo = (view.string as NSString).range(of: "Paragraph two")
            #expect(storage
                .attribute(.font, at: updatedParaTwo.location, effectiveRange: nil) as? NSFont == sentinelFont)
            #expect(view.selectedRange() == expectedCaret)
            #expect(view.string == "Intro one\n\nParagraph two")
        }

        @Test func collaborativeUndoWiringAndNativeUndoGating() throws {
            final class UndoManagerResponder: NSResponder {
                private let manager: UndoManager

                override var undoManager: UndoManager? { manager }

                init(manager: UndoManager) {
                    self.manager = manager
                    super.init()
                }

                @available(*, unavailable)
                required init?(coder _: NSCoder) { fatalError("init(coder:) is not supported") }
            }

            var value = "Hello world"
            let (controller, coordinator, view) = makeEditor(Binding(get: { value }, set: { value = $0 }))
            let nativeUndo = UndoManager()
            let responder = UndoManagerResponder(manager: nativeUndo)
            view.nextResponder = responder
            #expect(view.undoManager === nativeUndo)
            #expect(coordinator.undoManager(for: view) === nativeUndo)

            // registersUndo: false does not push onto native undo stack
            #expect(controller.applyEdits([
                MarkdownTextEdit(range: NSRange(location: 6, length: 5), replacement: "Swift"),
            ], registersUndo: false))
            #expect(view.string == "Hello Swift")
            #expect(!nativeUndo.canUndo)

            // registersUndo: true with collaborativeUndo == nil registers atomic undo & redo
            #expect(controller.applyEdits([
                MarkdownTextEdit(range: NSRange(location: 0, length: 5), replacement: "Hi"),
                MarkdownTextEdit(range: NSRange(location: 6, length: 5), replacement: "CRDT"),
            ], registersUndo: true))
            #expect(view.string == "Hi CRDT")
            #expect(nativeUndo.canUndo)

            nativeUndo.undo()
            #expect(view.string == "Hello Swift")
            #expect(value == "Hello Swift")
            #expect(nativeUndo.canRedo)

            nativeUndo.redo()
            #expect(view.string == "Hi CRDT")
            #expect(value == "Hi CRDT")

            // Installing collaborativeUndo routes both view.undoManager and coordinator.undoManager(for:) to proxy
            let collabState = UndoSpyState()
            collabState.canUndo = true
            controller.collaborativeUndo = MarkdownCollaborativeUndo(
                canRedo: { collabState.canRedo },
                canUndo: { collabState.canUndo },
                redo: { collabState.redoCalls += 1 },
                undo: { collabState.undoCalls += 1 },
            )

            let proxy = try #require(view.undoManager)
            #expect(proxy !== nativeUndo)
            #expect(coordinator.undoManager(for: view) === proxy)
            #expect(proxy.canUndo)
            #expect(!proxy.canRedo)

            // registersUndo: true does NOT push onto native undo when collaborativeUndo is set
            nativeUndo.removeAllActions()
            #expect(controller.applyEdits([
                MarkdownTextEdit(range: NSRange(location: 0, length: 2), replacement: "Hey"),
            ], registersUndo: true))
            #expect(!nativeUndo.canUndo)

            proxy.undo()
            collabState.canUndo = false
            collabState.canRedo = true
            #expect(!proxy.canUndo)
            #expect(proxy.canRedo)
            proxy.redo()
            #expect(collabState.undoCalls == 1)
            #expect(collabState.redoCalls == 1)

            // Clearing collaborativeUndo restores original native UndoManager behavior
            controller.collaborativeUndo = nil
            #expect(view.undoManager === nativeUndo)
            #expect(coordinator.undoManager(for: view) === nativeUndo)
            withExtendedLifetime(coordinator) {}
        }
    }
#endif

// MARK: - UIKit end-to-end tests

#if os(iOS) || os(visionOS)
    @MainActor
    @Suite("Collaborative editing & applyEdits (UIKit)")
    struct CollaborativeEditingUIKitTests {
        private func makeEditor(_ text: Binding<String>) -> (
            controller: MarkdownEditorController,
            coordinator: MarkdownUICoordinator,
            view: MarkdownUITextView,
        ) {
            let controller = MarkdownEditorController()
            let coordinator = MarkdownUICoordinator(text: text, fontName: "SF Pro", fontSize: 17)
            let view = MarkdownUITextView()
            view.frame = CGRect(x: 0, y: 0, width: 390, height: 600)
            view.delegate = coordinator
            controller.attachTextView(view)
            coordinator.load(text.wrappedValue, into: view)
            return (controller, coordinator, view)
        }

        @Test func applyEditsMultiEditEmojiCaretAndBindingRoundTrip() {
            var value = "Paragraph one 👋\n\nParagraph two 🎉"
            let (controller, coordinator, view) = makeEditor(Binding(get: { value }, set: { value = $0 }))

            let paraTwo = (view.string as NSString).range(of: "Paragraph two")
            let sentinelFont = UIFont.systemFont(ofSize: 3)
            view.textStorage.addAttribute(.font, value: sentinelFont, range: paraTwo)
            view.selectedRange = NSRange(location: paraTwo.location + 4, length: 0)

            let applied = controller.applyEdits([
                MarkdownTextEdit(range: NSRange(location: 0, length: 9), replacement: "# Intro"),
                MarkdownTextEdit(range: NSRange(location: 14, length: 2), replacement: "🚀✨"),
            ])
            #expect(applied)
            #expect(value == "# Intro one 🚀✨\n\nParagraph two 🎉")
            #expect(view.string == value)
            #expect(coordinator.lastSyncedText == value)
            #expect(coordinator.publication == nil)

            // Delta = (7 - 9) + (4 - 2) = 0, so caret stays at exact same offset
            let expectedCaret = NSRange(location: paraTwo.location + 4, length: 0)
            #expect(view.selectedRange == expectedCaret)

            // Untouched paragraph two was NOT restyled
            let updatedParaTwo = (view.string as NSString).range(of: "Paragraph two")
            #expect(view.textStorage
                .attribute(.font, at: updatedParaTwo.location, effectiveRange: nil) as? UIFont == sentinelFont)

            // Next SwiftUI receiveBinding sees binding matches storage and does NOT trigger load() or reset caret
            coordinator.receiveBinding(
                Binding(get: { value }, set: { value = $0 }),
                documentId: "default",
                in: view,
                systemWritingTools: false,
            )
            #expect(view.selectedRange == expectedCaret)
            #expect(view.textStorage
                .attribute(.font, at: updatedParaTwo.location, effectiveRange: nil) as? UIFont == sentinelFont)
        }

        @Test func applyEditsRejectsMarkedTextOutOfBoundsAndOverlaps() {
            var value = "Hello world"
            let (controller, coordinator, view) = makeEditor(Binding(get: { value }, set: { value = $0 }))
            view.selectedRange = NSRange(location: 5, length: 0)

            #expect(!controller.applyEdits([
                MarkdownTextEdit(range: NSRange(location: 0, length: 5), replacement: "Hi"),
                MarkdownTextEdit(range: NSRange(location: 4, length: 3), replacement: "yo"),
            ]))
            #expect(!controller.applyEdits([
                MarkdownTextEdit(range: NSRange(location: 20, length: 1), replacement: "x"),
            ]))
            #expect(view.string == "Hello world")

            view.setMarkedText("ni", selectedRange: NSRange(location: 2, length: 0))
            if view.markedTextRange != nil {
                let snapshot = view.string
                #expect(!controller.applyEdits([
                    MarkdownTextEdit(range: NSRange(location: 0, length: 1), replacement: "h"),
                ]))
                #expect(view.string == snapshot)
                view.unmarkText()
            }
            withExtendedLifetime(coordinator) {}
        }

        @Test func collaborativeUndoProxyForwardsAndRestoresDefaultUndoManager() throws {
            var value = "Hello"
            let (controller, coordinator, view) = makeEditor(Binding(get: { value }, set: { value = $0 }))
            let defaultUndo = view.undoManager

            let collabState = UndoSpyState()
            collabState.canUndo = true
            controller.collaborativeUndo = MarkdownCollaborativeUndo(
                canRedo: { collabState.canRedo },
                canUndo: { collabState.canUndo },
                redo: { collabState.redoCalls += 1 },
                undo: { collabState.undoCalls += 1 },
            )

            let proxy = try #require(view.undoManager)
            #expect(proxy !== defaultUndo)
            #expect(proxy.canUndo)
            #expect(!proxy.canRedo)

            final class Dummy {}
            var rawCalled = false
            proxy.registerUndo(withTarget: Dummy()) { _ in rawCalled = true }

            proxy.undo()
            collabState.canUndo = false
            collabState.canRedo = true
            proxy.redo()
            #expect(collabState.undoCalls == 1)
            #expect(collabState.redoCalls == 1)
            #expect(!rawCalled)

            controller.collaborativeUndo = nil
            #expect(view.undoManager === defaultUndo)
            withExtendedLifetime(coordinator) {}
        }
    }
#endif
