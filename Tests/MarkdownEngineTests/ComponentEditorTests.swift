//
//  ComponentEditorTests.swift
//  MarkdownEngineTests
//
//  Directives shown as SwiftUI views on macOS: the real wrapper in a window,
//  driven the way a user or a component would, asserting on the storage, the
//  hosted views and the binding.
//

#if os(macOS)
    import AppKit
    @testable import MarkdownEngineCore
    import SwiftUI
    import Testing

    private struct Badge: MarkdownComponent {
        static let name = "badge"
        var height: Double?
        var label: String
    }

    private struct Callout: MarkdownComponent {
        static let name = "callout"
        var label: String?
        var tone: String?
    }

    private struct YouTube: MarkdownComponent {
        static let name = "youtube"
        let id: String
        var start: Int?
    }

    @MainActor
    @Suite("Components in an editor", .serialized)
    struct ComponentEditorTests {
        @MainActor
        @Observable
        final class Model {
            @ObservationIgnored fileprivate var badge: MarkdownComponentContext<Badge>?
            @ObservationIgnored fileprivate var callout: MarkdownContainerContext<Callout>?
            var calloutHeight: CGFloat = 60
            var configuration = MarkdownEditorConfiguration.default
            var documentId = "a"
            /// Identities SwiftUI gave the callouts, which only survive an update in place.
            @ObservationIgnored var identities: [UUID] = []
            var isEditable = true
            var isRegistered = true
            var prefix = ""
            @ObservationIgnored var presses = 0
            var text: String
            @ObservationIgnored fileprivate var youTube: MarkdownComponentContext<YouTube>?

            init(_ text: String) {
                self.text = text
            }
        }

        /// Remembers who it is, and takes the height it is told, like something that unfolds.
        private struct CalloutView: View {
            let bodyText: String
            @State private var identity = UUID()
            let model: Model
            let showsEditor: Bool
            @State private var typed = ""
            let update: @MainActor @Sendable (String) -> Void

            var body: some View {
                model.identities.append(identity)
                return VStack(alignment: .leading, spacing: 0) {
                    Button("Press") { model.presses += 1 }.frame(height: 24)
                    Color.orange.frame(height: model.calloutHeight)
                    if showsEditor {
                        NativeTextViewWrapper(
                            text: Binding(get: { bodyText }, set: update), fontName: "Helvetica", fontSize: 14,
                        )
                    } else {
                        TextField("Field", text: $typed)
                    }
                }
            }
        }

        private struct Root: View {
            let controller: MarkdownEditorController
            let model: Model
            let showsEditor: Bool

            var body: some View {
                let isRegistered = model.isRegistered, prefix = model.prefix
                NativeTextViewWrapper(
                    text: Bindable(model).text,
                    configuration: model.configuration,
                    fontSize: 14,
                    documentId: model.documentId,
                    isEditable: model.isEditable,
                    controller: controller,
                )
                .components {
                    if isRegistered {
                        Component(Badge.self) { badge, context in
                            model.badge = context
                            return Text(prefix + badge.label).frame(height: badge.height ?? 12)
                        }
                        Component(YouTube.self) { video, context in
                            model.youTube = context
                            // As tall as the column makes it.
                            return Color.blue.aspectRatio(4, contentMode: .fit).overlay { Text(video.id) }
                        }
                        Component(Callout.self) { callout, body, context in
                            model.callout = context
                            return CalloutView(bodyText: body, model: model, showsEditor: showsEditor) {
                                context.update(callout, body: $0)
                            }
                        }
                    }
                }
            }
        }

        /// The editor in an off-screen window. Keep it alive for the test.
        @MainActor
        private struct Mounted {
            let model: Model
            var ns: NSString { tv.string as NSString }
            var storage: NSTextStorage { tv.textStorage ?? NSTextStorage() }
            let tv: NativeTextView
            let window: NSWindow

            func attribute<Value>(_ key: NSAttributedString.Key, at location: Int) -> Value? {
                guard location < storage.length else { return nil }
                return storage.attribute(key, at: location, effectiveRange: nil) as? Value
            }

            func box(at location: Int) -> any HostedComponentBox? {
                attribute(.componentID, at: location).flatMap { tv.componentOverlays.box($0) }
            }

            /// Whether every character of `range` is invisible, and next to nothing tall unless it holds the space.
            func isHidden(_ range: NSRange) -> Bool {
                guard range.location != NSNotFound else { return false }
                return (range.location ..< NSMaxRange(range)).allSatisfy { index in
                    let color: NSColor? = attribute(.foregroundColor, at: index)
                    let font: NSFont? = attribute(.font, at: index)
                    return color == .clear && ((font?.pointSize ?? 14) <= 0.2 || space(at: index) != nil)
                }
            }

            func range(of string: String) -> NSRange {
                ns.range(of: string)
            }

            /// The space reserved for the component anchored at `location`.
            func space(at location: Int) -> CGSize? {
                (attribute(.componentAnchor, at: location) as NSValue?)?.rectValue.size
            }

            /// Runs whatever SwiftUI and the pipe have put off, without waiting on the clock.
            func settle() async {
                for _ in 0 ..< 3 {
                    window.contentView?.layoutSubtreeIfNeeded()
                    await drainEditorCallbacks()
                }
            }

            /// One key after the other, with `→` for the arrow that steps over a bracket the editor has closed.
            func type(_ text: String) {
                for character in text {
                    if character == "→" {
                        tv.doCommand(by: #selector(NSResponder.moveRight(_:)))
                    } else {
                        tv.insertText(String(character), replacementRange: tv.selectedRange())
                    }
                }
            }

            func undo() {
                tv.undoManager?.undo()
            }
        }

        private func mount(_ text: String, showsEditor: Bool = false) async throws -> Mounted {
            _ = NSApplication.shared
            let controller = MarkdownEditorController()
            let model = Model(text)
            let window = NSWindow(
                contentRect: CGRect(x: 0, y: 0, width: 640, height: 480),
                styleMask: [.titled, .resizable], backing: .buffered, defer: false,
            )
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: Root(
                controller: controller,
                model: model,
                showsEditor: showsEditor,
            ))
            window.orderFrontRegardless()
            window.contentView?.layoutSubtreeIfNeeded()
            let mounted = try Mounted(model: model, tv: #require(controller.textView), window: window)
            await mounted.settle()
            window.makeFirstResponder(mounted.tv)
            mounted.tv.setSelectedRange(NSRange(location: 0, length: 0))
            await mounted.settle()
            return mounted
        }

        private func find<Found: NSView>(_ type: Found.Type, in view: NSView) -> Found? {
            view as? Found ?? view.subviews.lazy.compactMap { find(type, in: $0) }.first
        }

        /// Presses the mouse on a component, as far as the editor hears of it.
        private func press(_ view: NSView, in window: NSWindow) throws {
            let event = try #require(NSEvent.mouseEvent(
                with: .leftMouseDown, location: view.convert(CGPoint(x: 5, y: 5), to: nil), modifierFlags: [],
                timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1,
                pressure: 1,
            ))
            try #require(view.gestureRecognizers.last).mouseDown(with: event)
        }

        private let video = "::youtube[Demo]{id=abc}"

        // MARK: Showing

        @Test func aLeafCollapsesIntoItsView() async throws {
            let h = try await mount("Intro\n\n\(video)\n\nOutro")
            defer { h.window.close() }
            let source = h.range(of: video)
            let box = try #require(h.box(at: source.location))
            let view = box.viewController.view
            let column = try #require(h.tv.textContainer?.size.width)
            #expect(h.isHidden(source))
            #expect(box.size == CGSize(width: column, height: (column / 4).rounded(.up)))
            #expect(h.space(at: source.location) == box.size)
            #expect(view.isHidden == false)
            #expect(view.superview is NativeTextViewContainer)
            let segment = try #require(h.tv.layoutBridge?.segment(at: source.location))
            #expect(abs(segment.rect.height - box.size.height) < 0.5)
            #expect(view.frame == CGRect(origin: CGPoint(x: 0, y: segment.rect.minY), size: box.size))
            // The line behind starts below it.
            let outro = try #require(h.tv.layoutBridge?.segment(at: h.range(of: "Outro").location))
            #expect(outro.rect.minY > view.frame.maxY)
            // There is no picture of it for the fragment to draw.
            #expect((h.attribute(.latexImage, at: source.location) as NSImage?) == nil)
        }

        @Test(arguments: ["Some **body**\n\n:badge[x]\n```\ncode\n```", "", "\n"])
        func aContainerCollapsesWithItsWholeBody(body: String) async throws {
            let source = ":::callout[Heads up]{tone=warning}\n\(body.isEmpty ? "" : body + "\n"):::"
            let h = try await mount("Intro\n\(source)\nOutro")
            defer { h.window.close() }
            let range = h.range(of: source)
            #expect(h.isHidden(range))
            let anchor = NSMaxRange(range) - 3
            let box = try #require(h.box(at: anchor))
            #expect(h.space(at: anchor) == box.size)
            #expect(box.size.height > h.model.calloutHeight)
            // Its lines add nothing to the view's height.
            let top = try #require(h.tv.layoutBridge?.paragraphTop(at: range.location))
            let first = try #require(h.tv.layoutBridge?.segment(at: anchor))
            #expect(first.rect.minY - top < 10)
            #expect(abs(first.rect.height - box.size.height) < 0.5)
            #expect(!h.isHidden(h.range(of: "Outro")))
            // What is in the body belongs to the component, badges included.
            var ids: Set<Int> = []
            h.storage.enumerateAttribute(.componentID, in: NSRange(
                location: 0,
                length: h.storage.length,
            )) { value, _, _ in
                if let id = value as? Int { ids.insert(id) }
            }
            #expect(ids.count == 1)
        }

        /// Whatever marks the hidden source would otherwise show next to the view.
        @Test func aHiddenSourceIsNoWiderThanItsView() async throws {
            let source = "::youtube{id=\(String(repeating: "abc-", count: 40))}"
            let h = try await mount("\(source)\n\nOutro")
            defer { h.window.close() }
            let range = h.range(of: source)
            try #require(h.isHidden(range))
            let column = try #require(h.tv.textContainer?.size.width)
            let end = try #require(h.tv.layoutBridge?.segment(at: NSMaxRange(range) - 1))
            #expect(end.rect.maxX < column + 0.5)
        }

        @Test func anInlineComponentTakesItsPlaceInTheLine() async throws {
            let h = try await mount("One :badge[Beta] two\n\n- item :badge[Tall]{height=60} end\n\nplain")
            defer { h.window.close() }
            let small = h.range(of: ":badge[Beta]")
            let box = try #require(h.box(at: small.location))
            #expect(h.isHidden(small))
            #expect(box.size.height == 12)
            let bridge = try #require(h.tv.layoutBridge)
            let before = try #require(bridge.segment(at: small.location - 1))
            let after = try #require(bridge.segment(at: NSMaxRange(small)))
            #expect(abs(after.rect.minX - before.rect.maxX - box.size.width) < 1)
            let frame = box.viewController.view.frame
            #expect(abs(frame.minX - before.rect.maxX) < 1)
            #expect(frame.minY >= before.rect.minY && frame.maxY <= before.rect.maxY)

            // A list caps its lines, which a taller component has to get around.
            let tall = h.range(of: ":badge[Tall]{height=60}")
            let line = try #require(bridge.segment(at: tall.location - 1)).rect
            let tallFrame = try #require(h.box(at: tall.location)).viewController.view.frame
            #expect(tallFrame.height == 60)
            #expect(line.height >= 60)
            #expect(line.height < 75)
            #expect(tallFrame.minY >= line.minY - 0.5 && tallFrame.maxY <= line.maxY + 0.5)
            let plain = try #require(bridge.segment(at: h.range(of: "plain").location)).rect
            #expect(plain.height < 25)
        }

        /// Swift says that both labels are equal, but only one of them has two UTF-16 units.
        @Test func aLabelIsAsLongAsItIsWritten() async throws {
            for label in ["e\u{301}", "\u{E9}", "e\u{301}"] {
                let source = ":badge[\(label)]"
                let h = try await mount(source)
                defer { h.window.close() }
                let whole = NSRange(location: 0, length: source.utf16.count)
                try #require(h.storage.length == whole.length)
                var covered = NSRange()
                #expect(h.storage.attribute(.componentID, at: 0, longestEffectiveRange: &covered, in: whole) != nil)
                #expect(covered == whole)
                #expect(h.isHidden(whole))
            }
        }

        @Test func unregisteredDirectivesStayText() async throws {
            let text = "See :pill[x]{y=1}\n\n::callout\n\n:::badge[a]\nbody\n:::\n\n| a |\n|---|\n| :badge[x] |"
            let h = try await mount(text)
            defer { h.window.close() }
            #expect(h.tv.componentOverlays.isEmpty)
            for source in [":pill[x]{y=1}", "::callout", ":::badge[a]\nbody\n:::"] {
                #expect(!h.isHidden(h.range(of: source)))
                #expect((h.attribute(.componentID, at: h.range(of: source).location) as Int?) == nil)
            }
            // The caret has nothing to open there either.
            h.tv.setSelectedRange(NSRange(location: h.range(of: "body").location, length: 0))
            #expect(h.tv.session.component.revealed == nil)
        }

        @Test(arguments: [
            ("id", "::youtube{start=1}"), ("start", "::youtube{id=a start=soon}"), (
                "label",
                "See :badge{height=2} there",
            ),
        ])
        func sourceThatDoesNotFitItsPropsStaysAndSaysWhy(attribute: String, text: String) async throws {
            let h = try await mount("Top\n\n\(text)")
            defer { h.window.close() }
            let end = h.range(of: "}").location
            let message: String = try #require(h.attribute(.componentError, at: end))
            #expect(message.contains("“\(attribute)”"))
            #expect(!h.isHidden(h.range(of: text)))
            #expect(h.tv.componentOverlays.isEmpty)
            // The message has room behind the source.
            let kern: CGFloat = try #require(h.attribute(.kern, at: end))
            #expect(kern > 40)

            // Fixed by hand, it shows once the caret has left.
            h.tv.setSelectedRange(NSRange(location: end, length: 0))
            #expect((h.attribute(.componentError, at: end) as String?) == nil)
            if attribute == "start" {
                h.tv.insertText("7", replacementRange: h.range(of: "soon"))
            } else {
                h.type(" \(attribute)=x")
            }
            #expect(!h.isHidden(h.range(of: ":")))
            h.tv.setSelectedRange(NSRange(location: 0, length: 0))
            await h.settle()
            let directive = h.range(of: attribute == "label" ? ":badge" : "::youtube").location
            #expect(h.box(at: directive)?.viewController.view.isHidden == false)
        }

        @Test func sourceModeShowsNoComponents() async throws {
            let h = try await mount("Intro\n\n\(video)\n\nOutro")
            defer { h.window.close() }
            h.tv.setSelectedRange(NSRange(location: h.range(of: "Demo").location, length: 0))
            try #require(h.tv.session.component.revealed == h.range(of: video).location)
            h.model.configuration.renderingMode = .source
            await h.settle()
            #expect(h.tv.session.component.revealed == nil)
            #expect(h.tv.componentOverlays.isEmpty)
            #expect(!h.isHidden(h.range(of: video)))
            h.model.configuration.renderingMode = .formatted
            await h.settle()
            #expect(h.isHidden(h.range(of: video)))
            #expect(h.tv.session.component.revealed == nil)
        }

        // MARK: Keeping views alive

        @Test func aViewOutlivesEditsAroundItAndNewContents() async throws {
            let one = ":::callout[One]\na\n:::", two = ":::callout[Two]\nb\n:::"
            let h = try await mount("Intro\n\n\(one)\n\n\(two)")
            defer { h.window.close() }
            let first = try #require(h.box(at: h.range(of: one).location))
            let second = try #require(h.box(at: h.range(of: two).location))
            #expect(first !== second)
            h.type("**New** ")
            #expect(h.box(at: h.range(of: one).location) === first)

            // Contents from outside carry no trace of the views, so they are matched with what they say.
            h.model.text = "\(two)\n\nAnd\n\n:::callout[Changed]\na\n:::"
            await h.settle()
            #expect(h.tv.string == h.model.text)
            #expect(h.box(at: 0) === second)
            #expect(h.box(at: h.range(of: ":::callout[Changed]").location) === first)
            #expect(Set(h.model.identities).count == 2)
            #expect(first.viewController.view.isHidden == false)
        }

        @Test func newClosuresReachTheViewsAndNewRegistrationsTheText() async throws {
            let h = try await mount("Intro :badge[x] on\n\n\(video)")
            defer { h.window.close() }
            let source = h.range(of: ":badge[x]").location
            let box = try #require(h.box(at: source))
            let width = box.size.width
            h.model.prefix = "a much longer "
            await h.settle()
            #expect(h.box(at: source) === box)
            #expect(box.size.width > width + 40)
            #expect(h.space(at: source) == box.size)

            h.model.isRegistered = false
            await h.settle()
            #expect(h.tv.componentOverlays.isEmpty)
            #expect(box.viewController.view.superview == nil)
            #expect(!h.isHidden(h.range(of: video)))
            h.model.isRegistered = true
            await h.settle()
            #expect(h.isHidden(h.range(of: video)))
            #expect(h.box(at: source)?.viewController.view.isHidden == false)
        }

        @Test func anotherDocumentTakesTheViewsAway() async throws {
            let h = try await mount("\(video)\n\nIntro")
            defer { h.window.close() }
            let view = try #require(h.box(at: 0)).viewController.view
            weak let box = h.box(at: 0)
            h.model.documentId = "b"
            h.model.text = "\(video)\n\nOther"
            await h.settle()
            #expect(view.superview == nil)
            #expect(box == nil)
            let next = try #require(h.box(at: 0))
            #expect(next.viewController.view !== view)
            #expect(next.viewController.view.superview != nil)
            h.model.documentId = "c"
            h.model.text = "Nothing here"
            await h.settle()
            #expect(h.tv.componentOverlays.isEmpty)
            #expect(next.viewController.view.superview == nil)
        }

        @Test func viewsFarFromTheViewportStayHidden() async throws {
            let filler = String(repeating: "A line of text that takes some space.\n\n", count: 120)
            let h = try await mount("\(video)\n\n\(filler)\n\(video)\n")
            defer { h.window.close() }
            let last = h.ns.range(of: video, options: .backwards).location
            let near = try #require(h.box(at: 0)).viewController.view
            let far = try #require(h.box(at: last)).viewController.view
            #expect(near.isHidden == false)
            #expect(far.isHidden)
            #expect(h.tv.componentOverlays.hasDeferredOffscreenEntries)
            // The space is there from the start.
            #expect(h.space(at: last) != nil)
            let scrollView = try #require(h.tv.enclosingScrollView)
            let bottom = h.tv.frame.height - scrollView.contentView.bounds.height
            scrollView.contentView.scroll(to: CGPoint(x: 0, y: bottom))
            #expect(far.isHidden == false)
            #expect(far.frame.intersects(scrollView.documentVisibleRect))
            await h.settle()
            #expect(near.isHidden)
        }

        // MARK: Size

        @Test func aViewThatGrowsMovesTheTextBelow() async throws {
            let filler = String(repeating: "Line\n\n", count: 60)
            let h = try await mount("Intro\n\n:::callout\nx\n:::\n\n\(filler)")
            defer { h.window.close() }
            let source = h.range(of: ":::callout\nx\n:::")
            let anchor = NSMaxRange(source) - 3
            let before = try #require(h.space(at: anchor))
            let box = try #require(h.box(at: anchor))
            func line() throws -> CGFloat { try #require(h.tv.layoutBridge?.segment(at: NSMaxRange(source) + 2)).rect
                .minY
            }
            let top = try line()
            h.model.calloutHeight += 90
            await h.settle()
            #expect(h.space(at: anchor)?.height == before.height + 90)
            #expect(h.box(at: anchor) === box)
            #expect(box.viewController.view.frame.height == before.height + 90)
            #expect(try abs(line() - top - 90) < 0.5)
            #expect(h.tv.enclosingScrollView?.contentView.bounds.minY == 0)
            #expect(Set(h.model.identities).count == 1)
        }

        /// Partly scrolled out at the top, it grows downwards. Above the screen, the text on screen stays.
        @Test func growingKeepsTheTopOfTheViewport() async throws {
            let filler = String(repeating: "Line\n\n", count: 60)
            let h = try await mount("Intro\n\n:::callout\nx\n:::\n\n\(filler)")
            defer { h.window.close() }
            let anchor = NSMaxRange(h.range(of: ":::callout\nx\n:::")) - 3
            let clip = try #require(h.tv.enclosingScrollView).contentView
            let view = try #require(h.box(at: anchor)).viewController.view
            for isAbove in [false, true] {
                let offset = isAbove ? view.frame.maxY + 60 : view.frame.minY + 20
                clip.scroll(to: CGPoint(x: 0, y: offset))
                await h.settle()
                h.model.calloutHeight += 50
                await h.settle()
                #expect(abs(clip.bounds.minY - offset - (isAbove ? 50 : 0)) < 1)
            }
        }

        @Test func anotherColumnWidthMeasuresAgain() async throws {
            let h = try await mount("Intro\n\n\(video)\n\nOutro")
            defer { h.window.close() }
            let source = h.range(of: video).location
            let box = try #require(h.box(at: source))
            for width in [400, 800] as [CGFloat] {
                h.window.setContentSize(CGSize(width: width, height: 480))
                await h.settle()
                let column = try #require(h.tv.textContainer?.size.width)
                #expect(abs(column - width) < 20)
                #expect(box.size == CGSize(width: column, height: (column / 4).rounded(.up)))
                #expect(h.space(at: source) == box.size)
                #expect(box.viewController.view.frame.size == box.size)
            }
            // The way a live resize ends, once its width has settled.
            h.storage.removeAttribute(.componentAnchor, range: NSRange(location: source, length: 1))
            h.tv.coordinator?.restyleWidthDependentParagraphs(in: h.tv)
            #expect(h.space(at: source) == box.size)
        }

        /// Where the parent leaves the height open, as a component's own editor and a `ScrollView` do.
        @Test func anEditorIsAsTallAsItsTextWhereItMayBe() async throws {
            _ = NSApplication.shared
            for isOpen in [true, false] {
                let controller = MarkdownEditorController()
                let model = Model("One")
                let editor = NativeTextViewWrapper(text: Bindable(model).text, fontSize: 14, controller: controller)
                let window = NSWindow(
                    contentRect: CGRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled], backing: .buffered,
                    defer: false,
                )
                window.isReleasedWhenClosed = false
                defer { window.close() }
                window.contentView = NSHostingView(rootView: ScrollView { editor.frame(height: isOpen ? nil : 100) })
                window.orderFrontRegardless()
                window.contentView?.layoutSubtreeIfNeeded()
                let h = try Mounted(model: model, tv: #require(controller.textView), window: window)
                await h.settle()
                let scrollView = try #require(h.tv.enclosingScrollView)
                let height = scrollView.frame.height
                #expect(isOpen ? height < 40 : height == 100)
                h.tv.insertText(
                    String(repeating: "\nmore", count: 20),
                    replacementRange: NSRange(location: 3, length: 0),
                )
                await h.settle()
                #expect(isOpen ? scrollView.frame.height > height + 300 : scrollView.frame.height == 100)
                #expect(h.tv.showsAllText == isOpen)
                if isOpen { #expect(abs(scrollView.frame.height - h.tv.baseContentHeight) < 1) }
            }
        }

        // MARK: Editing the source

        @Test(arguments: ["::youtube[Demo]{id=abc}", ":::callout[Demo]\nbody\n:::"])
        func startEditingOpensTheSource(source: String) async throws {
            let h = try await mount("Intro\n\n\(source)\n\nOutro")
            defer { h.window.close() }
            let range = h.range(of: source)
            let view = try #require(h.box(at: range.location)).viewController.view
            h.window.makeFirstResponder(nil)
            if source.hasPrefix(":::") { h.model.callout?.startEditing() } else { h.model.youTube?.startEditing() }
            #expect(h.window.firstResponder === h.tv)
            #expect(h.tv.session.component.revealed == range.location)
            let caret = h.tv.selectedRange()
            #expect(caret.length == 0 && caret.location > range.location && caret.location < NSMaxRange(range))
            #expect(!h.isHidden(range))
            #expect(view.isHidden)
            await h.settle()
            #expect(view.isHidden)

            // Moving inside keeps it open, leaving shows the same view again.
            h.tv.setSelectedRange(NSRange(location: NSMaxRange(range), length: 0))
            #expect(!h.isHidden(range))
            h.tv.setSelectedRange(NSRange(location: 0, length: 0))
            #expect(h.isHidden(range))
            await h.settle()
            #expect(h.tv.session.component.revealed == nil)
            #expect(h.box(at: range.location)?.viewController.view === view)
            #expect(view.isHidden == false)
        }

        @Test(arguments: [#selector(NSResponder.moveLeft(_:)), #selector(NSResponder.moveUp(_:))])
        func arrowsStepIntoABlockFromBehind(command: Selector) async throws {
            for source in [video, ":::callout\nbody\n:::"] {
                let h = try await mount("Intro\n\n\(source)\n\nOutro")
                defer { h.window.close() }
                let range = h.range(of: source)
                h.tv.setSelectedRange(NSRange(location: NSMaxRange(range), length: 0))
                #expect(h.isHidden(range))
                h.tv.doCommand(by: command)
                #expect(h.tv.selectedRange() == NSRange(location: NSMaxRange(range) - 1, length: 0))
                #expect(h.tv.session.component.revealed == range.location)
                #expect(!h.isHidden(range))
            }
        }

        /// However it gets there, the caret is never left between characters nobody sees.
        @Test(arguments: [
            #selector(NSResponder.moveDown(_:)), #selector(NSResponder.moveLeft(_:)),
            #selector(NSResponder.moveRight(_:)),
            #selector(NSResponder.moveUp(_:)), #selector(NSResponder.moveWordLeft(_:)),
            #selector(NSResponder.moveWordRight(_:)),
        ])
        func arrowsNeverGetStuck(command: Selector) async throws {
            let h = try await mount("Intro :badge[Beta] on\n\(video)\n\n:::callout\nbody\n\nmore\n:::\nOutro :badge[x]")
            defer { h.window.close() }
            let isForward = [
                #selector(NSResponder.moveDown(_:)), #selector(NSResponder.moveRight(_:)),
                #selector(NSResponder.moveWordRight(_:)),
            ].contains(command)
            h.tv.setSelectedRange(NSRange(location: isForward ? 0 : h.ns.length, length: 0))
            for _ in 0 ..< 200 {
                let last = h.tv.selectedRange()
                h.tv.doCommand(by: command)
                let caret = h.tv.selectedRange()
                guard caret != last else { break }
                for source in [":badge[Beta]", video, ":::callout\nbody\n\nmore\n:::", ":badge[x]"].map(h.range)
                    where source.location < caret.location && caret.location < NSMaxRange(source)
                {
                    #expect(!h.isHidden(source), "\(caret)")
                }
            }
            let isVertical = [#selector(NSResponder.moveDown(_:)), #selector(NSResponder.moveUp(_:))].contains(command)
            let end = h.tv.selectedRange().location
            let lastLine = h.range(of: "Outro").location
            #expect(isForward ? end >= (isVertical ? lastLine : h.ns.length) : end <= (isVertical ? 21 : 0))
        }

        @Test func anInlineComponentOpensAroundTheCaret() async throws {
            let h = try await mount("One :badge[Beta] two")
            defer { h.window.close() }
            let source = h.range(of: ":badge[Beta]")
            // Beside it, on either side, is still outside.
            for location in [source.location, NSMaxRange(source)] {
                h.tv.setSelectedRange(NSRange(location: location, length: 0))
                #expect(h.isHidden(source))
            }
            h.tv.doCommand(by: #selector(NSResponder.moveLeft(_:)))
            #expect(!h.isHidden(source))
            #expect(h.tv.selectedRange().location == NSMaxRange(source) - 1)
            h.tv.setSelectedRange(NSRange(location: 0, length: 0))
            #expect(h.isHidden(source))
            h.tv.setSelectedRange(NSRange(location: source.location, length: 0))
            h.tv.doCommand(by: #selector(NSResponder.moveRight(_:)))
            #expect(!h.isHidden(source))
            #expect(h.tv.selectedRange().location == source.location + 1)
            h.tv.setSelectedRange(NSRange(location: h.ns.length, length: 0))
            await h.settle()
            #expect(h.isHidden(source))
            #expect(h.box(at: source.location)?.viewController.view.isHidden == false)
        }

        @Test(arguments: ["::youtube[Demo]{id=abc}", ":::callout\nbody\n:::", ":badge[x]"])
        func backspaceSelectsAndThenDeletes(source: String) async throws {
            let text = "Intro\n\n\(source)\n\nOutro"
            let h = try await mount(text)
            defer { h.window.close() }
            let range = h.range(of: source)
            h.tv.setSelectedRange(NSRange(location: NSMaxRange(range), length: 0))
            h.tv.doCommand(by: #selector(NSResponder.deleteBackward(_:)))
            #expect(h.tv.string == text)
            #expect(h.tv.selectedRange() == range)
            #expect(h.isHidden(range))
            h.tv.doCommand(by: #selector(NSResponder.deleteBackward(_:)))
            #expect(h.tv.string == "Intro\n\n\n\nOutro")
            await h.settle()
            #expect(h.tv.componentOverlays.isEmpty)
            #expect(h.model.text == h.tv.string)
            h.undo()
            #expect(h.tv.string == text)
            await h.settle()
            #expect(h.isHidden(range))
            #expect(h.box(at: range.location)?.viewController.view.isHidden == false)
        }

        @Test func returnOpensASelectedComponent() async throws {
            let text = "Intro\n\n\(video)\n\nOutro"
            let h = try await mount(text)
            defer { h.window.close() }
            let range = h.range(of: video)
            h.tv.setSelectedRange(range)
            #expect(h.isHidden(range))
            h.tv.doCommand(by: #selector(NSResponder.insertNewline(_:)))
            #expect(h.tv.string == text)
            #expect(h.tv.session.component.revealed == range.location)
            #expect(!h.isHidden(range))
            #expect(NSLocationInRange(h.tv.selectedRange().location, range))
        }

        /// Text can't join a block's line without breaking the directive.
        @Test(arguments: [
            ("Intro\n\n::youtube[Demo]{id=abc}\nhi\nOutro", true, "::youtube[Demo]{id=abc}"),
            ("Intro\nhi\n::youtube[Demo]{id=abc}\n\nOutro", false, "::youtube[Demo]{id=abc}"),
            ("Intro\n\n:::callout\nb\n:::\nhi\nOutro", true, ":::callout\nb\n:::"),
        ])
        func typingBesideABlockGetsItsOwnLine(expected: String, isBehind: Bool, source: String) async throws {
            let h = try await mount("Intro\n\n\(source)\n\nOutro")
            defer { h.window.close() }
            let range = h.range(of: source)
            if isBehind {
                h.tv.setSelectedRange(NSRange(location: NSMaxRange(range), length: 0))
            } else {
                // Any key that moves the caret there opens the block, so only a click leaves it closed.
                h.tv.coordinator?.withStorageMutation { h.tv.setSelectedRange(NSRange(
                    location: range.location,
                    length: 0,
                )) }
            }
            h.type("hi")
            #expect(h.tv.string == expected)
            await h.settle()
            #expect(h.isHidden(h.range(of: source)))
        }

        /// Neither the line above nor the one below is free, so the text gets one in between.
        @Test(arguments: [false, true])
        func typingBetweenTwoBlocksLeavesBothAlone(isBehindTheFirst: Bool) async throws {
            let first = "::youtube{id=a}", second = "::youtube{id=b}"
            let h = try await mount("\(first)\n\(second)")
            defer { h.window.close() }
            let location = isBehindTheFirst ? NSMaxRange(h.range(of: first)) : h.range(of: second).location
            // As a click does, see above.
            h.tv.coordinator?.withStorageMutation { h.tv.setSelectedRange(NSRange(location: location, length: 0)) }
            h.type("hi")
            #expect(h.tv.string == "\(first)\nhi\n\(second)")
            #expect(h.tv.selectedRange() == NSRange(location: NSMaxRange(h.range(of: "hi")), length: 0))
            await h.settle()
            for source in [first, second] {
                #expect(h.isHidden(h.range(of: source)))
                #expect(h.box(at: h.range(of: source).location)?.viewController.view.isHidden == false)
            }
        }

        @Test func sourceTypedByHandStaysOpenUntilTheCaretLeaves() async throws {
            let h = try await mount("Intro\n\n")
            defer { h.window.close() }
            h.tv.setSelectedRange(NSRange(location: h.ns.length, length: 0))
            h.type("::youtube{id=abc start=4→")
            let range = h.range(of: "::youtube{id=abc start=4}")
            #expect(!h.isHidden(range))
            #expect(h.tv.session.component.revealed == range.location)
            h.type("\n")
            #expect(h.isHidden(range))
            // Deleting back to it is no reason to open it.
            h.tv.doCommand(by: #selector(NSResponder.deleteBackward(_:)))
            #expect(h.tv.selectedRange().location == NSMaxRange(range))
            #expect(h.isHidden(range))
            await h.settle()
            #expect(h.box(at: range.location)?.viewController.view.isHidden == false)
        }

        @Test func typingAContainerRestylesWhatIsBelow() async throws {
            let h = try await mount("Top\n\n\nAfter **bold**\n\n:badge[x]")
            defer { h.window.close() }
            func isBold() -> Bool {
                let font: NSFont? = h.attribute(.font, at: h.range(of: "bold").location)
                return font?.fontDescriptor.symbolicTraits.contains(.bold) == true
            }
            #expect(isBold())
            h.tv.setSelectedRange(NSRange(location: 5, length: 0))
            h.type(":::callout")
            // Nothing closes it yet, so everything below is its body.
            #expect(!isBold())
            #expect(!h.isHidden(h.range(of: ":badge[x]")))
            h.tv.insertText("\nx\n:::", replacementRange: h.tv.selectedRange())
            #expect(isBold())
            #expect(h.isHidden(h.range(of: ":badge[x]")))
            h.tv.doCommand(by: #selector(NSResponder.deleteBackward(_:)))
            #expect(!isBold())
            h.type(":")
            h.tv.setSelectedRange(NSRange(location: 0, length: 0))
            await h.settle()
            #expect(h.isHidden(h.range(of: ":::callout\nx\n:::")))
            #expect(isBold())
        }

        @Test func quotesStayStraightInAttributes() async throws {
            let h = try await mount("He said ")
            defer { h.window.close() }
            h.tv.setSelectedRange(NSRange(location: h.ns.length, length: 0))
            #expect(h.tv.isAutomaticQuoteSubstitutionEnabled)
            for (typed, isSubstituted) in [
                (":badge[a", true), ("→{", false), ("label=\"", false), ("x } y", false), ("\"", false), ("→", true), (
                    " and",
                    true,
                ),
            ] {
                h.type(typed)
                #expect(h.tv.isAutomaticQuoteSubstitutionEnabled == isSubstituted, "\(h.tv.string)")
            }
            #expect(h.tv.string == "He said :badge[a]{label=\"x } y\"} and")
            h.tv.setSelectedRange(NSRange(location: h.range(of: "x }").location, length: 0))
            #expect(!h.tv.isAutomaticQuoteSubstitutionEnabled)
        }

        // MARK: What a component writes

        @Test(arguments: [
            ("Intro :badge[b]{height=20.0} end", "Intro :badge[a]{gone=1 .old} end"),
            ("Intro\n\n::badge[b]{height=20.0}\n\nend", "Intro\n\n::badge[a]{gone=1}\n\nend"),
        ])
        func updateWritesThePropsAlone(expected: String, text: String) async throws {
            let h = try await mount(text)
            defer { h.window.close() }
            let box = try #require(h.box(at: h.range(of: ":badge").location))
            // The text has moved since the view was made.
            h.type("**New** ")
            await h.settle()
            h.model.badge?.update(Badge(height: 20, label: "b"))
            #expect(h.tv.string == "**New** " + expected)
            await h.settle()
            #expect(h.model.text == h.tv.string)
            let written = h.range(of: ":badge[b]{height=20.0}")
            #expect(h.isHidden(written))
            #expect(h.box(at: written.location) === box)
            #expect(box.size.height == 20)
            #expect(box.viewController.view.frame.height == 20)
            h.undo()
            #expect(h.tv.string == "**New** " + text)
        }

        @Test func updateReplacesAContainersBodyInOneUndoStep() async throws {
            let text = "Intro\n\n:::callout[Old]{tone=info gone=1}\nold\n:::\n\nOutro"
            let h = try await mount(text)
            defer { h.window.close() }
            let source = h.range(of: ":::callout").location
            let box = try #require(h.box(at: source))
            let edits = [("plain", ":::"), ("a\n:::note\nb\n:::", "::::"), ("", ":::")]
            for (body, fence) in edits {
                h.model.callout?.update(Callout(label: "New"), body: body)
                let written = "\(fence)callout[New]\n\(body)\n\(fence)"
                #expect(h.tv.string == "Intro\n\n\(written)\n\nOutro")
                #expect(h.isHidden(h.range(of: written)))
                await h.settle()
                #expect(h.model.text == h.tv.string)
                #expect(h.box(at: source) === box)
            }
            #expect(Set(h.model.identities).count == 1)
            // What it says already is no edit.
            h.model.callout?.update(Callout(label: "New"), body: "")
            for _ in edits { h.undo() }
            #expect(h.tv.string == text)
            await h.settle()
            #expect(h.model.text == text)
            #expect(h.box(at: source)?.viewController.view.isHidden == false)
        }

        /// Nothing the views said earlier may replace what the user is writing in their place.
        @Test(arguments: [
            ("::youtube{id=abc start=4}", "::youtube{id=abc}"),
            (":::callout\nbo!dy\n:::", ":::callout\nbody\n:::"),
        ])
        func openSourceIgnoresItsComponent(edited: String, source: String) async throws {
            let h = try await mount("Intro\n\n\(source)\n\nOutro")
            defer { h.window.close() }
            let range = h.range(of: source)
            let callout = h.model.callout, video = h.model.youTube
            func write() {
                callout?.update(Callout(label: "New"), body: "new")
                video?.update(YouTube(id: "new"))
            }
            if let callout { callout.startEditing() } else { video?.startEditing() }
            try #require(h.tv.session.component.revealed == range.location)
            write()
            #expect(h.ns.substring(with: range) == source)
            let insertion = edited.commonPrefix(with: source).utf16.count
            h.tv.setSelectedRange(NSRange(location: range.location + insertion, length: 0))
            h.tv.insertText(
                (edited as NSString).substring(with: NSRange(
                    location: insertion,
                    length: edited.utf16.count - source.utf16.count,
                )),
                replacementRange: h.tv.selectedRange(),
            )
            write()
            await h.settle()
            write()
            #expect(h.tv.string == "Intro\n\n\(edited)\n\nOutro")
            #expect(h.tv.session.component.revealed == range.location)

            // Back in view, it has a say again, also twice in a row.
            h.tv.setSelectedRange(NSRange(location: 0, length: 0))
            write()
            video?.update(YouTube(id: "newer"))
            callout?.update(Callout(), body: "newer")
            #expect(h.tv
                .string == "Intro\n\n\(callout == nil ? "::youtube{id=newer}" : ":::callout\nnewer\n:::")\n\nOutro")
        }

        @Test func sourceThatDoesNotFitItsPropsIgnoresItsComponent() async throws {
            let h = try await mount("Intro\n\n::youtube{id=abc start=4}\n\nOutro")
            defer { h.window.close() }
            let video = try #require(h.model.youTube)
            h.tv.setSelectedRange(NSRange(location: h.range(of: "}").location, length: 0))
            h.type("x")
            h.tv.setSelectedRange(NSRange(location: 0, length: 0))
            await h.settle()
            let source = h.range(of: "::youtube{id=abc start=4x}")
            try #require(h.attribute(.componentError, at: NSMaxRange(source) - 1) as String? != nil)
            // The last valid view is still around.
            try #require(h.box(at: source.location) != nil)
            video.update(YouTube(id: "new"))
            #expect(h.tv.string == "Intro\n\n::youtube{id=abc start=4x}\n\nOutro")
        }

        @Test func aReadOnlyEditorIgnoresItsComponents() async throws {
            let text = "Intro\n\n:::callout\nold\n:::"
            let h = try await mount(text)
            defer { h.window.close() }
            let stale = h.model.callout
            h.model.isEditable = false
            await h.settle()
            #expect(h.model.callout?.isEditable == false)
            // A view may hold on to the context of an editor that still took edits.
            for context in [h.model.callout, stale] {
                context?.update(Callout(), body: "new")
                context?.startEditing()
            }
            #expect(h.tv.string == text)
            #expect(h.tv.session.component.revealed == nil)
            #expect(h.isHidden(h.range(of: ":::callout\nold\n:::")))
        }

        // MARK: Focus

        @Test(arguments: [false, true])
        func aTapPutsTheCaretBehindWithoutTakingTheKeyboard(showsEditor: Bool) async throws {
            let source = ":::callout\nbody\n:::"
            let h = try await mount("Intro\n\n\(source)\n\nOutro", showsEditor: showsEditor)
            defer { h.window.close() }
            let view = try #require(h.box(at: h.range(of: source).location)).viewController.view
            let child: NSView = showsEditor
                ? try #require(find(NativeTextView.self, in: view)) : try #require(find(NSTextField.self, in: view))
            h.window.makeFirstResponder(child)
            let responder = try #require(h.window.firstResponder as? NSView)
            try #require(responder.isDescendant(of: view))
            try press(view, in: h.window)
            #expect(h.tv.selectedRange() == NSRange(location: NSMaxRange(h.range(of: source)), length: 0))
            #expect(h.window.firstResponder === responder)
            #expect(h.isHidden(h.range(of: source)))
            #expect(h.tv.session.component.revealed == nil)

            // With nothing in the component being edited, the click is for the editor.
            h.window.makeFirstResponder(nil)
            try press(view, in: h.window)
            #expect(h.window.firstResponder === h.tv)
            await h.settle()
            #expect(view.isHidden == false)
        }

        /// The focus a component takes from a cell above it writes that cell, which moves the component.
        @Test(arguments: [false, true])
        func aCellThatIsWrittenFirstMovesNothingElse(isTap: Bool) async throws {
            let h = try await mount("| a | b |\n|---|---|\n| 1 | 2 |\n\n\(video)\n\nOutro")
            defer { h.window.close() }
            let before = h.range(of: video)
            let view = try #require(h.box(at: before.location)).viewController.view
            let grid = try #require(h.window.contentView.flatMap { find(TableGridView.self, in: $0) })
            grid.beginEditing(column: 0, row: 1)
            let editor = try #require(find(TableCellField.self, in: grid)?.currentEditor() as? NSTextView)
            editor.insertText("a longer cell", replacementRange: NSRange(location: 0, length: 1))
            try #require(h.range(of: video) == before)
            if isTap { try press(view, in: h.window) } else { h.model.youTube?.startEditing() }
            #expect(h.tv.string.contains("a longer cell"))
            let after = h.range(of: video)
            #expect(after.location > before.location)
            #expect(h.window.firstResponder === h.tv)
            #expect(h.tv.session.component.revealed == (isTap ? nil : after.location))
            #expect(h.isHidden(after) == isTap)
            let caret = h.tv.selectedRange()
            #expect(caret.length == 0)
            #expect(isTap ? caret.location == NSMaxRange(after) : NSLocationInRange(caret.location, after))
            await h.settle()
            #expect(h.tv.selectedRange() == caret)
            #expect(h.isHidden(after) == isTap)
            #expect(view.isHidden != isTap)
        }

        @Test func aClickStillReachesTheComponent() async throws {
            let source = ":::callout\nbody\n:::"
            let h = try await mount("Intro\n\n\(source)\n\nOutro")
            defer { h.window.close() }
            let view = try #require(h.box(at: h.range(of: source).location)).viewController.view
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                try h.window.sendEvent(#require(NSEvent.mouseEvent(
                    with: type, location: view.convert(CGPoint(x: 12, y: 12), to: nil), modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: h.window.windowNumber, context: nil,
                    eventNumber: 0, clickCount: 1, pressure: 1,
                )))
            }
            await h.settle()
            #expect(h.model.presses == 1)
            #expect(h.tv.selectedRange() == NSRange(location: NSMaxRange(h.range(of: source)), length: 0))
            #expect(h.window.firstResponder === h.tv)
            #expect(h.isHidden(h.range(of: source)))
        }

        /// No frame may show the space without the view that belongs there.
        @Test func aViewIsBackInTheTurnThatClosesItsSource() async throws {
            let source = "::youtube[Demo]{id=abc}"
            let h = try await mount("Intro\n\n\(source)\n\nOutro")
            defer { h.window.close() }
            let range = h.range(of: source)
            let view = try #require(h.box(at: range.location)).viewController.view
            h.tv.setSelectedRange(NSRange(location: range.location + 3, length: 0))
            await h.settle()
            try #require(view.isHidden && !h.isHidden(range))
            h.tv.setSelectedRange(NSRange(location: 0, length: 0))
            #expect(h.isHidden(range))
            #expect(!view.isHidden)
        }

        @Test func anEditorInAContainerWritesItsBody() async throws {
            let h = try await mount("Intro\n\n:::callout[A]{tone=info}\nbody\n:::\n\nOutro", showsEditor: true)
            defer { h.window.close() }
            let source = h.range(of: ":::callout").location
            let box = try #require(h.box(at: source))
            let nested = try #require(find(NativeTextView.self, in: box.viewController.view))
            #expect(nested.string == "body")
            let height = box.size.height
            h.window.makeFirstResponder(nested)
            nested.setSelectedRange(NSRange(location: 4, length: 0))
            for (typed, body) in [(" **a**", "body **a**"), ("\nb\nc\n:::", "body **a**\nb\nc\n:::")] {
                nested.insertText(typed, replacementRange: nested.selectedRange())
                await h.settle()
                let fence = body.contains(":::") ? "::::" : ":::"
                #expect(h.tv.string == "Intro\n\n\(fence)callout[A]{tone=info}\n\(body)\n\(fence)\n\nOutro")
                #expect(h.model.text == h.tv.string)
                // The editor being typed in is the same one, and still has the keyboard and its caret.
                #expect(find(NativeTextView.self, in: box.viewController.view) === nested)
                #expect(h.window.firstResponder === nested)
                #expect(nested.string == body)
                #expect(nested.selectedRange() == NSRange(location: body.utf16.count, length: 0))
            }
            // It grew with its text, and the text around it made room.
            #expect(box.size.height > height + 40)
            #expect(h.space(at: h.ns.range(of: "::::", options: .backwards).location) == box.size)
            #expect(box.viewController.view.frame.size == box.size)
            #expect(h.box(at: source) === box)
            #expect(Set(h.model.identities).count == 1)

            // Its undo is its own, and what it undoes is one more thing the component writes.
            #expect(nested.undoManager !== h.tv.undoManager)
            nested.undoManager?.undo()
            await h.settle()
            #expect(!nested.string.contains(":::"))
            #expect(h.tv.string.contains("\n\(nested.string)\n:::"))
            // Undone from outside, there is nothing left for the nested editor to undo.
            h.undo()
            await h.settle()
            #expect(nested.string == "body **a**\nb\nc\n:::")
            #expect(nested.undoManager?.canUndo == false)
        }
    }
#endif
