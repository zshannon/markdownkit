//
//  MarkdownToolbarTests.swift
//  MarkdownEngineTests
//
//  Unit and integration tests for the declarative `.toolbar(style:) { editor in ... }`
//  DSL, `MarkdownToolbarStyle`, overload coexistence, context guards, and
//  platform toolbar hosting.
//

import Foundation
@testable import MarkdownEngineCore
import os
import SwiftUI
import Testing

#if os(macOS)
    import AppKit
#else
    import UIKit
#endif

private struct TestCustomToolbarStyle: MarkdownToolbarStyle {
    func makeBar(content: MarkdownToolbarBarContent) -> some View {
        content
            .padding(6)
            .background(Color.secondary.opacity(0.2), in: RoundedRectangle(cornerRadius: 12))
    }

    func makeItem(configuration: MarkdownToolbarItemConfiguration) -> some View {
        configuration.label
            .background(configuration.isActive ? Color.accentColor.opacity(0.2) : .clear, in: Capsule())
    }
}

@MainActor
@Suite("MarkdownToolbar DSL and controller prerequisites")
struct MarkdownToolbarDSLTests {
    private func build(@MarkdownToolbarBuilder _ content: () -> [MarkdownToolbarItem]) -> [MarkdownToolbarItem] {
        content()
    }

    @Test func builderSupportsAllControlsAndControlFlow() {
        let includeOptional = true
        let skipOptional = false
        let useFirstBranch = true
        let maybeItem: MarkdownToolbarItem? = Format(.mark)
        let nilItem: MarkdownToolbarItem? = nil
        var tapped = false

        let items = build {
            DefaultFormatting()
            Format(.bold).disabled()
            ToolbarButton("Action", id: "text-btn", isActive: true) {
                tapped = true
            }
            ToolbarButton("Symbol", id: "sym-btn", systemImage: "star") {}
            ToolbarButton("Custom", id: "custom-btn") {} label: {
                Text("★")
            }
            Spacer(minLength: 0)
            Spacer(minLength: 12)
            Divider()
            if includeOptional {
                Format(.italic)
            }
            if skipOptional {
                Format(.code)
            }
            if useFirstBranch {
                Format(.quote)
            } else {
                Format(.bullet)
            }
            for format in [MarkdownToolbarFormat.outdent, .indent] {
                Format(format)
            }
            maybeItem
            nilItem
            Pinned {
                Format(.find)
                Format(.dismissKeyboard)
            }
        }

        #expect(items.count == 14)
        if case .defaultFormatting = items[0].kind {} else {
            Issue.record("Expected defaultFormatting first")
        }
        #expect(items[1].isDisabled)
        if case let .format(format) = items[1].kind {
            #expect(format == .bold)
        } else {
            Issue.record("Expected bold format")
        }
        if case let .button(spec) = items[2].kind {
            #expect(spec.title == "Action")
            #expect(spec.isActive)
            #expect(spec.systemImage == nil)
            #expect(spec.customLabel == nil)
            spec.action()
            #expect(tapped)
        } else {
            Issue.record("Expected text button")
        }
        if case let .button(spec) = items[3].kind {
            #expect(spec.systemImage == "star")
            #expect(spec.customLabel == nil)
        } else {
            Issue.record("Expected symbol button")
        }
        if case let .button(spec) = items[4].kind {
            #expect(spec.customLabel != nil)
        } else {
            Issue.record("Expected custom label button")
        }
        if case let .spacer(minLength) = items[5].kind {
            #expect(minLength == 0)
        } else {
            Issue.record("Expected zero spacer")
        }
        if case let .spacer(minLength) = items[6].kind {
            #expect(minLength == 12)
        } else {
            Issue.record("Expected 12pt spacer")
        }
        if case .divider = items[7].kind {} else {
            Issue.record("Expected divider")
        }
        if case let .pinned(pinnedItems) = items[13].kind {
            #expect(pinnedItems.count == 2)
        } else {
            Issue.record("Expected pinned group")
        }
    }

    @Test func overloadsCoexistWithSwiftUIToolbar() {
        var text = "Hello **world**"
        let binding = Binding(get: { text }, set: { text = $0 })

        let defaultStyled = NativeTextViewWrapper(text: binding)
            .toolbar { editor in
                DefaultFormatting()
                if editor.hasSelection {
                    ToolbarButton("Wrap") {}
                }
            }
        #expect(defaultStyled.toolbarConfiguration != nil)
        #expect(defaultStyled.toolbarConfiguration?.style == nil)

        let customStyled = NativeTextViewWrapper(text: binding)
            .toolbar(style: TestCustomToolbarStyle()) { _ in
                Format(.bold)
            }
        #expect(customStyled.toolbarConfiguration?.style != nil)

        let literalNilStyled = NativeTextViewWrapper(text: binding)
            .toolbar(style: nil) { _ in
                Format(.italic)
            }
        #expect(literalNilStyled.toolbarConfiguration != nil)
        #expect(literalNilStyled.toolbarConfiguration?.style == nil)

        let optionalStyle: any MarkdownToolbarStyle? = nil
        let optionalNilStyled = NativeTextViewWrapper(text: binding)
            .toolbar(style: optionalStyle) { _ in
                Format(.code)
            }
        #expect(optionalNilStyled.toolbarConfiguration != nil)
        #expect(optionalNilStyled.toolbarConfiguration?.style == nil)

        let swiftUIToolbarView: some View = NativeTextViewWrapper(text: binding)
            .toolbar {
                ToolbarItemGroup {
                    Button("Toggle") {}
                }
            }
        _ = swiftUIToolbarView
    }

    @Test func defaultFormattingExpandsDifferentlyForProseAndTableCells() {
        let controller = MarkdownEditorController()
        let proseItems = MarkdownToolbarItem.expandedDefaultFormatting(for: controller)

        #expect(MarkdownToolbarFormat.title.title == "Heading 1")
        #expect(MarkdownToolbarFormat.heading.title == "Heading 2")
        #expect(MarkdownToolbarFormat.subheading.title == "Heading 3")

        let proseFormats = proseItems.compactMap { item -> MarkdownToolbarFormat? in
            if case let .format(format) = item.kind { return format }
            return nil
        }
        #expect(proseFormats == [
            .title, .heading, .subheading,
            .bold, .italic, .strikethrough, .mark, .code,
            .task, .toggleChecklistChecked, .bullet, .numbered, .quote,
            .outdent, .indent, .insertTable, .insertDivider,
        ])

        controller.apply(editing(TableCellFocus(column: 1, row: 1, tableLocation: 0)))

        let dataCellItems = MarkdownToolbarItem.expandedDefaultFormatting(for: controller)
        if case let .badge(address) = dataCellItems.first?.kind {
            #expect(address == "B1")
        } else {
            Issue.record("Expected B1 badge for data cell")
        }
        let cellFormats = dataCellItems.compactMap { item -> MarkdownToolbarFormat? in
            if case let .format(format) = item.kind { return format }
            return nil
        }
        #expect(cellFormats == [.bold, .italic, .code])
        let cellButtons = dataCellItems.compactMap { item -> MarkdownToolbarItem.ButtonSpec? in
            if case let .button(spec) = item.kind { return spec }
            return nil
        }
        #expect(cellButtons.map(\.title) == ["SUM formula", "AVG formula", "COUNT formula", "Insert colon"])
        #expect(cellButtons.map(\.displayText) == ["SUM", "AVG", "COUNT", ":"])
        #expect(cellButtons.allSatisfy { $0.isTextOnly })

        controller.apply(editing(TableCellFocus(column: 0, row: 0, tableLocation: 0)))
        let headerCellItems = MarkdownToolbarItem.expandedDefaultFormatting(for: controller)
        if case .badge = headerCellItems.first?.kind {
            Issue.record("Header row cell should not emit an address badge")
        }
    }

    @Test func activeAnnotationsMatchingAndTableCellGuards() {
        let controller = MarkdownEditorController()
        let context = MarkdownToolbarContext(controller: controller)
        let alpha = MarkdownActiveAnnotation(highlight: .yellowHighlighter, id: "a", range: 2 ..< 6)
        let beta = MarkdownActiveAnnotation(highlight: .blueHighlighter, id: "b", range: 10 ..< 14)
        controller.updateAnnotations([alpha, beta])

        // Boundary carets match inclusively.
        #expect(controller.activeAnnotations(for: NSRange(location: 2, length: 0)) == [alpha])
        #expect(controller.activeAnnotations(for: NSRange(location: 6, length: 0)) == [alpha])
        #expect(controller.activeAnnotations(for: NSRange(location: 7, length: 0)).isEmpty)

        // Half-open range overlap and negative location clamping.
        #expect(controller.activeAnnotations(for: NSRange(location: 6, length: 4)).isEmpty)
        #expect(controller.activeAnnotations(for: NSRange(location: 5, length: 6)) == [alpha, beta])
        let clampedAlpha = MarkdownActiveAnnotation(highlight: .greenHighlighter, id: "zero", range: 0 ..< 3)
        controller.updateAnnotations([clampedAlpha, alpha, beta])
        #expect(controller.activeAnnotations(for: NSRange(location: -5, length: 0)) == [clampedAlpha])
        #expect(controller.activeAnnotations(for: NSRange(location: -5, length: 6)) == [clampedAlpha])
        #expect(context.activeAnnotations == [clampedAlpha])

        // Table cell editing hides active annotations and clears selection.
        controller.apply(editing(TableCellFocus(column: 0, row: 1, tableLocation: 0)))
        #expect(!context.hasSelection)
        #expect(controller.selection == NSRange(location: 0, length: 0))
        #expect(controller.activeAnnotations(for: NSRange(location: 2, length: 3)).isEmpty)
        #expect(context.activeAnnotations.isEmpty)
    }

    @Test func externalToolbarHostRegistrationAndPreMountFlag() {
        let controller = MarkdownEditorController()

        #expect(!controller.hasExternalToolbarHost)
        controller.unregisterExternalToolbarHost()
        #expect(!controller.hasExternalToolbarHost)

        controller.hostsToolbarExternally = true
        #expect(controller.hasExternalToolbarHost)

        controller.registerExternalToolbarHost()
        controller.registerExternalToolbarHost()
        #expect(controller.hasExternalToolbarHost)

        controller.hostsToolbarExternally = false
        #expect(controller.hasExternalToolbarHost)

        controller.unregisterExternalToolbarHost()
        #expect(controller.hasExternalToolbarHost)

        controller.unregisterExternalToolbarHost()
        #expect(!controller.hasExternalToolbarHost)
    }

    @Test func nestedPinnedFlattensAndPreservesSpacers() {
        let controller = MarkdownEditorController()
        let items = build {
            Pinned {
                Pinned {
                    Format(.find)
                }
                Spacer(minLength: 12)
                Format(.dismissKeyboard)
            }
        }
        let partitioned = MarkdownToolbarHostView.partition(items, controller: controller)
        #expect(partitioned.scrollable.isEmpty)
        #expect(partitioned.pinned.count == 3)
        if case let .format(format) = partitioned.pinned[0].kind {
            #expect(format == .find)
        } else {
            Issue.record("Expected nested Pinned find item")
        }
        if case let .spacer(minLength) = partitioned.pinned[1].kind {
            #expect(minLength == 12)
        } else {
            Issue.record("Expected spacer preserved inside Pinned")
        }
        if case let .format(format) = partitioned.pinned[2].kind {
            #expect(format == .dismissKeyboard)
        } else {
            Issue.record("Expected dismissKeyboard inside Pinned")
        }
    }
}

