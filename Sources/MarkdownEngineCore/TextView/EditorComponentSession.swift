#if os(macOS)
    import AppKit
#else
    import UIKit
    import UIKit.UIGestureRecognizerSubclass
#endif

/// The shell's side of a directive shown as its component. What is open as Markdown is the pipe's
/// to know; where a component is, and what it wants written, is only ever read from the storage.
@MainActor
extension PlatformEditorCoordinator {
    /// The directive a token stands for and its component, if this editor shows it as one.
    func registeredComponent(
        at index: Int, in text: NSString, tokens: [MarkdownToken],
    ) -> (directive: MarkdownDirective, registration: MarkdownComponentRegistration)? {
        let token = tokens[index]
        guard configuration.renderingMode == .formatted, let componentRegistry, NSMaxRange(token.range) <= text.length,
              // A table shows the text of its cells as an image, or as Markdown.
              token.kind != .textDirective || tokens.table(containing: token.range.location) == nil,
              let directive = MarkdownDirective(source: text.substring(with: token.range)),
              let registration = componentRegistry[directive] else { return nil }
        return (directive, registration)
    }

    /// How to style the directives that `paragraphs` reach, or all of them.
    func styledComponents(
        active: Set<Int>, in view: PlatformEditorTextView, paragraphs: [NSRange]? = nil, tokens: [MarkdownToken],
    ) -> [Int: StyledComponent] {
        guard componentRegistry != nil else { return [:] }
        let reach = MarkdownStyler.scopeBounds(of: paragraphs, documentLength: view.mdTextStorage?.length ?? 0)
        let indices = tokens.indices.filter { index in
            guard tokens[index].kind.isDirective else { return false }
            return reach.map { NSIntersectionRange($0, tokens[index].range).length > 0 } ?? true
        }
        return view.componentOverlays.resolve(
            indices, active: active, in: view, tokens: tokens,
            width: MarkdownStyler.containerWidth(of: view.layoutBridge),
        )
    }

    /// Takes over what SwiftUI declared with its last update. True if directives show differently now,
    /// which takes a restyle.
    func updateComponents(in view: PlatformEditorTextView, isEditable: Bool,
                          registry: MarkdownComponentRegistry?) -> Bool
    {
        let isSameSet = registry?.keys == componentRegistry?.keys
        componentRegistry = registry
        return !view.componentOverlays.refresh(isEditable: isEditable, registry: registry) || !isSameSet
    }
}

// MARK: - Editing around a component

@MainActor
extension PlatformEditorTextView {
    enum ComponentStep: CaseIterable {
        case left
        case right
        case up
    }

    /// The source an arrow would lead into from beside its component, or nil if the arrow does what it
    /// always does.
    func component(entered step: ComponentStep) -> NSRange? {
        guard isEditable, mdSelectedRange.length == 0 else { return nil }
        let caret = mdSelectedRange.location
        return shownComponents.first { token in
            switch step {
            case .left: NSMaxRange(token.range) == caret
            case .right: token.range.location == caret
            case .up: NSMaxRange(token.range) == caret && token.kind != .textDirective
            }
        }?.range
    }

    /// Opens the source of the component beside the caret. False if there is none on that side.
    @discardableResult
    func stepIntoComponent(_ step: ComponentStep) -> Bool {
        guard let source = component(entered: step) else { return false }
        openComponent(source, caret: step == .right ? source.location + 1 : NSMaxRange(source) - 1)
        return true
    }

    /// Whether a typed edit may go ahead. One that would cut into a component's hidden source selects the
    /// component instead, and one that would join the text beside a block to its source gets its own line.
    func permitsEditAroundComponents(_ range: NSRange, replacement: String) -> Bool {
        let shown = shownComponents
        guard !shown.isEmpty else { return true }
        if replacement == "\n", let selected = shown.first(where: { $0.range == range }) {
            openComponent(selected.range, caret: NSMaxRange(selected.range) - 1)
            return false
        }
        let cut = shown.map(\.range).filter {
            NSIntersectionRange($0, range).length > 0 && NSUnionRange($0, range) != range
        }
        if !cut.isEmpty {
            setSelectedRange(cut.reduce(range, NSUnionRange))
            return false
        }
        guard range.length == 0, MarkdownInputHandler.handleBlockAutoWrap(
            textView: self, affectedCharRange: range, replacementString: replacement,
            tokens: shown.filter { $0.kind != .textDirective },
        ) else { return true }
        #if !os(macOS)
            // AppKit reports the edit itself.
            mdEditTracker?.textChanged(self)
        #endif
        return false
    }

