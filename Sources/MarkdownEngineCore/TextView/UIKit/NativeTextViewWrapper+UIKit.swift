#if os(iOS) || os(visionOS)
//
    //  NativeTextViewWrapper+UIKit.swift
    //  MarkdownEngine
//
    //  SwiftUI entry point on iOS / iPadOS. Same type name as the AppKit
    //  wrapper so multiplatform embedders write `NativeTextViewWrapper(text:)`
    //  once. The UIKit surface is a subset for now; parameters are added as
    //  their AppKit features get ported.
//

    import SwiftUI
    import UIKit

    public struct NativeTextViewWrapper: UIViewRepresentable {
        @Binding public var text: String
        public var configuration: MarkdownEditorConfiguration
        public var fontName: String
        public var fontSize: CGFloat
        /// Stable per-document id; switching it reloads contents and resets the caret.
        public var documentId: String
        public var isEditable: Bool
        /// Called with the target of a tapped link (the markdown link destination).
        public var onLinkClick: ((String) -> Void)?
        /// Called with files dropped onto the editor. Store them (e.g. copy them
        /// into an attachments folder) and return the markdown to insert at the
        /// drop point — `DroppedFile.markdownLink(to:)` builds a link — or nil to
        /// ignore the drop. The `DroppedFile` URLs are temporary copies.
        public var onDropFiles: FileDropHandler?
        /// Optional paste hook, called first when the pasteboard holds images.
        /// Store them and return the markdown to insert (e.g.
        /// `"![](attachments/photo.png)"`, put on its own line), or nil to fall
        /// through to the normal paste.
        public var onPasteImage: ((UIPasteboard) -> String?)?
        /// Addresses this editor from outside (insert text, focus).
        public var controller: MarkdownEditorController?
        /// Declarative behind-text highlights and aligned SwiftUI views anchored to source ranges.
        public var annotations: [MarkdownAnnotation]
        /// Corner radius and padding applied when painting behind-text highlights.
        public var highlightConfig: MarkdownHighlightConfig
        var componentRegistry: MarkdownComponentRegistry?
        var toolbarConfiguration: MarkdownToolbarConfiguration?

        public init(
            text: Binding<String>,
            configuration: MarkdownEditorConfiguration = .default,
            fontName: String = "SF Pro",
            fontSize: CGFloat = 17,
            documentId: String = "default",
            isEditable: Bool = true,
            controller: MarkdownEditorController? = nil,
            highlightConfig: MarkdownHighlightConfig = MarkdownHighlightConfig(),
            @MarkdownAnnotationsBuilder annotations: () -> [MarkdownAnnotation] = { [] },
            onPasteImage: ((UIPasteboard) -> String?)? = nil,
            onDropFiles: FileDropHandler? = nil,
            onLinkClick: ((String) -> Void)? = nil,
        ) {
            _text = text
            self.configuration = configuration
            self.fontName = fontName
            self.fontSize = fontSize
            self.documentId = documentId
            self.isEditable = isEditable
            self.onLinkClick = onLinkClick
            self.onDropFiles = onDropFiles
            self.onPasteImage = onPasteImage
            self.controller = controller
            self.highlightConfig = highlightConfig
            self.annotations = annotations()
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

        public func makeCoordinator() -> MarkdownUICoordinator {
            let coordinator = MarkdownUICoordinator(text: $text, fontName: fontName, fontSize: fontSize)
            coordinator.componentRegistry = componentRegistry
            return coordinator
        }

        public func makeUIView(context: Context) -> UIView {
            let tv = MarkdownUITextView()
            // Find and replace (⌘F on a keyboard, or `MarkdownEditorController.showFind`).
            tv.isFindInteractionEnabled = true
            let coordinator = context.coordinator
            coordinator.configuration = configuration
            coordinator.onLinkClick = onLinkClick
            tv.delegate = coordinator
            tv.onDropFiles = onDropFiles
            tv.onPasteImage = onPasteImage
            tv.highlightConfig = highlightConfig
            tv.isEditable = isEditable
            let effectiveController = syncEditorController(
                annotations: annotations,
                deferUpdates: true,
                explicit: controller,
                fallback: &coordinator.fallbackController,
                textView: tv,
                toolbarConfiguration: toolbarConfiguration,
            )
            apply(configuration, to: tv)
            coordinator.runtime.withDeferredPresentation { coordinator.load(text, into: tv) }
            tv.reconcileAnnotations(annotations, deferUpdates: true)
            let container = MarkdownEditorUIContainerView(textView: tv)
            container.attach(controller: effectiveController)
            return container
        }

        public func updateUIView(_ view: UIView, context: Context) {
            guard let container = view as? MarkdownEditorUIContainerView else { return }
            let tv = container.textView
            tv.isInSwiftUIUpdate = true
            defer { tv.isInSwiftUIUpdate = false }
            let coordinator = context.coordinator
            let systemWritingTools: Bool = if #available(visionOS 2.4, *) {
                tv.isWritingToolsActive
            } else {
                false
            }
            coordinator.wrapper = self
            coordinator.runtime.withDeferredPresentation {
                let effectiveController = syncEditorController(
                    annotations: annotations,
                    deferUpdates: true,
                    explicit: controller,
                    fallback: &coordinator.fallbackController,
                    textView: tv,
                    toolbarConfiguration: toolbarConfiguration,
                )
                coordinator.onLinkClick = onLinkClick
                tv.onDropFiles = onDropFiles
                tv.onPasteImage = onPasteImage
                tv.highlightConfig = highlightConfig

                container.attach(controller: effectiveController)
                coordinator.receiveBinding(
                    $text, documentId: documentId, in: tv, systemWritingTools: systemWritingTools,
                )
            }
        }

        /// A parent that leaves the height open gets that of the text, so an editor inside a component
        /// or a `ScrollView` grows with what is typed.
        public func sizeThatFits(_ proposal: ProposedViewSize, uiView: UIView, context _: Context) -> CGSize? {
            guard proposal.height == nil, let width = proposal.width, width.isFinite, width > 0,
                  let container = uiView as? MarkdownEditorUIContainerView else { return nil }
            return CGSize(width: width, height: container.textView.fittingHeight(width: width))
        }

        /// Finishes an update once the pipe has decided what it means for the document.
        func apply(_ write: DocumentWrite, coordinator: Coordinator) {
            guard let tv = coordinator.editorView else { return }
            let documentChanged = if case .switchDocument = write { true } else { false }
            let fontChanged = coordinator.fontName != fontName || coordinator.fontSize != fontSize
            let editableChanged = tv.isEditable != isEditable
            let modeChanged = coordinator.configuration.renderingMode != configuration.renderingMode
                || coordinator.configuration.appearanceRevision != configuration.appearanceRevision
            let fingerprint = configuration.services.contentFingerprint
            let contentChanged = coordinator.lastContentFingerprint != nil && coordinator
                .lastContentFingerprint != fingerprint
            coordinator.lastContentFingerprint = fingerprint
            coordinator.fontName = fontName
            coordinator.fontSize = fontSize
            coordinator.configuration = configuration
            let componentsChanged = coordinator.updateComponents(
                in: tv, isEditable: isEditable, registry: componentRegistry,
            )
            tv.isEditable = isEditable
            apply(configuration, to: tv)

            if documentChanged || write == .replace {
                if documentChanged {
                    tv.undoManager?.removeAllActions(withTarget: tv)
                    tv.cancelFileDrops()
                    tv.componentOverlays.removeAll()
                    tv.removeAllAnnotationOverlays(deferUpdates: true)
                }
                tv.discardTableOverlays()
                if documentChanged {
                    tv.replaceDocument { coordinator.load(text, into: tv) }
                    tv.setContentOffset(.zero, animated: false)
                } else {
                    coordinator.load(text, into: tv)
                }
            } else if modeChanged {
                // Keep the line at the top of the viewport in place across the font change.
                let top = tv.closestPosition(to: CGPoint(
                    x: tv.textContainerInset.left + 1,
                    y: tv.contentOffset.y + tv.textContainerInset.top + 1,
                ))
                let topOffset = top.map { tv.caretRect(for: $0).minY - tv.contentOffset.y } ?? 0
                // The new styling reveals nothing, not even what the drag began in.
                tv.cancelCaretDrag()
                coordinator.runtime.send(ComponentIntent.conceal)
                coordinator.runtime.send(TableIntent.concealTable)
                tv.removeAllTableOverlays(commitPendingEdits: true)
                coordinator.rebuildAll(tv, revealed: RevealedSource())
                if let top {
                    tv.layoutIfNeeded()
                    let y = tv.caretRect(for: top).minY - topOffset
                    let maxY = max(
                        -tv.adjustedContentInset.top,
                        tv.contentSize.height - tv.bounds.height + tv.adjustedContentInset.bottom,
                    )
                    tv.setContentOffset(
                        CGPoint(x: tv.contentOffset.x, y: min(max(y, -tv.adjustedContentInset.top), maxY)),
                        animated: false,
                    )
                }
            } else if componentsChanged || contentChanged || editableChanged || fontChanged {
                coordinator.rebuildAll(
                    tv, held: coordinator.runtime.heldCaret, revealed: coordinator.session.revealed,
                )
            }
            tv.reconcileAnnotations(annotations, deferUpdates: true)
        }

        public static func dismantleUIView(_ uiView: UIView, coordinator _: Coordinator) {
            guard let container = uiView as? MarkdownEditorUIContainerView else { return }
            container.detach()
            container.textView.cancelCaretDrag()
            container.textView.cancelFileDrops()
            container.textView.editorController?.detachTextView(container.textView, deferUpdates: true)
        }

        private func apply(_ configuration: MarkdownEditorConfiguration, to tv: MarkdownUITextView) {
            tv.configuration = configuration
            let insets = configuration.textInsets
            // Only what changed: this runs on every SwiftUI update (each caret move), and setting a text
            // view's insets or traits even to the same value relays it out and can move the scroll position.
            let containerInset = UIEdgeInsets(
                top: max(insets.vertical, 12), left: max(insets.horizontal, 16),
                bottom: max(insets.vertical, 12), right: max(insets.horizontal, 16),
            )
            if tv.textContainerInset != containerInset { tv.textContainerInset = containerInset }
            let spelling: UITextSpellCheckingType = configuration.spellChecking.continuousSpellChecking ? .yes : .no
            if tv.spellCheckingType != spelling { tv.spellCheckingType = spelling }
            let autocorrect: UITextAutocorrectionType = configuration.spellChecking
                .automaticSpellingCorrection ? .yes : .no
            if tv.autocorrectionType != autocorrect { tv.autocorrectionType = autocorrect }
            let background = configuration.activeBackground ?? .systemBackground
            if tv.backgroundColor != background { tv.backgroundColor = background }
            // Tint drives the caret and selection handles; selection fill follows it.
            let tint = configuration.theme.caret ?? configuration.theme.link
            if tv.tintColor != tint { tv.tintColor = tint }
        }
    }
#endif