/// A committed session with one table cell being edited.
private func editing(_ cell: TableCellFocus) -> EditorSession {
    EditorSession(table: TableSessionStage(cell: .editing(cell)))
}

#if os(macOS)
    @MainActor
    @Suite("MarkdownToolbar AppKit integration", .serialized)
    struct MarkdownToolbarAppKitTests {
        final class Box { var text: String; init(_ value: String) { text = value } }

        private struct Harness {
            let box: Box
            let controller: MarkdownEditorController
            let scrollView: NSScrollView
            let textView: NativeTextView
            let window: NSWindow

            @MainActor
            func findAll<T: NSView>(_ type: T.Type, in view: NSView) -> [T] {
                var matches: [T] = []
                if let match = view as? T { matches.append(match) }
                for sub in view.subviews {
                    matches.append(contentsOf: findAll(type, in: sub))
                }
                return matches
            }
        }

        /// Types into the grid's last cell and tabs, so the hop has to wait for the table to render again.
        private func tabOutOfAnEditedCell(in grid: TableGridView) throws {
            grid.beginEditing(column: 0, row: 1)
            let editor = try #require(grid.field?.currentEditor() as? NSTextView)
            editor.insertText("!", replacementRange: editor.selectedRange())
            editor.doCommand(by: #selector(NSResponder.insertTab(_:)))
        }

        private func makeHarness(
            _ text: String,
            configuration: MarkdownEditorConfiguration = .default,
            controller: MarkdownEditorController? = nil,
            withToolbar: Bool = true,
        ) async throws -> Harness {
            _ = NSApplication.shared
            let box = Box(text)
            let binding = Binding(get: { box.text }, set: { box.text = $0 })
            let base = NativeTextViewWrapper(
                text: binding,
                configuration: configuration,
                fontName: "Helvetica",
                fontSize: 15,
                controller: controller,
            )
            let root: AnyView = withToolbar
                ? AnyView(base.toolbar(style: TestCustomToolbarStyle()) { _ in
                    DefaultFormatting()
                    Spacer(minLength: 0)
                    Pinned {
                        Format(.find)
                    }
                })
                : AnyView(base)
            let window = NSWindow(
                contentRect: CGRect(x: 0, y: 0, width: 640, height: 360),
                styleMask: [.titled, .resizable],
                backing: .buffered,
                defer: false,
            )
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: root)
            window.orderFrontRegardless()
            try? await Task.sleep(for: .milliseconds(350))

            let content = try #require(window.contentView)
            @MainActor
            func findFirst<T: NSView>(_ type: T.Type, in view: NSView) -> T? {
                if let match = view as? T { return match }
                for sub in view.subviews {
                    if let match = findFirst(type, in: sub) { return match }
                }
                return nil
            }

            let scrollView = try #require(findFirst(ClampedScrollView.self, in: content))
            let textView = try #require(findFirst(NativeTextView.self, in: scrollView))
            let effectiveController = try #require(textView.editorController)
            return Harness(
                box: box,
                controller: effectiveController,
                scrollView: scrollView,
                textView: textView,
                window: window,
            )
        }

        @Test func macOSFocusToolbarOverlayInsetAndExternalSuppression() async throws {
            let controller = MarkdownEditorController()
            let config = MarkdownEditorConfiguration(safeAreaInsets: SafeAreaInsets(bottom: 10))
            let h = try await makeHarness("Hello **world**", configuration: config, controller: controller)
            defer { h.window.close() }

            #expect(!controller.isEditing)
            #expect(!controller.isEditingAnything)
            #expect(h.scrollView.subviews.filter { $0 is NSHostingView<MarkdownToolbarHostView> }.isEmpty)

            h.window.makeFirstResponder(h.textView)
            try? await Task.sleep(for: .milliseconds(250))
            h.scrollView.layoutSubtreeIfNeeded()
            #expect(controller.isEditing)
            #expect(controller.isEditingAnything)
            let hostedBars = h.scrollView.subviews.compactMap { $0 as? NSHostingView<MarkdownToolbarHostView> }
            #expect(hostedBars.count == 1)
            let bar = try #require(hostedBars.first)
            #expect(bar.frame.width > 500)
            #expect(abs(bar.frame.width - (h.scrollView.bounds.width - 24)) < 2)
            let insetWithToolbar = h.textView.toolbarBottomInset
            #expect(insetWithToolbar > 20)

            h.textView.recalcOverscroll(for: h.scrollView)
            #expect(abs(h.scrollView.contentInsets.bottom - (10 + insetWithToolbar)) < 0.5)

            // Updating configuration while already present bumps content without waking presence observers.
            let presenceBefore = controller.toolbarPresenceRevision
            let contentBefore = controller.toolbarContentRevision
            let existingConfig = try #require(controller.toolbarConfiguration)
            controller.setToolbarConfiguration(existingConfig, deferUpdates: false)
            #expect(controller.toolbarPresenceRevision == presenceBefore)
            #expect(controller.toolbarContentRevision > contentBefore)

            // Updating `configuration.safeAreaInsets.bottom` updates `textView.configuration` so recalcOverscroll
            // preserves it.
            let updatedConfig = MarkdownEditorConfiguration(safeAreaInsets: SafeAreaInsets(bottom: 24))
            let binding = Binding(get: { h.box.text }, set: { h.box.text = $0 })
            let host = try #require(h.window.contentView as? NSHostingView<AnyView>)
            host.rootView = AnyView(
                NativeTextViewWrapper(
                    text: binding,
                    configuration: updatedConfig,
                    fontName: "Helvetica",
                    fontSize: 15,
                    controller: controller,
                ).toolbar(style: TestCustomToolbarStyle()) { _ in
                    DefaultFormatting()
                    Spacer(minLength: 0)
                    Pinned { Format(.find) }
                },
            )
            try? await Task.sleep(for: .milliseconds(250))
            let updatedScrollView = h.scrollView
            let updatedTextView = h.textView
            #expect(abs(updatedTextView.configuration.safeAreaInsets.bottom - 24) < 0.5)
            h.window.makeFirstResponder(updatedTextView)
            try? await Task.sleep(for: .milliseconds(200))
            let updatedInset = updatedTextView.toolbarBottomInset
            #expect(updatedInset > 20)
            updatedTextView.recalcOverscroll(for: updatedScrollView)
            #expect(abs(updatedScrollView.contentInsets.bottom - (24 + updatedInset)) < 0.5)

            // Mounting an external host suppresses the built-in overlay and resets inset.
            controller.registerExternalToolbarHost()
            try? await Task.sleep(for: .milliseconds(100))
            #expect(updatedScrollView.subviews.filter { $0 is NSHostingView<MarkdownToolbarHostView> }.isEmpty)
            #expect(updatedTextView.toolbarBottomInset == 0)
            #expect(abs(updatedScrollView.contentInsets.bottom - 24) < 0.5)

            controller.unregisterExternalToolbarHost()
            try? await Task.sleep(for: .milliseconds(100))
            #expect(updatedScrollView.subviews.filter { $0 is NSHostingView<MarkdownToolbarHostView> }.count == 1)

            // Resigning focus clears isEditing and hides the overlay.
            h.window.makeFirstResponder(nil)
            try? await Task.sleep(for: .milliseconds(150))
            #expect(!controller.isEditing)
            #expect(!controller.isEditingAnything)
            #expect(updatedScrollView.subviews.filter { $0 is NSHostingView<MarkdownToolbarHostView> }.isEmpty)
        }

        @Test func fallbackControllerWorksWhenCallerOmitsController() async throws {
            let h = try await makeHarness("No explicit controller", controller: nil)
            defer { h.window.close() }

            #expect(h.controller.toolbarConfiguration != nil)
            h.window.makeFirstResponder(h.textView)
            try? await Task.sleep(for: .milliseconds(250))
            #expect(h.controller.isEditing)
            #expect(h.scrollView.subviews.filter { $0 is NSHostingView<MarkdownToolbarHostView> }.count == 1)
        }

        @Test func failedPendingTableFocusAndRemoveOverlaysClearTransitionState() async throws {
            let doc = "Intro\n\n| a | b |\n|---|---|\n| 1 | 2 |\n\nOutro"
            let controller = MarkdownEditorController()
            let h = try await makeHarness(doc, controller: controller)
            defer { h.window.close() }

            let edited = try #require(h.findAll(TableGridView.self, in: h.textView).first)
            try tabOutOfAnEditedCell(in: edited)
            #expect(controller.isEditingAnything)
            // Typing above the table before it renders again makes the hop stale.
            h.textView.mdReplace(NSRange(location: 0, length: 0), with: "!")
            h.textView.performTableOverlayUpdate()
            #expect(h.textView.session.table.pending == nil)
            #expect(!controller.isEditingAnything)

            let grid = try #require(h.findAll(TableGridView.self, in: h.textView).first)
            grid.beginEditing(column: 0, row: 1)
            try? await Task.sleep(for: .milliseconds(150))
            #expect(controller.tableCell != nil)

            h.textView.removeAllWideTableOverlays()
            #expect(controller.tableCell == nil)
            #expect(!controller.isEditingAnything)
        }

        @Test func controllerSwapDetachesOldAndSeedsNewController() async throws {
            let controllerA = MarkdownEditorController()
            let controllerB = MarkdownEditorController()
            let h = try await makeHarness("Swap test", controller: controllerA)
            defer { h.window.close() }

            h.window.makeFirstResponder(h.textView)
            try? await Task.sleep(for: .milliseconds(200))
            #expect(controllerA.isEditing)
            #expect(controllerA.toolbarConfiguration != nil)

            let host = try #require(h.window.contentView as? NSHostingView<AnyView>)
            let binding = Binding(get: { h.box.text }, set: { h.box.text = $0 })
            host.rootView = AnyView(
                NativeTextViewWrapper(
                    text: binding,
                    fontName: "Helvetica",
                    fontSize: 15,
                    controller: controllerB,
                ).toolbar(style: TestCustomToolbarStyle()) { _ in
                    DefaultFormatting()
                },
            )
            try? await Task.sleep(for: .milliseconds(250))

            #expect(controllerA.textView == nil)
            #expect(controllerA.toolbarConfiguration == nil)
            #expect(!controllerA.isEditing)
            #expect(controllerA.tableCell == nil)
            #expect(controllerB.textView === h.textView)
            #expect(controllerB.toolbarConfiguration != nil)
            #expect(controllerB.isEditing)
        }

        @Test func tableCellBlocksDocumentCommandsAndTracksEditing() async throws {
            let doc = "Intro\n\n| a | b |\n|---|---|\n| 1 | 2 |\n\nOutro"
            let controller = MarkdownEditorController()
            let h = try await makeHarness(doc, controller: controller)
            defer { h.window.close() }

            let grid = try #require(h.findAll(TableGridView.self, in: h.textView).first)
            grid.beginEditing(column: 0, row: 1)
            try? await Task.sleep(for: .milliseconds(200))

            #expect(controller.tableCell == MarkdownEditorController.TableCell(row: 1, column: 0))
            #expect(controller.isEditingAnything)

            let before = h.textView.string
            controller.setBlockStyle(.title)
            controller.checklist(.toggleChecked)
            controller.indent()
            controller.outdent()
            controller.insertTable()
            controller.insertText("LEAK")
            controller.replace(NSRange(location: 0, length: 1), with: "X")
            #expect(h.textView.string == before)

            controller.endEditing()
            try? await Task.sleep(for: .milliseconds(150))
            #expect(!controller.isEditingAnything)
        }

        @Test func rapidDetachThenAttachClearsStaleTableCellAndTransition() async throws {
            let controller = MarkdownEditorController()
            let h = try await makeHarness("| a | b |\n|---|---|\n| 1 | 2 |", controller: controller)
            defer { h.window.close() }

            try #require(h.findAll(TableGridView.self, in: h.textView).first).beginEditing(column: 1, row: 1)
            #expect(controller.tableCell != nil)
            #expect(controller.isEditingAnything)

            controller.detachTextView(h.textView, deferUpdates: true)
            h.textView.removeAllWideTableOverlays()
            controller.attachTextView(h.textView, deferUpdates: true)
            try? await Task.sleep(for: .milliseconds(100))

            #expect(controller.tableCell == nil)
            #expect(!controller.isEditingAnything)
        }

        @Test func deferredRemoveAllWideTableOverlaysSkipsSyncMutationAndDiscardsEdits() async throws {
            let doc = "Intro\n\n| a | b |\n|---|---|\n| 1 | 2 |\n\nOutro"
            let controller = MarkdownEditorController()
            let h = try await makeHarness(doc, controller: controller)
            defer { h.window.close() }

            let grid = try #require(h.findAll(TableGridView.self, in: h.textView).first)
            grid.beginEditing(column: 0, row: 1)
            try? await Task.sleep(for: .milliseconds(150))
            let field = try #require(h.findAll(TableCellField.self, in: grid).first)
            let editor = try #require(field.currentEditor() as? NSTextView)
            editor.insertText("DIRTY", replacementRange: editor.selectedRange())
            #expect(controller.tableCell != nil)

            try #require(h.textView.coordinator).runtime.withDeferredPresentation {
                h.textView.removeAllWideTableOverlays()
            }
            // Deferred: tableCell is not mutated synchronously during view update.
            #expect(controller.tableCell != nil)
            // Stale modified cell text must NOT be committed back to the document.
            #expect(h.textView.string == doc)
            #expect(h.box.text == doc)

            try? await Task.sleep(for: .milliseconds(100))
            #expect(controller.tableCell == nil)
            #expect(!controller.isEditingAnything)
        }

        @Test func caretMovesInPlainProseDoNotInvalidateToolbarItemsObservation() async throws {
            let controller = MarkdownEditorController()
            let h = try await makeHarness("Plain prose line one and line two.", controller: controller)
            defer { h.window.close() }

            let context = MarkdownToolbarContext(controller: controller)
            let config = MarkdownToolbarConfiguration(items: { editor in
                var result: [MarkdownToolbarItem] = []
                if editor.hasSelection {
                    result.append(ToolbarButton("Wrap") {})
                }
                if !editor.activeAnnotations.isEmpty {
                    result.append(ToolbarButton("Annotate") {})
                }
                return result
            }, style: nil)

            let invalidations = OSAllocatedUnfairLock(initialState: 0)
            func observe() {
                withObservationTracking {
                    _ = config.items(context)
                } onChange: {
                    invalidations.withLock { $0 += 1 }
                }
            }

            h.textView.setSelectedRange(NSRange(location: 0, length: 0))
            controller.refreshBlockStyle()
            observe()

            h.textView.setSelectedRange(NSRange(location: 5, length: 0))
            controller.refreshBlockStyle()
            h.textView.setSelectedRange(NSRange(location: 12, length: 0))
            controller.refreshBlockStyle()
            #expect(invalidations.withLock { $0 } == 0)

            h.textView.setSelectedRange(NSRange(location: 0, length: 5))
            controller.refreshBlockStyle()
            #expect(invalidations.withLock { $0 } == 1)
        }

        @Test func hostsToolbarExternallySuppressesBuiltInHostBeforeMount() async throws {
            let controller = MarkdownEditorController()
            controller.hostsToolbarExternally = true
            let h = try await makeHarness("External host flag", controller: controller)
            defer { h.window.close() }

            h.window.makeFirstResponder(h.textView)
            try? await Task.sleep(for: .milliseconds(250))
            #expect(controller.isEditing)
            #expect(h.scrollView.subviews.filter { $0 is NSHostingView<MarkdownToolbarHostView> }.isEmpty)
        }

        @Test func macOSRevealSelectionEdgeAccountsForBottomContentInset() async throws {
            let doc = (1 ... 40).map { "Line \($0)" }.joined(separator: "\n")
            let controller = MarkdownEditorController()
            let h = try await makeHarness(doc, controller: controller)
            defer { h.window.close() }

            h.window.makeFirstResponder(h.textView)
            try? await Task.sleep(for: .milliseconds(250))
            let bottomInset = h.scrollView.contentInsets.bottom
            #expect(bottomInset > 20)

            // Find a character positioned inside the band occluded by the bottom inset.
            let ns = h.textView.string as NSString
            let cv = h.scrollView.contentView
            cv.scroll(to: CGPoint(x: 0, y: 0))
            h.scrollView.reflectScrolledClipView(cv)
            if let tlm = h.textView.textLayoutManager {
                tlm.ensureLayout(for: tlm.documentRange)
            }
            let viewportHeight = cv.bounds.height
            let occludedY = viewportHeight - bottomInset * 0.5
            let targetChar = h.textView.characterIndexForInsertion(at: CGPoint(x: 24, y: occludedY))
            #expect(targetChar < ns.length)

            h.textView.setSelectedRange(NSRange(location: targetChar, length: 0))
            h.textView.revealSelectionEdge()
            let tlm = try #require(h.textView.textLayoutManager)
            let caretLocation = try #require(tlm.textContentManager?.location(
                tlm.documentRange.location,
                offsetBy: targetChar,
            ))
            let segmentRange = NSTextRange(location: caretLocation)
            tlm.ensureLayout(for: segmentRange)
            var caretRect: CGRect?
            tlm
                .enumerateTextSegments(in: segmentRange, type: .standard,
                                       options: [.upstreamAffinity])
                { _, rect, _, _ in
                    caretRect = rect
                    return false
                }
            let caretBottom = try #require(caretRect).maxY + h.textView.textContainerInset.height + h.textView.frame
                .origin.y
            let visibleBottom = cv.bounds.origin.y + cv.bounds.height - h.scrollView.contentInsets.bottom
            #expect(cv.bounds.origin.y > 0)
            #expect(caretBottom <= visibleBottom + 0.5)
        }

        @Test func externalToolbarSwapAndUnmountUpdateHostCounts() async {
            _ = NSApplication.shared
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

            let window = NSWindow(
                contentRect: CGRect(x: 0, y: 0, width: 320, height: 120),
                styleMask: [.titled],
                backing: .buffered,
                defer: false,
            )
            window.isReleasedWhenClosed = false
            defer { window.close() }

            let host = NSHostingView(rootView: AnyView(MarkdownToolbar(controller: controllerA)))
            window.contentView = host
            window.orderFrontRegardless()
            try? await Task.sleep(for: .milliseconds(150))
            #expect(controllerA.externalToolbarHostCount == 1)
            #expect(controllerB.externalToolbarHostCount == 0)

            host.rootView = AnyView(MarkdownToolbar(controller: controllerB))
            try? await Task.sleep(for: .milliseconds(150))
            #expect(controllerA.externalToolbarHostCount == 0)
            #expect(controllerB.externalToolbarHostCount == 1)

            host.rootView = AnyView(EmptyView())
            try? await Task.sleep(for: .milliseconds(150))
            #expect(controllerA.externalToolbarHostCount == 0)
            #expect(controllerB.externalToolbarHostCount == 0)
        }

        @Test func hostedToolbarHostViewDoesNotReevaluateItemsOnProseCaretMoves() async throws {
            _ = NSApplication.shared
            let controller = MarkdownEditorController()
            let box = Box("Plain prose line one and line two.")
            let binding = Binding(get: { box.text }, set: { box.text = $0 })
            var invocations = 0
            func recordInvocation() -> [MarkdownToolbarItem] {
                invocations += 1
                return []
            }
            let root = NativeTextViewWrapper(
                text: binding,
                fontName: "Helvetica",
                fontSize: 15,
                controller: controller,
            )
            .toolbar { editor in
                recordInvocation()
                DefaultFormatting()
                if editor.hasSelection {
                    ToolbarButton("Wrap") {}
                }
                if !editor.activeAnnotations.isEmpty {
                    ToolbarButton("Annotate") {}
                }
            }
            let window = NSWindow(
                contentRect: CGRect(x: 0, y: 0, width: 640, height: 360),
                styleMask: [.titled, .resizable],
                backing: .buffered,
                defer: false,
            )
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: root)
            window.orderFrontRegardless()
            defer { window.close() }
            try? await Task.sleep(for: .milliseconds(300))

            let content = try #require(window.contentView)
            @MainActor
            func findFirst<T: NSView>(_ type: T.Type, in view: NSView) -> T? {
                if let match = view as? T { return match }
                for sub in view.subviews {
                    if let match = findFirst(type, in: sub) { return match }
                }
                return nil
            }
            let scrollView = try #require(findFirst(ClampedScrollView.self, in: content))
            let textView = try #require(findFirst(NativeTextView.self, in: scrollView))

            window.makeFirstResponder(textView)
            try? await Task.sleep(for: .milliseconds(250))
            scrollView.layoutSubtreeIfNeeded()
            #expect(scrollView.subviews.filter { $0 is NSHostingView<MarkdownToolbarHostView> }.count == 1)

            let baselineInvocations = invocations
            #expect(baselineInvocations >= 1)

            textView.setSelectedRange(NSRange(location: 5, length: 0))
            controller.refreshBlockStyle()
            textView.setSelectedRange(NSRange(location: 12, length: 0))
            controller.refreshBlockStyle()
            textView.setSelectedRange(NSRange(location: 20, length: 0))
            controller.refreshBlockStyle()
            try? await Task.sleep(for: .milliseconds(150))
            #expect(invocations == baselineInvocations)

            textView.setSelectedRange(NSRange(location: 0, length: 5))
            controller.refreshBlockStyle()
            try? await Task.sleep(for: .milliseconds(150))
            #expect(invocations > baselineInvocations)
        }

        @Test func appearanceChangePreservesDirtyTableEditAndDocSwitchDiscards() async throws {
            let doc = "Intro\n\n| a | b |\n|---|---|\n| 1 | 2 |\n\nOutro"
            let controller = MarkdownEditorController()
            let h = try await makeHarness(doc, controller: controller)
            defer { h.window.close() }
            let host = try #require(h.window.contentView as? NSHostingView<AnyView>)
            let binding = Binding(get: { h.box.text }, set: { h.box.text = $0 })

            let grid = try #require(h.findAll(TableGridView.self, in: h.textView).first)
            grid.beginEditing(column: 0, row: 1)
            try? await Task.sleep(for: .milliseconds(150))
            let field = try #require(grid.field)
            let editor = try #require(field.currentEditor() as? NSTextView)
            editor.insertText("DIRTY", replacementRange: editor.selectedRange())

            var updatedConfig = MarkdownEditorConfiguration()
            updatedConfig.appearanceRevision = "rev-2"
            host.rootView = AnyView(
                NativeTextViewWrapper(
                    text: binding,
                    configuration: updatedConfig,
                    fontName: "Helvetica",
                    fontSize: 15,
                    documentId: "default",
                    controller: controller,
                ).toolbar(style: TestCustomToolbarStyle()) { _ in
                    DefaultFormatting()
                },
            )
            try? await Task.sleep(for: .milliseconds(250))
            #expect(h.textView.string.contains("DIRTY"))
            #expect(h.box.text.contains("DIRTY"))

            let gridAfter = try #require(h.findAll(TableGridView.self, in: h.textView).first)
            gridAfter.beginEditing(column: 0, row: 1)
            try? await Task.sleep(for: .milliseconds(150))
            let fieldAfter = try #require(gridAfter.field)
            let editorAfter = try #require(fieldAfter.currentEditor() as? NSTextView)
            editorAfter.insertText("DISCARDED", replacementRange: editorAfter.selectedRange())

            h.box.text = "Fresh document"
            host.rootView = AnyView(
                NativeTextViewWrapper(
                    text: binding,
                    configuration: updatedConfig,
                    fontName: "Helvetica",
                    fontSize: 15,
                    documentId: "doc-2",
                    controller: controller,
                ).toolbar(style: TestCustomToolbarStyle()) { _ in
                    DefaultFormatting()
                },
            )
            try? await Task.sleep(for: .milliseconds(250))
            #expect(h.textView.string == "Fresh document")
            #expect(controller.tableCell == nil)
        }

        @Test func boundTextShrinkTearsDownOutOfBoundsCellCleanly() async throws {
            let largeDoc = "Intro\n\n| a | b | c |\n|---|---|---|\n| 1 | 2 | 3 |\n| 4 | 5 | 6 |\n\nOutro"
            let smallDoc = "Intro\n\n| a | b |\n|---|---|\n| 1 | 2 |\n\nOutro"
            let controller = MarkdownEditorController()
            let h = try await makeHarness(largeDoc, controller: controller)
            defer { h.window.close() }
            let host = try #require(h.window.contentView as? NSHostingView<AnyView>)
            let binding = Binding(get: { h.box.text }, set: { h.box.text = $0 })

            let grid = try #require(h.findAll(TableGridView.self, in: h.textView).first)
            grid.beginEditing(column: 2, row: 2)
            try? await Task.sleep(for: .milliseconds(150))
            #expect(controller.tableCell == MarkdownEditorController.TableCell(row: 2, column: 2))

            h.box.text = smallDoc
            host.rootView = AnyView(
                NativeTextViewWrapper(
                    text: binding,
                    fontName: "Helvetica",
                    fontSize: 15,
                    documentId: "default",
                    controller: controller,
                ).toolbar(style: TestCustomToolbarStyle()) { _ in
                    DefaultFormatting()
                },
            )
            try? await Task.sleep(for: .milliseconds(250))
            h.textView.display()
            #expect(controller.tableCell == nil)
        }

        @Test func controllerSwapWhileEditingTableCellPreservesSession() async throws {
            let doc = "Intro\n\n| a | b |\n|---|---|\n| 1 | 2 |\n\nOutro"
            let controllerA = MarkdownEditorController()
            let controllerB = MarkdownEditorController()
            let h = try await makeHarness(doc, controller: controllerA)
            defer { h.window.close() }
            let host = try #require(h.window.contentView as? NSHostingView<AnyView>)
            let binding = Binding(get: { h.box.text }, set: { h.box.text = $0 })

            let grid = try #require(h.findAll(TableGridView.self, in: h.textView).first)
            grid.beginEditing(column: 0, row: 1)
            try? await Task.sleep(for: .milliseconds(150))
            #expect(controllerA.tableCell == MarkdownEditorController.TableCell(row: 1, column: 0))

            host.rootView = AnyView(
                NativeTextViewWrapper(
                    text: binding,
                    fontName: "Helvetica",
                    fontSize: 15,
                    documentId: "default",
                    controller: controllerB,
                ).toolbar(style: TestCustomToolbarStyle()) { _ in
                    DefaultFormatting()
                },
            )
            try? await Task.sleep(for: .milliseconds(250))
            #expect(controllerA.tableCell == nil)
            #expect(!controllerA.isEditingAnything)
            #expect(controllerB.tableCell == MarkdownEditorController.TableCell(row: 1, column: 0))
            #expect(controllerB.isEditingAnything)

            let before = h.textView.string
            controllerB.setBlockStyle(.title)
            controllerB.insertText("LEAK")
            #expect(h.textView.string == before)
        }

        @Test func endEditingCancelsPendingTableFocusAndTransitionGuardsCommands() async throws {
            let doc = "Intro\n\n| a | b |\n|---|---|\n| 1 | 2 |\n\nOutro"
            let controller = MarkdownEditorController()
            let h = try await makeHarness(doc, controller: controller)
            defer { h.window.close() }

            h.textView.setSelectedRange(NSRange(location: 0, length: 5))
            try tabOutOfAnEditedCell(in: #require(h.findAll(TableGridView.self, in: h.textView).first))
            #expect(h.textView.session.table.pending != nil)
            let before = h.textView.string
            controller.toggle(.bold)
            controller.setBlockStyle(.title)
            controller.insertText("LEAK")
            #expect(h.textView.string == before)
            #expect(!controller.hasSelection)

            controller.endEditing()
            #expect(h.textView.session.table.pending == nil)
            h.textView.performTableOverlayUpdate()
            #expect(controller.tableCell == nil)
            #expect(!controller.isEditingAnything)
        }

        @Test func conditionalSelectionBarUpdatesHeightAndBottomInset() async throws {
            _ = NSApplication.shared
            let controller = MarkdownEditorController()
            let box = Box("Hello world")
            let binding = Binding(get: { box.text }, set: { box.text = $0 })
            let root = NativeTextViewWrapper(
                text: binding,
                fontName: "Helvetica",
                fontSize: 15,
                controller: controller,
            )
            .toolbar { editor in
                if editor.hasSelection {
                    Format(.bold)
                }
            }
            let window = NSWindow(
                contentRect: CGRect(x: 0, y: 0, width: 640, height: 360),
                styleMask: [.titled, .resizable],
                backing: .buffered,
                defer: false,
            )
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: root)
            window.orderFrontRegardless()
            defer { window.close() }
            try? await Task.sleep(for: .milliseconds(300))

            let content = try #require(window.contentView)
            @MainActor
            func findFirst<T: NSView>(_ type: T.Type, in view: NSView) -> T? {
                if let match = view as? T { return match }
                for sub in view.subviews {
                    if let match = findFirst(type, in: sub) { return match }
                }
                return nil
            }
            let scrollView = try #require(findFirst(ClampedScrollView.self, in: content))
            let textView = try #require(findFirst(NativeTextView.self, in: scrollView))

            window.makeFirstResponder(textView)
            textView.setSelectedRange(NSRange(location: 0, length: 0))
            controller.refreshBlockStyle()
            try? await Task.sleep(for: .milliseconds(250))
            #expect(textView.toolbarBottomInset == 0)

            textView.setSelectedRange(NSRange(location: 0, length: 5))
            controller.refreshBlockStyle()
            try? await Task.sleep(for: .milliseconds(250))
            #expect(textView.toolbarBottomInset > 20)
            let bar = try #require(scrollView.subviews.compactMap { $0 as? NSHostingView<MarkdownToolbarHostView> }
                .first)
            #expect(!bar.isHidden)
            #expect(bar.frame.height > 20)

            textView.setSelectedRange(NSRange(location: 0, length: 0))
            controller.refreshBlockStyle()
            try? await Task.sleep(for: .milliseconds(250))
            #expect(textView.toolbarBottomInset == 0)
            #expect(bar.isHidden)
        }

        @Test func zeroOverscrollBottomLineRevealClearsBuiltInBar() async throws {
            let doc = (1 ... 45).map { "Line \($0)" }.joined(separator: "\n")
            let config = MarkdownEditorConfiguration(
                overscroll: OverscrollPolicy(percent: 0, maxPoints: 0, minPoints: 0),
            )
            let controller = MarkdownEditorController()
            let h = try await makeHarness(doc, configuration: config, controller: controller)
            defer { h.window.close() }

            h.window.makeFirstResponder(h.textView)
            try? await Task.sleep(for: .milliseconds(250))
            let bottomInset = h.scrollView.contentInsets.bottom
            #expect(bottomInset > 20)

            let endLocation = (h.textView.string as NSString).length
            h.textView.setSelectedRange(NSRange(location: endLocation, length: 0))
            h.textView.revealSelectionEdge()
            (h.scrollView as? ClampedScrollView)?.clampToInsets()

            let cv = h.scrollView.contentView
            let tlm = try #require(h.textView.textLayoutManager)
            let caretLocation = try #require(tlm.textContentManager?.location(
                tlm.documentRange.location,
                offsetBy: endLocation,
            ))
            let segmentRange = NSTextRange(location: caretLocation)
            tlm.ensureLayout(for: segmentRange)
            var caretRect: CGRect?
            tlm
                .enumerateTextSegments(in: segmentRange, type: .standard,
                                       options: [.upstreamAffinity])
                { _, rect, _, _ in
                    caretRect = rect
                    return false
                }
            let caretBottom = try #require(caretRect).maxY + h.textView.textContainerInset.height + h.textView.frame
                .origin.y
            let visibleBottom = cv.bounds.origin.y + cv.bounds.height - bottomInset
            #expect(caretBottom <= visibleBottom + 0.5)
        }

        @Test func tableCellSelectionMoveRefreshesInlineStyles() async throws {
            let doc = "Intro\n\n| **bold** plain | b |\n|---|---|\n| 1 | 2 |\n\nOutro"
            let controller = MarkdownEditorController()
            let h = try await makeHarness(doc, controller: controller)
            defer { h.window.close() }

            let grid = try #require(h.findAll(TableGridView.self, in: h.textView).first)
            grid.beginEditing(column: 0, row: 0)
            try? await Task.sleep(for: .milliseconds(150))
            let field = try #require(grid.field)
            let editor = try #require(field.currentEditor() as? NSTextView)

            editor.setSelectedRange(NSRange(location: 3, length: 0))
            try? await Task.sleep(for: .milliseconds(100))
            #expect(controller.currentInlineStyles.contains(.bold))

            editor.setSelectedRange(NSRange(location: 11, length: 0))
            try? await Task.sleep(for: .milliseconds(100))
            #expect(!controller.currentInlineStyles.contains(.bold))
        }

        @Test func detachedControllerClearsAnnotationsAndAttachedClampsToDocLength() async throws {
            let controller = MarkdownEditorController()
            let h = try await makeHarness("Hi", controller: controller)
            defer { h.window.close() }

            controller.updateAnnotations([
                MarkdownActiveAnnotation(highlight: .yellowHighlighter, id: "in", range: 0 ..< 2),
                MarkdownActiveAnnotation(highlight: .blueHighlighter, id: "oob", range: 10 ..< 20),
            ])
            #expect(controller.activeAnnotations(for: NSRange(location: 0, length: 20))
                .map(\.id) == [AnyHashable("in")])

            controller.detachTextView(h.textView, deferUpdates: false)
            #expect(controller.activeAnnotations.isEmpty)
            #expect(controller.activeAnnotations(for: NSRange(location: 0, length: 5)).isEmpty)
        }

        @Test func fallbackControllerDetachesWhenRemovedOrReplaced() async throws {
            let h = try await makeHarness("Fallback detach test", controller: nil)
            defer { h.window.close() }
            let oldFallback = h.controller
            #expect(oldFallback.textView === h.textView)

            let explicit = MarkdownEditorController()
            let host = try #require(h.window.contentView as? NSHostingView<AnyView>)
            let binding = Binding(get: { h.box.text }, set: { h.box.text = $0 })
            host.rootView = AnyView(
                NativeTextViewWrapper(
                    text: binding,
                    fontName: "Helvetica",
                    fontSize: 15,
                    controller: explicit,
                ).toolbar(style: TestCustomToolbarStyle()) { _ in
                    DefaultFormatting()
                },
            )
            try? await Task.sleep(for: .milliseconds(250))
            #expect(oldFallback.textView == nil)
            #expect(oldFallback.toolbarConfiguration == nil)
            #expect(explicit.textView === h.textView)
        }

        @Test func tableCellStartedAfterDeferredAttachSurvivesStateSync() async throws {
            let controller = MarkdownEditorController()
            let h = try await makeHarness("| a | b |\n|---|---|\n| 1 | 2 |", controller: controller)
            defer { h.window.close() }

            controller.detachTextView(h.textView, deferUpdates: true)
            controller.attachTextView(h.textView, deferUpdates: true)
            try #require(h.findAll(TableGridView.self, in: h.textView).first).beginEditing(column: 1, row: 1)

            try? await Task.sleep(for: .milliseconds(100))
            #expect(controller.tableCell == MarkdownEditorController.TableCell(row: 1, column: 1))
            #expect(controller.isEditingAnything)
        }

        @Test func simultaneousDocSwitchAndAppearanceChangeLoadsIncomingWithoutDirtyWrite() async throws {
            _ = NSApplication.shared
            let doc = "Intro\n\n| a | b |\n|---|---|\n| 1 | 2 |\n\nOutro"
            let controller = MarkdownEditorController()
            let box = Box(doc)
            var dirtyWrites: [String] = []
            let binding = Binding(get: { box.text }, set: { next in
                if next.contains("DIRTY") { dirtyWrites.append(next) }
                box.text = next
            })
            let window = NSWindow(
                contentRect: CGRect(x: 0, y: 0, width: 640, height: 360),
                styleMask: [.titled, .resizable],
                backing: .buffered,
                defer: false,
            )
            window.isReleasedWhenClosed = false
            let host = NSHostingView(rootView: AnyView(
                NativeTextViewWrapper(
                    text: binding,
                    fontName: "Helvetica",
                    fontSize: 15,
                    documentId: "doc-1",
                    controller: controller,
                )
                .toolbar(style: TestCustomToolbarStyle()) { _ in DefaultFormatting() },
            ))
            window.contentView = host
            window.orderFrontRegardless()
            defer { window.close() }
            try? await Task.sleep(for: .milliseconds(300))

            @MainActor
            func findFirst<T: NSView>(_ type: T.Type, in view: NSView) -> T? {
                if let match = view as? T { return match }
                for sub in view.subviews {
                    if let match = findFirst(type, in: sub) { return match }
                }
                return nil
            }
            let textView = try #require(findFirst(NativeTextView.self, in: host))
            let grid = try #require(findFirst(TableGridView.self, in: textView))
            grid.beginEditing(column: 0, row: 1)
            try? await Task.sleep(for: .milliseconds(150))
            let editor = try #require(grid.field?.currentEditor() as? NSTextView)
            editor.insertText("DIRTY", replacementRange: editor.selectedRange())

            var updatedConfig = MarkdownEditorConfiguration()
            updatedConfig.appearanceRevision = "rev-2"
            box.text = "Incoming doc"
            host.rootView = AnyView(
                NativeTextViewWrapper(
                    text: binding,
                    configuration: updatedConfig,
                    fontName: "Helvetica",
                    fontSize: 15,
                    documentId: "doc-2",
                    controller: controller,
                )
                .toolbar(style: TestCustomToolbarStyle()) { _ in DefaultFormatting() },
            )
            try? await Task.sleep(for: .milliseconds(250))
            #expect(textView.string == "Incoming doc")
            #expect(dirtyWrites.isEmpty)
            #expect(controller.tableCell == nil)
        }

        @Test func simultaneousExternalTextAndAppearanceChangePrefersIncomingText() async throws {
            _ = NSApplication.shared
            let doc = "Intro\n\n| a | b |\n|---|---|\n| 1 | 2 |\n\nOutro"
            let controller = MarkdownEditorController()
            let box = Box(doc)
            var dirtyWrites: [String] = []
            let binding = Binding(get: { box.text }, set: { next in
                if next.contains("DIRTY") { dirtyWrites.append(next) }
                box.text = next
            })
            let window = NSWindow(
                contentRect: CGRect(x: 0, y: 0, width: 640, height: 360),
                styleMask: [.titled, .resizable],
                backing: .buffered,
                defer: false,
            )
            window.isReleasedWhenClosed = false
            let host = NSHostingView(rootView: AnyView(
                NativeTextViewWrapper(
                    text: binding,
                    fontName: "Helvetica",
                    fontSize: 15,
                    documentId: "doc-1",
                    controller: controller,
                )
                .toolbar(style: TestCustomToolbarStyle()) { _ in DefaultFormatting() },
            ))
            window.contentView = host
            window.orderFrontRegardless()
            defer { window.close() }
            try? await Task.sleep(for: .milliseconds(300))

            @MainActor
            func findFirst<T: NSView>(_ type: T.Type, in view: NSView) -> T? {
                if let match = view as? T { return match }
                for sub in view.subviews {
                    if let match = findFirst(type, in: sub) { return match }
                }
                return nil
            }
            let textView = try #require(findFirst(NativeTextView.self, in: host))
            let grid = try #require(findFirst(TableGridView.self, in: textView))
            grid.beginEditing(column: 0, row: 1)
            try? await Task.sleep(for: .milliseconds(150))
            let editor = try #require(grid.field?.currentEditor() as? NSTextView)
            editor.insertText("DIRTY", replacementRange: editor.selectedRange())

            var updatedConfig = MarkdownEditorConfiguration()
            updatedConfig.appearanceRevision = "rev-2"
            box.text = "External replacement"
            host.rootView = AnyView(
                NativeTextViewWrapper(
                    text: binding,
                    configuration: updatedConfig,
                    fontName: "Helvetica",
                    fontSize: 15,
                    documentId: "doc-1",
                    controller: controller,
                )
                .toolbar(style: TestCustomToolbarStyle()) { _ in DefaultFormatting() },
            )
            try? await Task.sleep(for: .milliseconds(250))
            #expect(textView.string == "External replacement")
            #expect(dirtyWrites.isEmpty)
            #expect(controller.tableCell == nil)
        }

        @Test func sameDocumentAppearanceChangeCommitsOnceAndUndoRestoresOriginal() async throws {
            _ = NSApplication.shared
            let doc = "Intro\n\n| a | b |\n|---|---|\n| 1 | 2 |\n\nOutro"
            let controller = MarkdownEditorController()
            let box = Box(doc)
            var writes: [String] = []
            let binding = Binding(get: { box.text }, set: { next in
                writes.append(next)
                box.text = next
            })
            let window = NSWindow(
                contentRect: CGRect(x: 0, y: 0, width: 640, height: 360),
                styleMask: [.titled, .resizable],
                backing: .buffered,
                defer: false,
            )
            window.isReleasedWhenClosed = false
            let host = NSHostingView(rootView: AnyView(
                NativeTextViewWrapper(
                    text: binding,
                    fontName: "Helvetica",
                    fontSize: 15,
                    documentId: "doc-1",
                    controller: controller,
                )
                .toolbar(style: TestCustomToolbarStyle()) { _ in DefaultFormatting() },
            ))
            window.contentView = host
            window.orderFrontRegardless()
            defer { window.close() }
            try? await Task.sleep(for: .milliseconds(300))

            @MainActor
            func findFirst<T: NSView>(_ type: T.Type, in view: NSView) -> T? {
                if let match = view as? T { return match }
                for sub in view.subviews {
                    if let match = findFirst(type, in: sub) { return match }
                }
                return nil
            }
            let textView = try #require(findFirst(NativeTextView.self, in: host))
            let grid = try #require(findFirst(TableGridView.self, in: textView))
            grid.beginEditing(column: 0, row: 1)
            try? await Task.sleep(for: .milliseconds(150))
            writes.removeAll()
            let editor = try #require(grid.field?.currentEditor() as? NSTextView)
            editor.insertText("DIRTY", replacementRange: editor.selectedRange())

            var updatedConfig = MarkdownEditorConfiguration()
            updatedConfig.appearanceRevision = "rev-2"
            host.rootView = AnyView(
                NativeTextViewWrapper(
                    text: binding,
                    configuration: updatedConfig,
                    fontName: "Helvetica",
                    fontSize: 15,
                    documentId: "doc-1",
                    controller: controller,
                )
                .toolbar(style: TestCustomToolbarStyle()) { _ in DefaultFormatting() },
            )
            try? await Task.sleep(for: .milliseconds(250))
            #expect(writes.count == 1)
            #expect(writes.first?.contains("DIRTY") == true)
            #expect(textView.string.contains("DIRTY"))

            textView.undoManager?.undo()
            try? await Task.sleep(for: .milliseconds(150))
            #expect(textView.string == doc)
        }

        @Test func deferredClearFollowedByEndEditingClearsTableCellImmediatelyAndAfterFlush() async throws {
            let doc = "Intro\n\n| a | b |\n|---|---|\n| 1 | 2 |\n\nOutro"
            let controller = MarkdownEditorController()
            let h = try await makeHarness(doc, controller: controller)
            defer { h.window.close() }

            let grid = try #require(h.findAll(TableGridView.self, in: h.textView).first)
            grid.beginEditing(column: 0, row: 1)
            try? await Task.sleep(for: .milliseconds(150))
            #expect(controller.tableCell != nil)

            try #require(h.textView.coordinator).runtime.withDeferredPresentation { h.textView.sendTable(.dismiss) }
            #expect(controller.tableCell != nil)
            controller.endEditing()
            #expect(controller.tableCell == nil)
            #expect(!controller.isEditingAnything)

            try? await Task.sleep(for: .milliseconds(100))
            #expect(controller.tableCell == nil)
            #expect(!controller.isEditingAnything)
        }

        @Test func isEditingTableCellObservationFiresWhenLeavingActiveCell() async throws {
            let doc = "Intro\n\n| a | b |\n|---|---|\n| 1 | 2 |\n\nOutro"
            let controller = MarkdownEditorController()
            let h = try await makeHarness(doc, controller: controller)
            defer { h.window.close() }

            let grid = try #require(h.findAll(TableGridView.self, in: h.textView).first)
            grid.beginEditing(column: 0, row: 1)
            try? await Task.sleep(for: .milliseconds(150))

            let changes = OSAllocatedUnfairLock(initialState: 0)
            withObservationTracking {
                _ = controller.isEditingTableCell
            } onChange: {
                changes.withLock { $0 += 1 }
            }

            controller.endEditing()
            #expect(!controller.isEditingTableCell)
            #expect(changes.withLock { $0 } == 1)
        }

        @Test func simultaneousFontAndAppearanceChangePreservesDirtyTableEdit() async throws {
            _ = NSApplication.shared
            let doc = "Intro\n\n| a | b |\n|---|---|\n| 1 | 2 |\n\nOutro"
            let controller = MarkdownEditorController()
            let box = Box(doc)
            var writes: [String] = []
            let binding = Binding(get: { box.text }, set: { next in
                writes.append(next)
                box.text = next
            })
            let window = NSWindow(
                contentRect: CGRect(x: 0, y: 0, width: 640, height: 360),
                styleMask: [.titled, .resizable],
                backing: .buffered,
                defer: false,
            )
            window.isReleasedWhenClosed = false
            let host = NSHostingView(rootView: AnyView(
                NativeTextViewWrapper(
                    text: binding,
                    fontName: "Helvetica",
                    fontSize: 15,
                    documentId: "doc-1",
                    controller: controller,
                )
                .toolbar(style: TestCustomToolbarStyle()) { _ in DefaultFormatting() },
            ))
            window.contentView = host
            window.orderFrontRegardless()
            defer { window.close() }
            try? await Task.sleep(for: .milliseconds(300))

            @MainActor
            func findFirst<T: NSView>(_ type: T.Type, in view: NSView) -> T? {
                if let match = view as? T { return match }
                for sub in view.subviews {
                    if let match = findFirst(type, in: sub) { return match }
                }
                return nil
            }
            let textView = try #require(findFirst(NativeTextView.self, in: host))
            let grid = try #require(findFirst(TableGridView.self, in: textView))
            grid.beginEditing(column: 0, row: 1)
            try? await Task.sleep(for: .milliseconds(150))
            writes.removeAll()
            let editor = try #require(grid.field?.currentEditor() as? NSTextView)
            editor.insertText("DIRTY", replacementRange: editor.selectedRange())

            var updatedConfig = MarkdownEditorConfiguration()
            updatedConfig.appearanceRevision = "rev-2"
            host.rootView = AnyView(
                NativeTextViewWrapper(
                    text: binding,
                    configuration: updatedConfig,
                    fontName: "Helvetica",
                    fontSize: 16,
                    documentId: "doc-1",
                    controller: controller,
                )
                .toolbar(style: TestCustomToolbarStyle()) { _ in DefaultFormatting() },
            )
            try? await Task.sleep(for: .milliseconds(250))
            #expect(textView.string.contains("DIRTY"))
            #expect(writes.count == 1)
            #expect(writes.first?.contains("DIRTY") == true)

            host.rootView = AnyView(
                NativeTextViewWrapper(
                    text: binding,
                    configuration: updatedConfig,
                    fontName: "Helvetica",
                    fontSize: 16,
                    documentId: "doc-1",
                    controller: controller,
                )
                .toolbar(style: TestCustomToolbarStyle()) { _ in DefaultFormatting() },
            )
            try? await Task.sleep(for: .milliseconds(150))
            #expect(textView.string.contains("DIRTY"))
            #expect(box.text.contains("DIRTY"))
            #expect(writes.count == 1)
        }

        @Test func deferredPublishDoesNotOverwriteNewerLiveBinding() async throws {
            _ = NSApplication.shared
            let doc = "Intro\n\n| a | b |\n|---|---|\n| 1 | 2 |\n\nOutro"
            let controller = MarkdownEditorController()
            let box = Box(doc)
            let binding = Binding(get: { box.text }, set: { box.text = $0 })
            let window = NSWindow(
                contentRect: CGRect(x: 0, y: 0, width: 640, height: 360),
                styleMask: [.titled, .resizable],
                backing: .buffered,
                defer: false,
            )
            window.isReleasedWhenClosed = false
            let host = NSHostingView(rootView: AnyView(
                NativeTextViewWrapper(
                    text: binding,
                    fontName: "Helvetica",
                    fontSize: 15,
                    documentId: "doc-1",
                    controller: controller,
                )
                .toolbar(style: TestCustomToolbarStyle()) { _ in DefaultFormatting() },
            ))
            window.contentView = host
            window.orderFrontRegardless()
            defer { window.close() }
            try? await Task.sleep(for: .milliseconds(300))

            @MainActor
            func findFirst<T: NSView>(_ type: T.Type, in view: NSView) -> T? {
                if let match = view as? T { return match }
                for sub in view.subviews {
                    if let match = findFirst(type, in: sub) { return match }
                }
                return nil
            }
            let textView = try #require(findFirst(NativeTextView.self, in: host))
            let grid = try #require(findFirst(TableGridView.self, in: textView))
            grid.beginEditing(column: 0, row: 1)
            try? await Task.sleep(for: .milliseconds(150))
            let editor = try #require(grid.field?.currentEditor() as? NSTextView)
            editor.insertText("STALE", replacementRange: editor.selectedRange())

            var updatedConfig = MarkdownEditorConfiguration()
            updatedConfig.appearanceRevision = "rev-2"
            host.rootView = AnyView(
                NativeTextViewWrapper(
                    text: binding,
                    configuration: updatedConfig,
                    fontName: "Helvetica",
                    fontSize: 15,
                    documentId: "doc-1",
                    controller: controller,
                )
                .toolbar(style: TestCustomToolbarStyle()) { _ in DefaultFormatting() },
            )
            host.layoutSubtreeIfNeeded()
            #expect(textView.string.contains("STALE"))
            #expect(!box.text.contains("STALE"))

            box.text = "EXTERNAL"
            try? await Task.sleep(for: .milliseconds(250))
            #expect(box.text == "EXTERNAL")
        }

        @Test func subsequentFontOnlyUpdatePreservesPendingAppearanceEdit() async throws {
            _ = NSApplication.shared
            let doc = "Intro\n\n| a | b |\n|---|---|\n| 1 | 2 |\n\nOutro"
            let controller = MarkdownEditorController()
            let box = Box(doc)
            var writes: [String] = []
            let binding = Binding(get: { box.text }, set: { next in
                writes.append(next)
                box.text = next
            })
            let window = NSWindow(
                contentRect: CGRect(x: 0, y: 0, width: 640, height: 360),
                styleMask: [.titled, .resizable],
                backing: .buffered,
                defer: false,
            )
            window.isReleasedWhenClosed = false
            let host = NSHostingView(rootView: AnyView(
                NativeTextViewWrapper(
                    text: binding,
                    fontName: "Helvetica",
                    fontSize: 15,
                    documentId: "doc-1",
                    controller: controller,
                )
                .toolbar(style: TestCustomToolbarStyle()) { _ in DefaultFormatting() },
            ))
            window.contentView = host
            window.orderFrontRegardless()
            defer { window.close() }
            try? await Task.sleep(for: .milliseconds(300))

            @MainActor
            func findFirst<T: NSView>(_ type: T.Type, in view: NSView) -> T? {
                if let match = view as? T { return match }
                for sub in view.subviews {
                    if let match = findFirst(type, in: sub) { return match }
                }
                return nil
            }
            let textView = try #require(findFirst(NativeTextView.self, in: host))
            let grid = try #require(findFirst(TableGridView.self, in: textView))
            grid.beginEditing(column: 0, row: 1)
            try? await Task.sleep(for: .milliseconds(150))
            writes.removeAll()
            let editor = try #require(grid.field?.currentEditor() as? NSTextView)
            editor.insertText("DIRTY", replacementRange: editor.selectedRange())

            var updatedConfig = MarkdownEditorConfiguration()
            updatedConfig.appearanceRevision = "rev-2"
            host.rootView = AnyView(
                NativeTextViewWrapper(
                    text: binding,
                    configuration: updatedConfig,
                    fontName: "Helvetica",
                    fontSize: 15,
                    documentId: "doc-1",
                    controller: controller,
                )
                .toolbar(style: TestCustomToolbarStyle()) { _ in DefaultFormatting() },
            )
            host.layoutSubtreeIfNeeded()
            #expect(textView.string.contains("DIRTY"))
            #expect(!box.text.contains("DIRTY"))

            host.rootView = AnyView(
                NativeTextViewWrapper(
                    text: binding,
                    configuration: updatedConfig,
                    fontName: "Helvetica",
                    fontSize: 16,
                    documentId: "doc-1",
                    controller: controller,
                )
                .toolbar(style: TestCustomToolbarStyle()) { _ in DefaultFormatting() },
            )
            host.layoutSubtreeIfNeeded()
            try? await Task.sleep(for: .milliseconds(250))
            #expect(writes.count == 1)
            #expect(box.text.contains("DIRTY"))

            host.rootView = AnyView(
                NativeTextViewWrapper(
                    text: binding,
                    configuration: updatedConfig,
                    fontName: "Helvetica",
                    fontSize: 16,
                    documentId: "doc-1",
                    controller: controller,
                )
                .toolbar(style: TestCustomToolbarStyle()) { _ in DefaultFormatting() },
            )
            try? await Task.sleep(for: .milliseconds(150))
            #expect(textView.string.contains("DIRTY"))
            #expect(box.text.contains("DIRTY"))
        }

        @Test func switchingToDistinctBindingPublishesToNewBindingOnly() async throws {
            _ = NSApplication.shared
            let doc = "Intro\n\n| a | b |\n|---|---|\n| 1 | 2 |\n\nOutro"
            let controller = MarkdownEditorController()
            let boxA = Box("Document A")
            let boxB = Box(doc)
            let bindingA = Binding(get: { boxA.text }, set: { boxA.text = $0 })
            let bindingB = Binding(get: { boxB.text }, set: { boxB.text = $0 })
            let window = NSWindow(
                contentRect: CGRect(x: 0, y: 0, width: 640, height: 360),
                styleMask: [.titled, .resizable],
                backing: .buffered,
                defer: false,
            )
            window.isReleasedWhenClosed = false
            let host = NSHostingView(rootView: AnyView(
                NativeTextViewWrapper(
                    text: bindingA,
                    fontName: "Helvetica",
                    fontSize: 15,
                    documentId: "doc-a",
                    controller: controller,
                )
                .toolbar(style: TestCustomToolbarStyle()) { _ in DefaultFormatting() },
            ))
            window.contentView = host
            window.orderFrontRegardless()
            defer { window.close() }
            try? await Task.sleep(for: .milliseconds(300))

            host.rootView = AnyView(
                NativeTextViewWrapper(
                    text: bindingB,
                    fontName: "Helvetica",
                    fontSize: 15,
                    documentId: "doc-b",
                    controller: controller,
                )
                .toolbar(style: TestCustomToolbarStyle()) { _ in DefaultFormatting() },
            )
            try? await Task.sleep(for: .milliseconds(300))

            @MainActor
            func findFirst<T: NSView>(_ type: T.Type, in view: NSView) -> T? {
                if let match = view as? T { return match }
                for sub in view.subviews {
                    if let match = findFirst(type, in: sub) { return match }
                }
                return nil
            }
            let textView = try #require(findFirst(NativeTextView.self, in: host))
            let grid = try #require(findFirst(TableGridView.self, in: textView))
            grid.beginEditing(column: 0, row: 1)
            try? await Task.sleep(for: .milliseconds(150))
            let editor = try #require(grid.field?.currentEditor() as? NSTextView)
            editor.insertText("DIRTYB", replacementRange: editor.selectedRange())

            var updatedConfig = MarkdownEditorConfiguration()
            updatedConfig.appearanceRevision = "rev-2"
            host.rootView = AnyView(
                NativeTextViewWrapper(
                    text: bindingB,
                    configuration: updatedConfig,
                    fontName: "Helvetica",
                    fontSize: 15,
                    documentId: "doc-b",
                    controller: controller,
                )
                .toolbar(style: TestCustomToolbarStyle()) { _ in DefaultFormatting() },
            )
            try? await Task.sleep(for: .milliseconds(250))
            #expect(boxB.text.contains("DIRTYB"))
            #expect(boxA.text == "Document A")
        }

        @Test func writingToolsDeferredPublishCancelledOnDocumentSwitch() async throws {
            guard #available(macOS 15.0, *) else { return }
            _ = NSApplication.shared
            let controller = MarkdownEditorController()
            let boxA = Box("Document A")
            let boxB = Box("Document B")
            let bindingA = Binding(get: { boxA.text }, set: { boxA.text = $0 })
            let bindingB = Binding(get: { boxB.text }, set: { boxB.text = $0 })
            let window = NSWindow(
                contentRect: CGRect(x: 0, y: 0, width: 640, height: 360),
                styleMask: [.titled, .resizable],
                backing: .buffered,
                defer: false,
            )
            window.isReleasedWhenClosed = false
            let host = NSHostingView(rootView: AnyView(
                NativeTextViewWrapper(
                    text: bindingA,
                    fontName: "Helvetica",
                    fontSize: 15,
                    documentId: "doc-a",
                    controller: controller,
                )
                .toolbar(style: TestCustomToolbarStyle()) { _ in DefaultFormatting() },
            ))
            window.contentView = host
            window.orderFrontRegardless()
            defer { window.close() }
            try? await Task.sleep(for: .milliseconds(300))

            @MainActor
            func findFirst<T: NSView>(_ type: T.Type, in view: NSView) -> T? {
                if let match = view as? T { return match }
                for sub in view.subviews {
                    if let match = findFirst(type, in: sub) { return match }
                }
                return nil
            }
            let textView = try #require(findFirst(NativeTextView.self, in: host))
            let coordinator = try #require(textView.delegate as? NativeTextViewCoordinator)

            coordinator.textViewWritingToolsWillBegin(textView)
            textView.string = "Writing Tools edit for A"
            coordinator.textViewWritingToolsDidEnd(textView)

            host.rootView = AnyView(
                NativeTextViewWrapper(
                    text: bindingB,
                    fontName: "Helvetica",
                    fontSize: 15,
                    documentId: "doc-b",
                    controller: controller,
                )
                .toolbar(style: TestCustomToolbarStyle()) { _ in DefaultFormatting() },
            )
            host.layoutSubtreeIfNeeded()
            try? await Task.sleep(for: .milliseconds(250))
            #expect(boxB.text == "Document B")
            #expect(textView.string == "Document B")
        }

        @Test func writingToolsSameDocumentUndoPublishesSnapshotDifferingFromInitialBinding() async throws {
            guard #available(macOS 15.0, *) else { return }
            let controller = MarkdownEditorController()
            let h = try await makeHarness("Initial", controller: controller)
            defer { h.window.close() }
            let coordinator = try #require(h.textView.delegate as? NativeTextViewCoordinator)

            coordinator.textViewWritingToolsWillBegin(h.textView)
            coordinator.recordWritingToolsUndo("Post-undo snapshot")
            coordinator.textViewWritingToolsDidEnd(h.textView)

            try? await Task.sleep(for: .milliseconds(250))
            #expect(h.textView.string == "Post-undo snapshot")
            #expect(h.box.text == "Post-undo snapshot")

            h.textView.mdReplace(NSRange(location: 0, length: 9), with: "After-WT")
            try? await Task.sleep(for: .milliseconds(250))
            #expect(h.textView.string == "After-WT snapshot")
            #expect(h.box.text == "After-WT snapshot")
        }

        @Test func writingToolsExternalBindingChangeDuringSessionWinsAndAllowsNextEdit() async throws {
            guard #available(macOS 15.0, *) else { return }
            let controller = MarkdownEditorController()
            let h = try await makeHarness("Initial", controller: controller)
            defer { h.window.close() }
            let coordinator = try #require(h.textView.delegate as? NativeTextViewCoordinator)

            coordinator.textViewWritingToolsWillBegin(h.textView)
            h.box.text = "External update"
            let host = try #require(h.window.contentView as? NSHostingView<AnyView>)
            let binding = Binding(get: { h.box.text }, set: { h.box.text = $0 })
            host.rootView = AnyView(
                NativeTextViewWrapper(text: binding, fontName: "Helvetica", fontSize: 15, controller: controller)
                    .toolbar(style: TestCustomToolbarStyle()) { _ in DefaultFormatting() },
            )
            host.layoutSubtreeIfNeeded()

            h.textView.string = "WT draft"
            coordinator.textViewWritingToolsDidEnd(h.textView)
            try? await Task.sleep(for: .milliseconds(250))
            #expect(h.textView.string == "External update")
            #expect(h.box.text == "External update")

            h.textView.mdReplace(NSRange(location: 0, length: 8), with: "Follow-on")
            try? await Task.sleep(for: .milliseconds(250))
            #expect(h.textView.string == "Follow-on update")
            #expect(h.box.text == "Follow-on update")
        }

        @Test func writingToolsAcceptanceRefreshesCodeBlockSelection() async throws {
            guard #available(macOS 15.0, *) else { return }
            let controller = MarkdownEditorController()
            let h = try await makeHarness("Intro", controller: controller)
            defer { h.window.close() }
            let coordinator = try #require(h.textView.delegate as? NativeTextViewCoordinator)

            var received: [[CodeBlockSelection]] = []
            coordinator.onCodeBlockSelectionChange = { selections in
                received.append(selections)
            }

            coordinator.textViewWritingToolsWillBegin(h.textView)
            h.textView.string = "Intro\n\n```swift\nlet x = 1\n```\n"
            h.textView.setSelectedRange(NSRange(location: 0, length: 0))
            coordinator.textViewWritingToolsDidEnd(h.textView)
            try? await Task.sleep(for: .milliseconds(200))

            #expect(received.contains { blocks in
                blocks.contains { $0.code.contains("let x = 1") }
            })
        }
    }
#endif
