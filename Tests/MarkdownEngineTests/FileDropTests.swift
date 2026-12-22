//
//  FileDropTests.swift
//  MarkdownEngineTests
//
//  Dropped-file links, and (macOS) the drop hook inserting the embedder's
//  markdown at the drop point as one undoable edit; the controller's edits;
//  pasted images on their own line.
//

import Foundation
@testable import MarkdownEngineCore
import Testing
import UniformTypeIdentifiers

@Suite("Dropped file links")
struct DroppedFileLinkTests {
    @Test func imagesBecomeImageLinks() {
        let file = DroppedFile(url: URL(fileURLWithPath: "/tmp/Photo 1.JPG"))
        #expect(file.isImage)
        #expect(file.markdownLink(to: "_attachments/Idea/Photo 1.JPG") == "![](_attachments/Idea/Photo%201.JPG)")
    }

    @Test func otherFilesBecomeNamedLinks() {
        let file = DroppedFile(url: URL(fileURLWithPath: "/tmp/Q3 (final).pdf"))
        #expect(!file.isImage)
        #expect(file
            .markdownLink(to: "_attachments/Q3 (final).pdf") == "[Q3 (final).pdf](_attachments/Q3%20%28final%29.pdf)")
    }

    @Test func bracketsInNamesAreEscaped() {
        let file = DroppedFile(url: URL(fileURLWithPath: "/tmp/a.zip"), contentType: .zip, name: "[draft] a.zip")
        #expect(file.markdownLink(to: "a.zip") == "[\\[draft\\] a.zip](a.zip)")
    }

    @Test func explicitTypeWinsOverExtension() {
        let file = DroppedFile(url: URL(fileURLWithPath: "/tmp/blob"), contentType: .png)
        #expect(file.isImage)
        #expect(file.name == "blob")
    }
}

