//
//  EditorReentrancyTests.swift
//  MarkdownEngineTests
//
//  The editor's callbacks run inside a committed pipeline turn. Whatever they
//  change on the editor must be queued and delivered, never dropped.
//

#if os(macOS)
    import AppKit
    @testable import MarkdownEngineCore
    import SwiftUI
    import Testing

    @MainActor
    @Suite("Editor callbacks can edit the editor")
    struct EditorReentrancyTests {
        private func makeEditor(_ text: Binding<String>) -> (NativeTextViewCoordinator, NativeTextView) {
            _ = NSApplication.shared
            let coordinator = NativeTextViewCoordinator(
                text: text, fontName: "Helvetica", fontSize: 14, onLinkClick: nil,
            )
            let view = NativeTextView(frame: NSRect(x: 0, y: 0, width: 600, height: 400))
            view.isEditable = true
            view.delegate = coordinator
            coordinator.textView = view
            coordinator.rebuildTextStorageAndStyle(view, from: text.wrappedValue)
            return (coordinator, view)
        }

        @Test func bindingSetterThatInsertsTextPublishesTheInsertion() async {
            let controller = MarkdownEditorController()
            var value = "Hello"
            var writes: [String] = []
            let (coordinator, view) = makeEditor(Binding(get: { value }, set: { next in
                value = next
                writes.append(next)
                if writes.count == 1 { controller.insertText("?") }
            }))
            controller.attachTextView(view)
            view.setSelectedRange(NSRange(location: 5, length: 0))
            view.insertText("!", replacementRange: view.selectedRange())
            await drainEditorCallbacks()
            await drainEditorCallbacks()
            #expect(view.string == "Hello!?")
            #expect(value == "Hello!?")
            #expect(writes == ["Hello!", "Hello!?"])
            #expect(coordinator.lastSyncedText == "Hello!?")
        }

        @Test func severalEditsFromOneSetterAllReachTheBinding() async {
            let controller = MarkdownEditorController()
            var value = "Hello"
            var edits = 0
            let (coordinator, view) = makeEditor(Binding(get: { value }, set: { next in
                value = next
                edits += 1
                guard edits == 1 else { return }
                controller.insertText(" **bold**")
                controller.replace(NSRange(location: 0, length: 0), with: "# ")
            }))
            controller.attachTextView(view)
            view.setSelectedRange(NSRange(location: 5, length: 0))
            view.insertText("!", replacementRange: view.selectedRange())
            await drainEditorCallbacks()
            await drainEditorCallbacks()
            #expect(value == "# Hello! **bold**")
            #expect(view.string == value)

            // Both edits were restyled against the storage they ended up in.
            let (_, fresh) = makeEditor(.constant(value))
            fresh.setSelectedRange(view.selectedRange())
            for location in 0 ..< (value as NSString).length {
                let font = view.textStorage?.attribute(.font, at: location, effectiveRange: nil) as? NSFont
                #expect(font == fresh.textStorage?.attribute(.font, at: location, effectiveRange: nil) as? NSFont)
            }
            withExtendedLifetime(coordinator) {}
        }

        /// A rebuild ignores the echoes of its own storage changes, not an edit a host makes in reply to it.
        @Test func editFromASelectionNotificationDuringARebuildReachesTheBinding() async {
            var value = "Hello"
            let (coordinator, view) = makeEditor(Binding(get: { value }, set: { value = $0 }))
            let name = Notification.Name("EditorReentrancyTests.selectionBoldDidChange")
            coordinator.configuration.services.bus.selectionBoldDidChange = name
            var edits = 0
            let observer = NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { _ in
                MainActor.assumeIsolated {
                    edits += 1
                    guard edits == 1 else { return }
                    view.insertText("# ", replacementRange: NSRange(location: 0, length: 0))
                }
            }
            defer { NotificationCenter.default.removeObserver(observer) }
            value = "World"
            coordinator.rebuildTextStorageAndStyle(view, from: value)
            #expect(edits > 0)
            await drainEditorCallbacks()
            #expect(view.string == "# World")
            #expect(value == "# World")
            #expect(coordinator.lastSyncedText == "# World")
        }

        @Test func aPlanForOlderStorageRestylesTheWholeDocument() throws {
            let (coordinator, view) = makeEditor(.constant("One\n\nplain\n\nTwo"))
            let storage = try #require(view.textStorage)
            let last = (view.string as NSString).range(of: "Two")
            let tiny = NSFont.systemFont(ofSize: 3)
            let styled = try #require(storage.attribute(.font, at: last.location, effectiveRange: nil) as? NSFont)
            storage.addAttribute(.font, value: tiny, range: last)
            func perform(generation: UInt64) -> NSFont? {
                coordinator.perform(.restyle(RestylePlan(
                    activeTokens: [], caret: 0, previousActiveTokens: [], scope: .edit, showsCaret: false,
                    storageGeneration: generation,
                )))
                return storage.attribute(.font, at: last.location, effectiveRange: nil) as? NSFont
            }
            let current = coordinator.storageGeneration(of: view)
            #expect(perform(generation: current) == tiny)
            #expect(perform(generation: current - 1) == styled)
        }

        /// Each argument lets the pending presence update get one hop closer to
        /// delivery before the controller moves to another editor.
        @Test(arguments: 0 ..< 6)
        func presenceSurvivesASwapAtAnyPointBeforeDelivery(hops: Int) async {
            let controller = MarkdownEditorController()
            let (first, firstView) = makeEditor(.constant("First"))
            let (second, secondView) = makeEditor(.constant("Second"))
            controller.attachTextView(firstView)
            let before = controller.toolbarPresenceRevision
            controller.setToolbarConfiguration(
                MarkdownToolbarConfiguration(items: { _ in [Format(.bold)] }, style: nil), deferUpdates: true,
            )
            for _ in 0 ..< hops { await Task.yield() }
            controller.attachTextView(secondView, deferUpdates: true)
            await drainEditorCallbacks()
            await drainEditorCallbacks()
            #expect(controller.toolbarPresenceRevision == before + 1)
            withExtendedLifetime((first, second)) {}
        }

        @Test func detachingAtOnceDeliversWhatIsStillOwed() async {
            let controller = MarkdownEditorController()
            let (coordinator, view) = makeEditor(.constant("Text"))
            controller.attachTextView(view)
            let before = controller.toolbarPresenceRevision
            controller.setToolbarConfiguration(
                MarkdownToolbarConfiguration(items: { _ in [Format(.bold)] }, style: nil), deferUpdates: true,
            )
            controller.detachTextView(view)
            // The toolbar that was still to be announced, and its removal.
            #expect(controller.toolbarPresenceRevision == before + 2)
            await drainEditorCallbacks()
            #expect(controller.toolbarPresenceRevision == before + 2)
            withExtendedLifetime(coordinator) {}
        }
    }
#endif
