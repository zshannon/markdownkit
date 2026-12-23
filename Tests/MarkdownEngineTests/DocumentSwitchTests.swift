//
//  DocumentSwitchTests.swift
//  MarkdownEngineTests
//
//  What an editor still owes one document when it moves to another one, or goes away.
//

#if os(macOS)
    import AppKit
    @testable import MarkdownEngineCore
    import SwiftUI
    import Testing

    @MainActor
    @Suite("Switching documents (AppKit)")
    struct DocumentSwitchTests {
        enum Departure: CaseIterable { case dismantle, switchDocument }

        private let controller = MarkdownEditorController()
        private let host = NSHostingView(rootView: AnyView(EmptyView()))

        private func show(
            _ text: String, documentId: String = "first", onLinkClick: ((String) -> Void)? = nil,
        ) throws -> NativeTextView {
            _ = NSApplication.shared
            host.frame = CGRect(x: 0, y: 0, width: 600, height: 400)
            host.rootView = AnyView(NativeTextViewWrapper(
                text: .constant(text), fontName: "Helvetica", fontSize: 14, documentId: documentId,
                controller: controller, onLinkClick: onLinkClick,
            ))
            host.layoutSubtreeIfNeeded()
            return try #require(controller.textView)
        }

        private func click(_ link: String, in view: NativeTextView) throws {
            let coordinator = try #require(view.delegate as? NativeTextViewCoordinator)
            #expect(coordinator.textView(view, clickedOnLink: link, at: 0))
        }

        @Test(arguments: Departure.allCases)
        func aQueuedLinkClickDoesNotOutliveItsDocument(departure: Departure) async throws {
            var clicks: [String] = []
            let view = try show("[a](a.md)") { clicks.append($0) }
            try click("a.md", in: view)
            switch departure {
            case .dismantle:
                host.rootView = AnyView(EmptyView())
                host.layoutSubtreeIfNeeded()
                try #require(controller.textView == nil)
            case .switchDocument:
                try #require(show("Second", documentId: "second") { clicks.append($0) } === view)
                try #require(view.string == "Second")
            }
            await drainEditorCallbacks()
            #expect(clicks.isEmpty)
        }

        @Test func aDragEndsWithItsEditor() throws {
            let view = try show("**start** here")
            let coordinator = try #require(view.delegate as? NativeTextViewCoordinator)
            coordinator.runtime.send(coordinator.selectionChange(
                in: view, interaction: .drag, tokens: coordinator.documentTokens(in: view),
            ))
            try #require(coordinator.runtime.heldCaret != nil)
            host.rootView = AnyView(EmptyView())
            host.layoutSubtreeIfNeeded()
            try #require(controller.textView == nil)
            #expect(coordinator.runtime.heldCaret == nil)
        }

        @Test func linkClicksReachTheLatestHandler() async throws {
            var clicks: [String] = []
            let view = try show("[a](a.md)") { clicks.append("old \($0)") }
            try click("queued.md", in: view)
            try #require(show("[a](a.md)") { clicks.append("new \($0)") } === view)
            await drainEditorCallbacks()
            try click("a.md", in: view)
            await drainEditorCallbacks()
            #expect(clicks == ["new queued.md", "new a.md"])
        }

        @Test func switchingDocumentsLeavesTheHighlightsAlone() async throws {
            let view = try show("alpha beta")
            controller.highlights = [EditorHighlight(color: .yellow, id: "a", range: NSRange(location: 6, length: 4))]
            var shifts = 0
            controller.onHighlightsShifted = { shifts += 1 }
            view.textStorage?.replaceCharacters(in: NSRange(location: 0, length: 0), with: "x")
            try #require(shifts == 1)
            try #require(view.highlightLayoutTask != nil)

            // The host hands over the incoming document's highlights along with its text.
            let incoming = [EditorHighlight(color: .blue, id: "b", range: NSRange(location: 0, length: 5))]
            controller.highlights = incoming
            try #require(show("gamma delta epsilon", documentId: "second") === view)
            try #require(view.string == "gamma delta epsilon")
            #expect(shifts == 1)
            #expect(view.highlightLayoutTask == nil)
            #expect(controller.highlights == incoming)
            await drainEditorCallbacks()
            #expect(shifts == 1)

            // They follow the new document from here on.
            view.textStorage?.replaceCharacters(in: NSRange(location: 0, length: 0), with: "x")
            #expect(shifts == 2)
            #expect(controller.highlights.map(\.range) == [NSRange(location: 1, length: 5)])
        }

        @Test func switchingDocumentsCancelsDeferredCaretAndWidthWork() throws {
            let view = try show("First")
            view.updateInsertionPointStateAndRestartTimer(false)
            view.setFrameSize(CGSize(width: view.frame.width - 50, height: view.frame.height))
            let caretFix = try #require(view.caretFixTask)
            let widthChange = try #require(view.widthChangeTask)
            _ = try show("Second", documentId: "second")
            #expect(caretFix.isCancelled)
            #expect(widthChange.isCancelled)
        }
    }
#endif