    #if os(macOS)
        /// Moves a caret the mouse left among hidden characters behind their component.
        func leaveHiddenSource() {
            let selection = mdSelectedRange
            guard selection.length == 0, let token = shownComponents.first(where: {
                $0.range.location < selection.location && selection.location < NSMaxRange($0.range)
            }) else { return }
            setSelectedRange(NSRange(location: NSMaxRange(token.range), length: 0))
        }
    #else
        /// Opens the source of the block the caret was dropped on. Its hidden source has no width, so UIKit
        /// drops the caret at the end the finger was closer to. False if there is no block.
        func openComponentUnderDrop() -> Bool {
            let caret = mdSelectedRange.location
            guard isEditable, mdSelectedRange.length == 0, let source = shownComponents.first(where: {
                $0.kind != .textDirective && [$0.range.location, NSMaxRange($0.range)].contains(caret)
            })?.range else { return false }
            openComponent(source, caret: min(max(caret, source.location + 1), NSMaxRange(source) - 1))
            return true
        }
    #endif

    /// The directives whose source is hidden behind their component right now.
    private var shownComponents: [MarkdownToken] {
        guard !componentOverlays.isEmpty else { return [] }
        return mdEditTracker?.documentTokens(in: self).filter(isShown) ?? []
    }

    /// Whether a directive's component is on show, rather than its source or what is wrong with that.
    private func isShown(_ token: MarkdownToken) -> Bool {
        token.kind.isDirective && token.range.location != session.component.revealed
            && mdTextStorage?.attribute(.componentAnchor, at: token.componentAnchor, effectiveRange: nil) != nil
    }

    private func openComponent(_ source: NSRange, caret: Int) {
        setSelectedRange(NSRange(location: caret, length: 0))
        mdEditTracker?.runtime.send(ComponentIntent.reveal(source: source.location))
    }
}

// MARK: - What a component asks for

@MainActor
extension PlatformEditorTextView {
    func componentActions(for id: Int) -> MarkdownComponentActions {
        MarkdownComponentActions(
            replaceSource: { [weak self] in self?.replaceComponent(id, with: $0) },
            revealSource: { [weak self] in self?.editComponent(id) },
        )
    }

    /// A tap leaves the caret behind the component. Whatever in it takes the keyboard may have it.
    func touchedComponent(_ id: Int) {
        guard isEditable else { return }
        #if os(macOS)
            // A click focuses a text view, unless something in the component has the keyboard already.
            if componentOverlays.box(id)?.viewController.view.holdsKeyboard != true { window?.makeFirstResponder(self) }
        #endif
        // Not before, since a table cell that loses the keyboard writes itself and moves what is below.
        guard let source = componentSource(id)?.range else { return }
        setSelectedRange(NSRange(location: NSMaxRange(source), length: 0))
    }

    /// The directive of a view, wherever it is by now.
    func componentSource(_ id: Int) -> MarkdownToken? {
        guard let storage = mdTextStorage else { return nil }
        var location: Int?
        storage.enumerateAttribute(.componentID, in: NSRange(
            location: 0,
            length: storage.length,
        )) { value, range, stop in
            guard value as? Int == id else { return }
            location = range.location
            stop.pointee = true
        }
        return mdEditTracker?.documentTokens(in: self).first { $0.kind.isDirective && $0.range.location == location }
    }

    private func editComponent(_ id: Int) {
        guard isEditable else { return }
        #if os(macOS)
            window?.makeFirstResponder(self)
        #else
            becomeFirstResponder()
        #endif
        guard let token = componentSource(id) else { return }
        openComponent(token.range, caret: min(token.contentRange.location, NSMaxRange(token.range) - 1))
        scrollRangeToVisible(mdSelectedRange)
    }

    /// Rewrites the whole directive as one undoable edit. A view that isn't on show has no say, or it
    /// would replace what the user is writing in its place.
    private func replaceComponent(_ id: Int, with markdown: String) {
        guard isEditable, let token = componentSource(id), isShown(token) else { return }
        let range = token.range
        guard !(string as NSString).substring(with: range).utf16.elementsEqual(markdown.utf16) else { return }
        let written = NSRange(location: range.location, length: markdown.utf16.count)
        keepingScrollPosition {
            #if os(macOS)
                breakUndoCoalescing()
            #endif
            guard mdReplace(range, with: markdown) else { return }
            #if os(macOS)
                breakUndoCoalescing()
                // A programmatic replace leaves `textDidChange` no edited range to scope to.
                coordinator?.restyleParagraphs([written], in: self)
            #else
                // A component writes from a button's action or a binding, where SwiftUI is in the middle of an
                // update that still delivers the old text. Published now, that would look like a new document.
                markdownCoordinator?.programmaticEditDidChange(defersPublication: true, in: self, range: written)
            #endif
        }
    }
}

