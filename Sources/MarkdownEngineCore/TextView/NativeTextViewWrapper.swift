#if os(macOS)
//
    //  NativeTextViewWrapper.swift
    //  MarkdownEngine
//
    //  Created by Luca Chen on 18.02.26.
//

    import AppKit

    // Brings the editor into SwiftUI and wires up the text view with the
    // right setup, styling, and callbacks.
//
    // Public selection / replacement value types live in
    // `NativeTextViewSelectionTypes.swift`.
    import SwiftUI

    /// SwiftUI bridge for MarkdownEngine's AppKit-backed editor.
    ///
    /// Wraps a TextKit 2 `NSTextView` inside an `NSScrollView` and exposes a
    /// SwiftUI-friendly API of bindings (text, link state, replacement requests)
    /// and callback closures (link clicks, caret movement, inline-selection and
    /// code-block change notifications). All visual styling and external
    /// dependencies are routed through ``MarkdownEditorConfiguration``.
    public struct NativeTextViewWrapper: NSViewRepresentable {
        public typealias Coordinator = NativeTextViewCoordinator
        public typealias NSViewType = NSScrollView

        /// Declarative behind-text highlights and aligned SwiftUI views anchored to source ranges.
        public var annotations: [MarkdownAnnotation]
        /// The full editor configuration (theme + services + style toggles). Engine
        /// embedders construct this themselves and pass it in; the wrapper does
        /// not read UserDefaults or know about app-specific colors/services.
        public var configuration: MarkdownEditorConfiguration
        /// Addresses this editor from outside (insert text, focus).
        public var controller: MarkdownEditorController?
        /// Opaque document identifier. Changing this invalidates undo history
        /// and resets per-document editor state. Set a stable, unique value
        /// per document when displaying multiple editors so undo stays
        /// scoped to each editor.
        public var documentId: String
        /// PostScript name of the base font used for body text.
        public var fontName: String
        /// Base font size in points. Headings, code blocks, and LaTeX are scaled
        /// off this value via ``MarkdownEditorConfiguration``.
        public var fontSize: CGFloat
        /// SwiftUI header hosted above the body and scrolling with it. The engine owns
        /// an `NSHostingView`, reserves its (intrinsic) height at the top of the text
        /// content, and refreshes the hosted content on every SwiftUI update. The header
        /// is a sibling of the text view in the scrolled container, so it is fully
        /// interactive. Inject any required SwiftUI environment into this content
        /// before passing it in.
        public var header: AnyView?
        /// Visible header height when collapsed — typically just the top row. Content
        /// below this is clipped. The embedder measures and supplies it so the top row
        /// stays fully visible while the lower content reveals/hides.
        public var headerCollapsedHeight: CGFloat
        /// Whether the header is expanded to its full content height or collapsed to
        /// ``headerCollapsedHeight``. Toggling animates the reveal.
        public var headerExpanded: Bool
        /// Corner radius and padding applied when painting behind-text highlights.
        public var highlightConfig: MarkdownHighlightConfig
        /// When `false` the editor renders read-only with no caret.
        public var isEditable: Bool
        /// Fires when the set of visible code blocks changes, so embedders can
        /// overlay copy buttons (see ``CodeBlockButton``).
        public var onCodeBlockSelectionChange: (([CodeBlockSelection]) -> Void)?
        /// Called with files dropped onto the editor. Store them (e.g. copy them
        /// into an attachments folder) and return the markdown to insert at the
        /// drop point — `DroppedFile.markdownLink(to:)` builds a link — or nil to
        /// ignore the drop. Without a handler, file drops behave as in NSTextView.
        public var onDropFiles: FileDropHandler?
        /// Fires when the user clicks a link, with its destination. When nil,
        /// AppKit opens the URL itself.
        public var onLinkClick: ((String) -> Void)?
        /// Optional paste hook. Return a Markdown image string (e.g.
        /// `"![](attachments/photo.png)"`) to insert at the caret, or `nil` to fall through
        /// to the system's default plain-text paste.
        public var onPasteImage: ((NSPasteboard) -> String?)?
        /// Fires after the user toggles any of the three spell/grammar/auto-correction
        /// menu items. Embedders persist the policy and pass it back via
        /// ``MarkdownEditorConfiguration/spellChecking`` on next launch.
        public var onSpellCheckingPolicyChanged: ((SpellCheckingPolicy) -> Void)?
        /// Ghost text shown at the first-line position while the document is empty;
        /// the first typed character hides it. Lives inside the scrolled content, so
        /// it sits below the header band and tracks its expand/collapse animation.
        public var placeholder: NSAttributedString?
        /// documentIds whose scroll offset to keep; others are forgotten. `nil` keeps all.
        public var retainedScrollDocumentIds: Set<String>?
        /// Two-way binding to the document text, exactly as stored on disk.
        @Binding public var text: String

        var componentRegistry: MarkdownComponentRegistry?
        var toolbarConfiguration: MarkdownToolbarConfiguration?

        public init(
            text: Binding<String>,
            configuration: MarkdownEditorConfiguration = .default,
            fontName: String = "SF Pro",
            fontSize: CGFloat = 16,
            documentId: String = "default",
            isEditable: Bool = true,
            controller: MarkdownEditorController? = nil,
            highlightConfig: MarkdownHighlightConfig = MarkdownHighlightConfig(),
            @MarkdownAnnotationsBuilder annotations: () -> [MarkdownAnnotation] = { [] },
            onPasteImage: ((NSPasteboard) -> String?)? = nil,
            onDropFiles: FileDropHandler? = nil,
            onLinkClick: ((String) -> Void)? = nil,
            onCodeBlockSelectionChange: (([CodeBlockSelection]) -> Void)? = nil,
            onSpellCheckingPolicyChanged: ((SpellCheckingPolicy) -> Void)? = nil,
            placeholder: NSAttributedString? = nil,
            header: AnyView? = nil,
            headerCollapsedHeight: CGFloat = 0,
            headerExpanded: Bool = true,
            retainedScrollDocumentIds: Set<String>? = nil,
        ) {
            _text = text
            self.configuration = configuration
            self.fontName = fontName
            self.fontSize = fontSize
            self.documentId = documentId
            self.isEditable = isEditable
            self.controller = controller
            self.highlightConfig = highlightConfig
            self.annotations = annotations()
            self.onPasteImage = onPasteImage
            self.onDropFiles = onDropFiles
            self.onLinkClick = onLinkClick
            self.onCodeBlockSelectionChange = onCodeBlockSelectionChange
            self.onSpellCheckingPolicyChanged = onSpellCheckingPolicyChanged
            self.placeholder = placeholder
            self.header = header
            self.headerCollapsedHeight = headerCollapsedHeight
            self.headerExpanded = headerExpanded
            self.retainedScrollDocumentIds = retainedScrollDocumentIds
        }

        /// Attaches declarative behind-text highlights and aligned SwiftUI views anchored to source ranges.
        public func annotations(@MarkdownAnnotationsBuilder _ annotations: () -> [MarkdownAnnotation]) -> Self {
            var copy = self
            copy.annotations = annotations()
            return copy
        }

        /// Declares a styled (or default when `nil`) toolbar driven by the editor.
        public func toolbar(
            style: any MarkdownToolbarStyle? = nil,
            @MarkdownToolbarBuilder _ items: @escaping @MainActor (MarkdownToolbarContext) -> [MarkdownToolbarItem],
        ) -> Self {
            var copy = self
            copy.toolbarConfiguration = MarkdownToolbarConfiguration(items: items, style: style)
            return copy
        }

        public func makeNSView(context: Context) -> NSScrollView {
            let scrollView = ClampedScrollView()
            scrollView.borderType = .noBorder
            scrollView.hasVerticalScroller = configuration.scrollers.hasVerticalScroller
            scrollView.hasHorizontalScroller = configuration.scrollers.hasHorizontalScroller
            scrollView.autohidesScrollers = configuration.scrollers.autohidesScrollers
            scrollView.drawsBackground = false
            scrollView.automaticallyAdjustsContentInsets = false
            scrollView.contentInsets = NSEdgeInsets(
                top: configuration.safeAreaInsets.top,
                left: configuration.safeAreaInsets.leading,
                bottom: configuration.safeAreaInsets.bottom,
                right: configuration.safeAreaInsets.trailing,
            )

            // Let NSTextView auto-initialize its own TextKit 2 stack via init(frame:).
            let textView = NativeTextView(frame: .zero)

            // Configure the auto-created text container.
            guard let textContainer = textView.textContainer,
                  let textLayoutManager = textView.textLayoutManager
            else {
                fatalError("NSTextView did not create a TextKit 2 stack on this OS version")
            }
            textContainer.lineFragmentPadding = 0
            if let readingWidth = configuration.readingWidth {
                // Fix wrap width at readingWidth so text never re-wraps on resize; only the column's position moves.
                textContainer.widthTracksTextView = false
                textContainer.size = CGSize(width: readingWidth, height: .greatestFiniteMagnitude)
            } else {
                textContainer.widthTracksTextView = true
            }
            textView.textContainerInset = CGSize(
                width: configuration.textInsets.horizontal,
                height: configuration.textInsets.vertical,
            )
            textContainer.heightTracksTextView = false

            textLayoutManager.delegate = textView.layoutDelegate
            textView.configuration = configuration
            textView.overscrollPercent = configuration.overscroll.percent
            textView.maxOverscrollPoints = configuration.overscroll.maxPoints
            textView.minOverscrollPoints = configuration.overscroll.minPoints
            context.coordinator.configuration = configuration
            Self.applyChrome(configuration, in: scrollView, to: textView)
            textView.isEditable = isEditable
            textView.isSelectable = true
            textView.isRichText = true
            textView.string = text
            textView.delegate = context.coordinator
            textView.isVerticallyResizable = true
            textView.maxSize = CGSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
            textView.postsFrameChangedNotifications = true
            // Width and origin are driven by the container document view (see below).
            textView.autoresizingMask = []
            textView.backgroundColor = .clear
            // Body compositing for the scroll-away header (clipsToBounds + redraw policy)
            // is applied by ScrollingHeaderController when a header is first supplied, so
            // header-less embedders keep AppKit's default rendering.
            let font = PlatformFont.md(named: fontName, size: fontSize)
            textView.font = font
            textView.baseFont = font
            textView.allowsUndo = true
            textView.isAutomaticSpellingCorrectionEnabled = configuration.spellChecking.automaticSpellingCorrection
            textView.isContinuousSpellCheckingEnabled = configuration.spellChecking.continuousSpellChecking
            textView.isGrammarCheckingEnabled = configuration.spellChecking.grammarChecking
            textView.isAutomaticQuoteSubstitutionEnabled = true
            textView.isAutomaticDataDetectionEnabled = true
            textView.isAutomaticDashSubstitutionEnabled = false
            textView.onPasteImage = onPasteImage
            textView.onDropFiles = onDropFiles
            textView.highlightConfig = highlightConfig
            if #available(macOS 15.1, *) {
                textView.writingToolsBehavior = .complete
            }
            // Create TextKit 2 layout bridge
            let bridge = LayoutBridge(textLayoutManager)
            context.coordinator.layoutBridge = bridge
            textView.layoutBridge = bridge

            // The document view is ALWAYS a container (`NativeTextViewContainer`) hosting
            // the text view, the optional scroll-away header (a top band stacked ABOVE the
            // text view as a sibling — disjoint frames, so body/header overlap is
            // geometrically impossible), and, in reading-column mode, the full-width
            // wide-table overlays around the centered fixed-width column. The text view
            // keeps managing its own height; the container offsets it below the header
            // band and sizes itself to the sum.
            let vpSize = scrollView.contentView.bounds.size
            let container = NativeTextViewContainer(frame: CGRect(origin: .zero, size: vpSize))
            container.autoresizingMask = [.width]
            container.clipsToBounds = true
            container.textView = textView
            let initialWidth = configuration.readingWidth != nil ? textView.readingColumnWidth : vpSize.width
            textView.frame = CGRect(x: 0, y: 0, width: initialWidth, height: textView.frame.height)
            container.addSubview(textView)
            scrollView.documentView = container
            // Force full-document layout at init so paragraph heights are known
            // upfront; otherwise TextKit 2 viewport layout causes scroll drift.
            textLayoutManager.ensureLayout(for: textLayoutManager.documentRange)

            scrollView.contentView.scroll(to: CGPoint(x: 0, y: -scrollView.contentInsets.top))
            scrollView.clampToInsets()
            scrollView.reflectScrolledClipView(scrollView.contentView)

            context.coordinator.textView = textView
            let effectiveController = syncEditorController(
                annotations: annotations,
                deferUpdates: true,
                explicit: controller,
                fallback: &context.coordinator.fallbackController,
                textView: textView,
                toolbarConfiguration: toolbarConfiguration,
            )
            context.coordinator.subscribeToUndoNotifications()

            textView.recalcOverscroll(for: scrollView)
            textView.setPlaceholder(placeholder)
            // Initial reading-column centering; the resize observer below handles later changes.
            if configuration.readingWidth != nil {
                textView.centerReadingColumn(forClipWidth: scrollView.contentView.bounds.width)
            }
            scrollView.contentView.postsBoundsChangedNotifications = true
            let viewport = ObservedViewport(scrollView.contentView)
            let frameObserver = NotificationCenter.default.addObserver(
                forName: NSView.frameDidChangeNotification, object: scrollView.contentView, queue: nil,
            ) { [weak scrollView, weak textView, weak coordinator = context.coordinator] _ in
                MainActor.assumeIsolated {
                    guard let scrollView, let textView, let coordinator else { return }
                    // A viewport that showed the document's top keeps showing it when it
                    // resizes (e.g. a bar appears above the editor); AppKit would keep the
                    // old offset and hide the first lines.
                    viewport.frame = scrollView.contentView.frame
                    if viewport.atTop,
                       abs(scrollView.contentView.bounds.origin.y + scrollView.contentInsets.top) > 0.5
                    {
                        scrollView.contentView.scroll(to: CGPoint(
                            x: scrollView.contentView.bounds.origin.x,
                            y: -scrollView.contentInsets.top,
                        ))
                        scrollView.reflectScrolledClipView(scrollView.contentView)
                    }
                    // Refresh code-block overlays only on real viewport width changes, not on TextKit height-only
                    // echoes
                    // during typing.
                    let newWidth = scrollView.contentView.bounds.width
                    if abs(newWidth - viewport.width) > 0.5 {
                        viewport.width = newWidth
                        // Re-center the column by position (no redraw) so it stays smooth during live resize.
                        if textView.configuration.readingWidth != nil {
                            textView.centerReadingColumn(forClipWidth: newWidth)
                        }
                        coordinator.runtime.widthChanged()
                    }
                    if textView.annotationOverlays.hasDeferredOffscreenEntries {
                        textView.scheduleAnnotationOverlayReposition(forceAll: false)
                    }
                    if textView.componentOverlays.hasDeferredOffscreenEntries {
                        textView.scheduleComponentOverlayUpdate()
                    }
                    // Only react with overscroll recalc when the viewport itself resizes
                    // (window resize). Without this guard, TextKit-induced frame changes echo
                    // back here and re-trigger recalcOverscroll, causing a 149pt height
                    // oscillation after clicks. Compare the CONTAINER (the document view) height
                    // to the viewport — it tracks the viewport for short docs.
                    guard let container = scrollView.documentView as? NativeTextViewContainer,
                          abs(container.frame.height - scrollView.contentView.bounds.height) > 1 else { return }
                    textView.recalcOverscroll(for: scrollView)
                    scrollView.clampToInsets()
                }
            }
            let boundsObserver = NotificationCenter.default.addObserver(
                forName: NSView.boundsDidChangeNotification, object: scrollView.contentView, queue: nil,
            ) { [weak scrollView, weak textView, weak coordinator = context.coordinator] _ in
                MainActor.assumeIsolated {
                    guard let scrollView, let textView, let coordinator else { return }
                    // Only real scrolls (same viewport frame) decide whether we're at the top.
                    if scrollView.contentView.frame == viewport.frame {
                        viewport.atTop = scrollView.contentView.bounds.origin.y <= -scrollView.contentInsets.top + 0.5
                    }
                    textView.ensureVisibleLayout()
                    // In this turn, or their space scrolls in empty.
                    textView.componentOverlays.place(in: textView)
                    textView.scheduleAnnotationOverlayReposition(forceAll: false)
                    if coordinator.session.writingTools.isActive {
                        coordinator.fixWritingToolsChildWindowIfNeeded(textView: textView)
                    }
                    scrollView.clampToInsets()
                    // In this turn, or the copy buttons trail the text they belong to.
                    coordinator.updateCodeBlockSelection()
                }
            }
            context.coordinator.setScrollViewObservers([frameObserver, boundsObserver])
            reconcileHeader(coordinator: context.coordinator, textView: textView)
            textView.reconcileAnnotations(annotations, deferUpdates: true)
            if toolbarConfiguration != nil {
                let toolbarHost = MarkdownToolbarAppKitHost(scrollView: scrollView, textView: textView)
                context.coordinator.toolbarHost = toolbarHost
                toolbarHost.attach(controller: effectiveController)
            }
            return scrollView
        }

        public func updateNSView(_ nsView: NSScrollView, context: Context) {
            guard let textView = nsView.nativeTextView else { return }
            context.coordinator.wrapper = self
            context.coordinator.onLinkClick = onLinkClick
            // The toolbar and header can scroll the outgoing document before the binding arrives.
            context.coordinator.runtime.withDeferredPresentation {
                context.coordinator.updateCodeBlockSelectionHandler(onCodeBlockSelectionChange)
                let effectiveController = syncEditorController(
                    annotations: annotations,
                    deferUpdates: true,
                    explicit: controller,
                    fallback: &context.coordinator.fallbackController,
                    textView: textView,
                    toolbarConfiguration: toolbarConfiguration,
                )
                if toolbarConfiguration != nil {
                    if context.coordinator.toolbarHost == nil {
                        context.coordinator.toolbarHost = MarkdownToolbarAppKitHost(
                            scrollView: nsView,
                            textView: textView,
                        )
                    }
                    context.coordinator.toolbarHost?.attach(controller: effectiveController)
                } else if let toolbarHost = context.coordinator.toolbarHost {
                    toolbarHost.detach()
                    context.coordinator.toolbarHost = nil
                }
                reconcileHeader(coordinator: context.coordinator, textView: textView)

                // Drop remembered offsets for documents no longer retained (always keep
                // the current one). Only rebuilds the dict when something must go.
                if let retained = retainedScrollDocumentIds {
                    let needsPrune = context.coordinator.scrollOffsets.keys.contains { key in
                        key != documentId && !retained.contains(key)
                    }
                    if needsPrune {
                        context.coordinator.scrollOffsets = context.coordinator.scrollOffsets.filter {
                            $0.key == documentId || retained.contains($0.key)
                        }
                    }
                }

                context.coordinator.receiveBinding(
                    $text, documentId: documentId, in: textView, systemWritingTools: textView.isWritingToolsActive,
                )
            }
        }

        /// A parent that leaves the height open gets that of the text, so an editor inside a component
        /// or a `ScrollView` grows with what is typed.
        public func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSScrollView, context _: Context) -> CGSize? {
            guard proposal.height == nil, let width = proposal.width, width.isFinite, width > 0,
                  let textView = nsView.nativeTextView else { return nil }
            return CGSize(width: width, height: textView.fittingHeight(width: width))
        }

        /// Finishes an update once the pipe has decided what it means for the document.
        func apply(_ write: DocumentWrite, coordinator: Coordinator) {
            guard let textView = coordinator.editorView, let nsView = textView.enclosingScrollView else { return }
            let outgoingId: String? = if case let .switchDocument(from) = write { from } else { nil }
            let isNodeSwitch = outgoingId != nil
            let externalTextChanged = write == .replace

            textView.onPasteImage = onPasteImage
            textView.onDropFiles = onDropFiles
            textView.highlightConfig = highlightConfig
            textView.setPlaceholder(placeholder)
            if nsView.hasVerticalScroller != configuration.scrollers.hasVerticalScroller {
                nsView.hasVerticalScroller = configuration.scrollers.hasVerticalScroller
            }
            if nsView.hasHorizontalScroller != configuration.scrollers.hasHorizontalScroller {
                nsView.hasHorizontalScroller = configuration.scrollers.hasHorizontalScroller
            }
            if nsView.autohidesScrollers != configuration.scrollers.autohidesScrollers {
                nsView.autohidesScrollers = configuration.scrollers.autohidesScrollers
            }
            // Safe-area insets can change after creation (e.g. a bar shown above the text).
            let safeArea = configuration.safeAreaInsets
            if abs(textView.configuration.safeAreaInsets.top - safeArea.top) > 0.5
                || abs(textView.configuration.safeAreaInsets.bottom - safeArea.bottom) > 0.5
                || abs(textView.configuration.safeAreaInsets.leading - safeArea.leading) > 0.5
                || abs(textView.configuration.safeAreaInsets.trailing - safeArea.trailing) > 0.5
            {
                textView.configuration.safeAreaInsets = safeArea
                coordinator.configuration.safeAreaInsets = safeArea
            }
            let current = nsView.contentInsets
            let desiredBottom = safeArea.bottom + max(0, textView.toolbarBottomInset)
            if abs(current.top - safeArea.top) > 0.5 || abs(current.bottom - desiredBottom) > 0.5
                || abs(current.left - safeArea.leading) > 0.5 || abs(current.right - safeArea.trailing) > 0.5
            {
                let wasAtTop = nsView.contentView.bounds.origin.y <= -current.top + 0.5
                nsView.contentInsets = NSEdgeInsets(top: safeArea.top, left: safeArea.leading,
                                                    bottom: desiredBottom, right: safeArea.trailing)
                if wasAtTop { nsView.contentView.scroll(to: CGPoint(x: 0, y: -safeArea.top)) }
                nsView.reflectScrolledClipView(nsView.contentView)
                textView.recalcOverscroll(for: nsView)
            }
            // Reading column centers by POSITION (container subview), so the text inset is constant.
            let desiredTextInset = CGSize(
                width: configuration.textInsets.horizontal,
                height: configuration.textInsets.vertical,
            )
            if abs(textView.textContainerInset.width - desiredTextInset.width) > 0.5
                || abs(textView.textContainerInset.height - desiredTextInset.height) > 0.5
            {
                textView.textContainerInset = desiredTextInset
            }
            // Refresh services/theme when the embedder hands us a new configuration
            // (e.g. when the available images change). Cheap pointer-/
            // value-based comparison; full equality isn't required because the
            // embedder is the source of truth.
            let newImageFingerprint = configuration.services.contentFingerprint
            let imageChanged = newImageFingerprint != coordinator.lastImageFingerprint
            let modeChanged = configuration.renderingMode != coordinator.configuration.renderingMode
                || configuration.appearanceRevision != coordinator.configuration.appearanceRevision
            if imageChanged {
                coordinator.lastImageFingerprint = newImageFingerprint
                coordinator.configuration.services = configuration.services
                textView.configuration.services = configuration.services
                if let tlm = textView.textLayoutManager {
                    tlm.invalidateLayout(for: tlm.documentRange)
                }
                // Restyle live tv content — full rebuild would clobber paste-fresh images when `text` binding hasn't
                // caught up.
                let fullRange = NSRange(location: 0, length: (textView.string as NSString).length)
                // A mode change rebuilds the document below, and this queued restyle would land on top of it.
                if fullRange.length > 0, !modeChanged {
                    coordinator.restyleParagraphs([fullRange], in: textView)
                }
            }
            let componentsChanged = coordinator.updateComponents(
                in: textView, isEditable: isEditable, registry: componentRegistry,
            )
            if modeChanged {
                if isNodeSwitch || externalTextChanged {
                    coordinator.configuration = configuration
                    coordinator.lastImageFingerprint = configuration.services.contentFingerprint
                    textView.configuration = configuration
                    Self.applyChrome(configuration, in: nsView, to: textView)
                } else if coordinator.session.hasStyledDocument {
                    coordinator.fontName = fontName
                    coordinator.fontSize = fontSize
                    Self.applyChrome(configuration, in: nsView, to: textView)
                    switchRenderingMode(
                        coordinator: coordinator,
                        scrollView: nsView,
                        textView: textView,
                        to: configuration,
                    )
                }
            }
            textView.isEditable = isEditable
            textView.isSelectable = true
            textView.insertionPointColor = isEditable ? coordinator.configuration.theme.caretColor : .clear
            let fontChanged = (coordinator.fontName != fontName) || (coordinator.fontSize != fontSize)
            if !isNodeSwitch
                && !externalTextChanged
                && coordinator.session.hasStyledDocument
                && !fontChanged
            {
                if componentsChanged, !modeChanged {
                    let fullRange = NSRange(location: 0, length: (textView.string as NSString).length)
                    coordinator.restyleParagraphs([fullRange], in: textView)
                }
                textView.reconcileAnnotations(annotations, deferUpdates: true)
                return
            }
            let wasInitiallyFormatted = coordinator.session.hasStyledDocument
            if isNodeSwitch {
                // Save the outgoing document's scroll position — unless it just left
                // the retained set, in which case let it reset to top next time.
                if let outgoingId,
                   retainedScrollDocumentIds?.contains(outgoingId) ?? true
                {
                    coordinator.scrollOffsets[outgoingId] = nsView.contentView.bounds.origin.y
                }
                textView.undoManager?.removeAllActions()
                coordinator.cancelLinkClick()
                textView.cancelDeferredWork()
                // Drop old document's component, wide-table and annotation overlays synchronously.
                textView.componentOverlays.removeAll()
                textView.discardWideTableOverlays()
                textView.removeAllAnnotationOverlays(deferUpdates: true)
                // Park at top during the rebuild; the new document's own saved offset
                // (if any) is restored after its height is known (see below).
                nsView.contentView.scroll(to: CGPoint(x: 0, y: -nsView.contentInsets.top))
                nsView.reflectScrolledClipView(nsView.contentView)
                (nsView as? ClampedScrollView)?.clampToInsets()
            } else if externalTextChanged {
                textView.discardWideTableOverlays()
                // The history of an editor in a component is about the contents this replaces.
                if textView.isInComponent { textView.undoManager?.removeAllActions() }
            }

            let font = PlatformFont.md(named: fontName, size: fontSize)
            textView.font = font
            textView.baseFont = font

            // Sync coordinator's font fields BEFORE the rebuild so the helper
            // reads the current values from the View struct.
            coordinator.fontName = fontName
            coordinator.fontSize = fontSize
            let rebuildSource = (isNodeSwitch || externalTextChanged) ? text : textView.string
            let syncsBaseline = isNodeSwitch || externalTextChanged || !wasInitiallyFormatted
            let rebuild = {
                coordinator.rebuildTextStorageAndStyle(
                    textView,
                    from: rebuildSource,
                    held: coordinator.runtime.heldCaret,
                    invalidateLayout: isNodeSwitch,
                    revealed: coordinator.session.revealed,
                    syncsBindingBaseline: syncsBaseline,
                )
            }
            if isNodeSwitch { textView.replaceDocument(rebuild) } else { rebuild() }
            textView.recalcOverscroll(for: nsView)
            (nsView as? ClampedScrollView)?.clampToInsets()
            // Height is measured now, so restore the saved offset; clampToInsets keeps
            // it in range if the document got shorter.
            if isNodeSwitch, let savedY = coordinator.scrollOffsets[documentId] {
                nsView.contentView.scroll(to: CGPoint(x: nsView.contentView.bounds.origin.x, y: savedY))
                nsView.reflectScrolledClipView(nsView.contentView)
                (nsView as? ClampedScrollView)?.clampToInsets()
            }
            // Document rebuilds bypass textDidChange — re-derive emptiness here.
            textView.refreshPlaceholderVisibility()
            textView.reconcileAnnotations(annotations, deferUpdates: true)
        }

        public static func dismantleNSView(_ nsView: NSScrollView, coordinator: Coordinator) {
            coordinator.cancelChildWindowFix()
            coordinator.cancelLinkClick()
            coordinator.runtime.cancelDrag()
            coordinator.setScrollViewObservers([])
            coordinator.toolbarHost?.detach()
            if let textView = nsView.nativeTextView {
                textView.cancelDeferredWork()
                textView.editorController?.detachTextView(textView, deferUpdates: true)
            }
        }

        public func makeCoordinator() -> Coordinator {
            let coordinator = NativeTextViewCoordinator(
                text: $text,
                fontName: fontName,
                fontSize: fontSize,
                onLinkClick: onLinkClick,
            )
            coordinator.componentRegistry = componentRegistry
            coordinator.configuration = configuration
            coordinator.lastImageFingerprint = configuration.services.contentFingerprint
            coordinator.onCodeBlockSelectionChange = onCodeBlockSelectionChange
            coordinator.userPrefersContinuousSpellChecking = configuration.spellChecking.continuousSpellChecking
            coordinator.userPrefersGrammarChecking = configuration.spellChecking.grammarChecking
            coordinator.userPrefersAutomaticSpellingCorrection = configuration.spellChecking.automaticSpellingCorrection
            coordinator.onSpellCheckingPolicyChanged = onSpellCheckingPolicyChanged
            return coordinator
        }
    }

    // MARK: - Rendering mode

    private extension NativeTextViewWrapper {
        /// Restyles the whole document for a new rendering mode, keeping the
        /// selection and the text at the top of the viewport where they were.
        func switchRenderingMode(
            coordinator: Coordinator,
            scrollView: NSScrollView,
            textView: NSTextView,
            to configuration: MarkdownEditorConfiguration,
        ) {
            let wasAtTop = scrollView.contentView.bounds.origin.y <= -scrollView.contentInsets.top + 0.5
            let topCharacter = textView.characterIndexForInsertion(
                at: NSPoint(x: textView.textContainerInset.width + 1, y: textView.visibleRect.minY + 1),
            )
            let topOffset = Self.lineTop(in: textView, of: topCharacter).map { $0 - textView.visibleRect.minY } ?? 0

            // The whole configuration, services included (a theme change can bring a new highlighter).
            coordinator.configuration = configuration
            coordinator.lastImageFingerprint = configuration.services.contentFingerprint
            if let native = textView as? NativeTextView {
                native.configuration = configuration
                native.removeAllWideTableOverlays(commitPendingEdits: true)
            }
            // The new styling reveals nothing, not even what the drag began in.
            coordinator.runtime.cancelDrag()
            coordinator.runtime.send(ComponentIntent.conceal)
            coordinator.runtime.send(TableIntent.concealTable)
            // Before the rebuild: assigning `font` re-fonts the whole storage.
            let font = TextStylingService.makeBaseFontAndStyle(
                fontName: fontName, fontSize: fontSize, configuration: coordinator.configuration,
            ).font
            textView.font = font
            (textView as? NativeTextView)?.baseFont = font
            // The text stays the same, so the selection does too. Setting it again would
            // report a caret in the table that this rebuild has just collapsed.
            coordinator.rebuildTextStorageAndStyle(
                textView,
                from: textView.string,
                invalidateLayout: true,
                revealed: RevealedSource(),
                syncsBindingBaseline: false,
            )
            (textView as? NativeTextView)?.recalcOverscroll(for: scrollView)
            (textView as? NativeTextView)?.repositionAnnotationOverlays()

            let y: CGFloat? = wasAtTop
                ? -scrollView.contentInsets.top
                : Self.lineTop(in: textView, of: topCharacter).map { $0 - topOffset }
            if let y {
                scrollView.contentView.scroll(to: NSPoint(x: scrollView.contentView.bounds.origin.x, y: y))
                scrollView.reflectScrolledClipView(scrollView.contentView)
                (scrollView as? ClampedScrollView)?.clampToInsets()
            }
        }

        /// Background, caret, selection and link colors from the theme.
        static func applyChrome(
            _ configuration: MarkdownEditorConfiguration,
            in scrollView: NSScrollView,
            to textView: NSTextView,
        ) {
            let theme = configuration.theme
            if let background = configuration.activeBackground {
                scrollView.drawsBackground = true
                scrollView.backgroundColor = background
            } else {
                scrollView.drawsBackground = false
            }
            textView.insertionPointColor = theme.caretColor
            var selected = textView.selectedTextAttributes
            selected[.backgroundColor] = theme.selection ?? NSColor.selectedTextBackgroundColor
            textView.selectedTextAttributes = selected
            // Find and replace (⌘F, ⌥⌘F): the system find bar above the text.
            textView.usesFindBar = true
            textView.isIncrementalSearchingEnabled = true
            // NSTextView draws `.link` runs with these, over the styler's foreground color.
            textView.linkTextAttributes = [
                .foregroundColor: configuration
                    .renderingMode == .source ? (configuration.source.linkColor ?? theme.link) : theme.link,
                .underlineStyle: NSUnderlineStyle.single.rawValue,
                .cursor: NSCursor.pointingHand,
            ]
        }

        /// The y of the layout fragment holding `location`, in text view coordinates.
        static func lineTop(in textView: NSTextView, of location: Int) -> CGFloat? {
            guard let tlm = textView.textLayoutManager, let tcs = tlm.textContentManager,
                  let textLocation = tcs.location(tcs.documentRange.location, offsetBy: max(0, location)),
                  let fragment = tlm.textLayoutFragment(for: textLocation) else { return nil }
            return fragment.layoutFragmentFrame.minY + textView.textContainerOrigin.y
        }
    }

    // MARK: - Scrolling header view

    private extension NativeTextViewWrapper {
        /// Host the embedder's header above the body, inside the container document
        /// view. The hosted content refreshes on every SwiftUI update; build,
        /// collapse/expand, and teardown live in `ScrollingHeaderController`.
        func reconcileHeader(coordinator coord: Coordinator, textView: NSTextView) {
            guard let container = (textView as? NativeTextView)?.superview as? NativeTextViewContainer else { return }

            guard let header else {
                if let controller = coord.headerController {
                    controller.remove(from: container)
                    coord.headerController = nil
                }
                return
            }
            let controller = coord.headerController ?? ScrollingHeaderController()
            coord.headerController = controller
            controller.reconcile(
                header: header,
                collapsedHeight: headerCollapsedHeight,
                expanded: headerExpanded,
                container: container,
            )
        }
    }

    /// The viewport as its observers last saw it.
    @MainActor
    private final class ObservedViewport {
        /// Whether the scroll view shows the top of the document, across viewport resizes.
        var atTop = true
        var frame: CGRect
        var width: CGFloat

        init(_ contentView: NSView) {
            frame = contentView.frame
            width = contentView.bounds.width
        }
    }

#endif