#if os(macOS)
    import AppKit
    import SwiftUI

    @MainActor
    @Suite("File drop (AppKit)", .serialized)
    struct FileDropAppKitTests {
        final class Box { var text: String; init(_ t: String) { text = t } }

        @Test func dropInsertsHandlerMarkdownAtTheDropPointAsOneUndoStep() async throws {
            _ = NSApplication.shared
            let box = Box("Before\nAfter")
            var received: [DroppedFile] = []
            let root = NativeTextViewWrapper(
                text: Binding(get: { box.text }, set: { box.text = $0 }),
                fontName: "Helvetica", fontSize: 14,
                onDropFiles: { files in
                    received = files
                    return files.map { $0.markdownLink(to: "_attachments/\($0.name)") }.joined(separator: "\n")
                },
            )
            let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 600, height: 400),
                                  styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: root)
            window.orderFrontRegardless()
            defer { window.close() }
            try? await Task.sleep(for: .seconds(0.5))

            func find(_ view: NSView) -> NativeTextView? {
                (view as? NativeTextView) ?? view.subviews.lazy.compactMap(find).first
            }
            let tv = try #require(find(window.contentView!))
            let files = [
                DroppedFile(url: URL(fileURLWithPath: "/tmp/cat.png")),
                DroppedFile(url: URL(fileURLWithPath: "/tmp/notes.pdf")),
            ]
            tv.insertDroppedFiles(files, at: ("Before\n" as NSString).length)
            // The binding hears of it a turn later, however long other tests hold up the main thread.
            await drainEditorCallbacks()

            #expect(received == files)
            #expect(box.text == "Before\n![](_attachments/cat.png)\n[notes.pdf](_attachments/notes.pdf)After")
            #expect(tv.undoManager?.undoActionName == "Insert Files")
            tv.undoManager?.undo()
            try? await Task.sleep(for: .seconds(0.3))
            #expect(box.text == "Before\nAfter")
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

        private static let file = DroppedFile(url: URL(fileURLWithPath: "/tmp/cat.png"))

        private func editor(_ box: Box, controller: MarkdownEditorController, documentId: String,
                            drops: PendingDrops) -> NativeTextViewWrapper
        {
            NativeTextViewWrapper(text: Binding(get: { box.text }, set: { box.text = $0 }),
                                  fontName: "Helvetica", fontSize: 14, documentId: documentId,
                                  controller: controller, onDropFiles: drops.receive)
        }

        @Test func switchingDocumentsMidDropKeepsTheMarkdownOutOfTheNewDocument() async throws {
            _ = NSApplication.shared
            let controller = MarkdownEditorController()
            let drops = PendingDrops()
            let first = Box("First"), second = Box("Second")
            let host = NSHostingView(rootView: editor(first, controller: controller, documentId: "first", drops: drops))
            host.frame = CGRect(x: 0, y: 0, width: 600, height: 400)
            host.layoutSubtreeIfNeeded()
            let tv = try #require(controller.textView)
            tv.insertDroppedFiles([Self.file], at: 0)
            tv.insertDroppedFiles([Self.file], at: 5)
            await drainEditorCallbacks()
            try #require(drops.count == 2)

            host.rootView = editor(second, controller: controller, documentId: "second", drops: drops)
            host.layoutSubtreeIfNeeded()
            try #require(controller.textView === tv)
            try #require(tv.string == "Second")
            drops.finish(0, with: "![](one.png)")
            drops.finish(1, with: "![](two.png)")
            await drainEditorCallbacks()
            #expect(tv.string == "Second")
            #expect(first.text == "First")
            #expect(second.text == "Second")

            // The new document takes drops of its own.
            tv.insertDroppedFiles([Self.file], at: 0)
            await drainEditorCallbacks()
            try #require(drops.count == 3)
            drops.finish(2, with: "![](three.png)")
            await drainEditorCallbacks()
            #expect(second.text == "![](three.png)Second")
        }

        @Test func simultaneousDropsAllLandWhateverOrderTheyFinishIn() async throws {
            _ = NSApplication.shared
            let box = Box("Text")
            let controller = MarkdownEditorController()
            let drops = PendingDrops()
            let host = NSHostingView(rootView: editor(box, controller: controller, documentId: "only", drops: drops))
            host.frame = CGRect(x: 0, y: 0, width: 600, height: 400)
            host.layoutSubtreeIfNeeded()
            let tv = try #require(controller.textView)
            tv.insertDroppedFiles([Self.file], at: 0)
            tv.insertDroppedFiles([Self.file], at: 0)
            await drainEditorCallbacks()
            try #require(drops.count == 2)
            drops.finish(1, with: "two ")
            await drainEditorCallbacks()
            drops.finish(0, with: "one ")
            await drainEditorCallbacks()
            #expect(box.text == "one two Text")
        }

        @Test func dismantlingTheEditorMidDropLeavesItsDocumentAlone() async throws {
            _ = NSApplication.shared
            let box = Box("Text")
            let controller = MarkdownEditorController()
            let drops = PendingDrops()
            let host = NSHostingView(rootView: AnyView(
                editor(box, controller: controller, documentId: "only", drops: drops),
            ))
            host.frame = CGRect(x: 0, y: 0, width: 600, height: 400)
            host.layoutSubtreeIfNeeded()
            let tv = try #require(controller.textView)
            tv.insertDroppedFiles([Self.file], at: 0)
            await drainEditorCallbacks()
            try #require(drops.count == 1)

            host.rootView = AnyView(EmptyView())
            host.layoutSubtreeIfNeeded()
            await drainEditorCallbacks()
            try #require(controller.textView == nil)
            drops.finish(0, with: "![](one.png)")
            await drainEditorCallbacks()
            #expect(tv.string == "Text")
            #expect(box.text == "Text")
        }
    }
#endif