// MARK: - Overlays

@MainActor
extension PlatformEditorTextView {
    /// Coalesces overlay updates to one per view update, after layout settles.
    func scheduleComponentOverlayUpdate() {
        guard !componentOverlays.isEmpty else { return }
        guard let tracker = mdEditTracker else { return performComponentOverlayUpdate() }
        tracker.runtime.present(PresentationWork(components: true))
    }

    func performComponentOverlayUpdate() {
        let outgrown = componentOverlays.update(in: self)
        guard !outgrown.isEmpty, let tracker = mdEditTracker else { return }
        tracker.restyleParagraphs(outgrown, in: self, keepsTopLine: true)
    }

    /// Runs `change`, which gives text above or on screen another height, and scrolls the line at the
    /// top back to where it was.
    func keepingTopLine(_ change: () -> Void) {
        #if os(macOS)
            let top = CGPoint(x: textContainerOrigin.x + 1, y: visibleRect.minY + 1)
            let character = characterIndexForInsertion(at: top)
        #else
            let top = CGPoint(x: textContainerInset.left + 1, y: contentOffset.y + adjustedContentInset.top + 1)
            let character = closestPosition(to: top).map { offset(from: beginningOfDocument, to: $0) } ?? 0
        #endif
        let before = layoutBridge?.paragraphTop(at: character)
        change()
        guard let before, let after = layoutBridge?.paragraphTop(at: character),
              abs(after - before) > 0.5 else { return }
        scrollPosition.y += after - before
    }

    /// Runs `change`, whose edit is in view already, without following the caret elsewhere.
    private func keepingScrollPosition(_ change: () -> Void) {
        let position = scrollPosition
        change()
        if scrollPosition != position { scrollPosition = position }
    }

    private var scrollPosition: CGPoint {
        get {
            #if os(macOS)
                enclosingScrollView?.contentView.bounds.origin ?? .zero
            #else
                contentOffset
            #endif
        }
        set {
            #if os(macOS)
                guard let scrollView = enclosingScrollView else { return }
                scrollView.contentView.scroll(to: newValue)
                scrollView.reflectScrolledClipView(scrollView.contentView)
                (scrollView as? ClampedScrollView)?.clampToInsets()
            #else
                setContentOffset(newValue, animated: false)
            #endif
        }
    }

    /// Hears of every touch in a component's view without getting in its way.
    func observeTouches(ofComponent id: Int, on view: PlatformView) {
        view.addGestureRecognizer(ComponentTouchRecognizer { [weak self] in self?.touchedComponent(id) })
    }
}

#if os(macOS)
    /// Fails as soon as the mouse is down, so whatever is under it gets the click.
    private final class ComponentTouchRecognizer: NSGestureRecognizer {
        private let onTouch: () -> Void

        init(onTouch: @escaping () -> Void) {
            self.onTouch = onTouch
            super.init(target: nil, action: nil)
            delaysPrimaryMouseButtonEvents = false
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) { fatalError("init(coder:) is not supported") }

        override func mouseDown(with _: NSEvent) {
            onTouch()
            state = .failed
        }
    }
#else
    /// Only ever watches and never recognizes anything, so whatever is under the finger gets the tap.
    private final class ComponentTouchRecognizer: UIGestureRecognizer {
        private let onTouch: () -> Void
        private var start = CGPoint.zero

        init(onTouch: @escaping () -> Void) {
            self.onTouch = onTouch
            super.init(target: nil, action: nil)
            cancelsTouchesInView = false
            delaysTouchesEnded = false
        }

        override func canBePrevented(by _: UIGestureRecognizer) -> Bool {
            false
        }

        override func touchesBegan(_: Set<UITouch>, with _: UIEvent) {
            start = location(in: nil)
        }

        override func touchesEnded(_: Set<UITouch>, with _: UIEvent) {
            onTouch()
            state = .failed
        }

        /// A swipe scrolls the text instead.
        override func touchesMoved(_: Set<UITouch>, with _: UIEvent) {
            let point = location(in: nil)
            if hypot(point.x - start.x, point.y - start.y) > 10 { state = .failed }
        }
    }
#endif