#if os(macOS)
    @MainActor
    @Suite("Editor controller (AppKit)", .serialized)
    struct EditorControllerAppKitTests {
        final class Box { var text: String; init(_ t: String) { text = t } }

        @Test func insertTextReplacesTheSelectionAsOneUndoStep() async {
            _ = NSApplication.shared
            let box = Box("Hello world")
            let controller = MarkdownEditorController()
            let root = NativeTextViewWrapper(text: Binding(get: { box.text }, set: { box.text = $0 }),
                                             fontName: "Helvetica", fontSize: 14, controller: controller)
            let window = NSWindow(
                contentRect: CGRect(x: 0, y: 0, width: 500, height: 300),
                styleMask: [.titled],
                backing: .buffered,
                defer: false,
            )
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: root)
            window.orderFrontRegardless()
            defer { window.close() }
            try? await Task.sleep(for: .seconds(0.5))

            #expect(controller.isAttached)
            controller.textView?.setSelectedRange(NSRange(location: 6, length: 5))
            controller.insertText("[Note](Note.md)", actionName: "Link to Note")
            try? await Task.sleep(for: .seconds(0.2))
            #expect(box.text == "Hello [Note](Note.md)")
            #expect(controller.selectedRange == NSRange(location: 21, length: 0))
            #expect(controller.textView?.undoManager?.undoActionName == "Link to Note")
            controller.textView?.undoManager?.undo()
            try? await Task.sleep(for: .seconds(0.2))
            #expect(box.text == "Hello world")

            controller.reveal(NSRange(location: 6, length: 99))
            #expect(controller.selectedRange == NSRange(location: 6, length: 5))
            try? await Task.sleep(for: .seconds(0.1))
            #expect(controller.selection == NSRange(location: 6, length: 5))
        }

        @Test func replaceSwapsARangeAsOneUndoStepAndReportsTheCaret() async throws {
            _ = NSApplication.shared
            let box = Box("See [[]] later")
            let controller = MarkdownEditorController()
            let root = NativeTextViewWrapper(text: Binding(get: { box.text }, set: { box.text = $0 }),
                                             fontName: "Helvetica", fontSize: 14, controller: controller)
            let window = NSWindow(
                contentRect: CGRect(x: 0, y: 0, width: 500, height: 300),
                styleMask: [.titled],
                backing: .buffered,
                defer: false,
            )
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: root)
            window.orderFrontRegardless()
            defer { window.close() }
            try? await Task.sleep(for: .seconds(0.5))

            controller.textView?.setSelectedRange(NSRange(location: 6, length: 0))
            let caret = try #require(controller.caretRect)
            // In the editor's own top-left coordinates, on its first line.
            #expect(caret.minX > 0 && caret.minX < 500 && caret.minY >= 0 && caret.maxY < 150)

            controller.replace(NSRange(location: 4, length: 4), with: "[Plan](Plan.md)", actionName: "Link to Note")
            try? await Task.sleep(for: .seconds(0.2))
            #expect(box.text == "See [Plan](Plan.md) later")
            #expect(controller.selectedRange == NSRange(location: 19, length: 0))
            #expect(controller.textView?.undoManager?.undoActionName == "Link to Note")
            controller.textView?.undoManager?.undo()
            try? await Task.sleep(for: .seconds(0.2))
            #expect(box.text == "See [[]] later")
        }
    }
#endif

@Suite("Block insertion")
struct BlockInsertionTests {
    @Test func pastedImagesGetTheirOwnLine() {
        let image = "![](a.png)"
        #expect(BlockInsertion.padded(image, replacing: NSRange(location: 0, length: 0), in: "") == image)
        #expect(BlockInsertion
            .padded(image, replacing: NSRange(location: 3, length: 0), in: "abcdef") == "\n\(image)\n")
        #expect(BlockInsertion
            .padded(image, replacing: NSRange(location: 4, length: 0), in: "abc\ndef") == "\(image)\n")
        #expect(BlockInsertion
            .padded(image, replacing: NSRange(location: 3, length: 0), in: "abc\ndef") == "\n\(image)")
        // A selection is replaced: what's around it decides.
        #expect(BlockInsertion.padded(image, replacing: NSRange(location: 1, length: 2), in: "abc") == "\n\(image)")
        #expect(BlockInsertion.padded(image, replacing: NSRange(location: 0, length: 99), in: "abc") == image)
    }
}
