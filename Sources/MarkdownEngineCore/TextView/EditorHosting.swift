import Foundation

#if os(macOS)
    typealias PlatformEditorCoordinator = NativeTextViewCoordinator
    typealias PlatformEditorTextView = NativeTextView
#else
    typealias PlatformEditorCoordinator = MarkdownUICoordinator
    typealias PlatformEditorTextView = MarkdownUITextView
#endif

extension EditorPlatform {
    #if os(macOS)
        static let current = Self.macOS
    #else
        static let current = Self.iOS
    #endif
}

extension TextSpan {
    var range: NSRange { NSRange(location: location, length: length) }

    init(_ range: NSRange) {
        self.init(length: range.length, location: range.location)
    }
}

/// Carries out the pipe's actions against the mounted view. Every delegate
/// callback that fires meanwhile sends its own facts, which commit next.
@MainActor
extension PlatformEditorCoordinator: EditorHost {
    var session: EditorSession { runtime.session }

    func perform(_ action: EditorAction) {
        guard let view = editorView else { return }
        switch action {
        case .deliverCodeBlocks:
            deliverCodeBlocks()
        case let .finishWritingTools(result):
            finishWritingTools(result, in: view)
        case let .measureCodeBlocks(ensuresLayout):
            measureCodeBlocks(ensuresLayout: ensuresLayout, in: view)
        case let .present(work):
            present(work, in: view)
        case let .publishBinding(revision):
            publishBinding(revision: revision, from: view)
        case let .refreshComponent(location):
            refreshComponent(at: location, in: view)
        case let .refreshTable(location):
            refreshTable(at: location, in: view)
        case let .restyle(plan):
            restyle(plan, in: view)
        case .restyleWidth:
            restyleWidthDependentParagraphs(in: view)
        case .settle(.edit):
            settleEdit(in: view)
        case let .settle(.selection(previous, revealsCaret)):
            settleSelection(in: view, previous: previous?.range, revealsCaret: revealsCaret)
        case let .updateDocument(write):
            updateDocument(write)
        case let .writeTable(write):
            view.perform(write)
        }
    }

    func observe(_ view: PlatformTextView) {
        runtime.observe(isEditable: view.isEditable)
    }

    /// AppKit and UIKit echo a programmatic change to the storage through their
    /// delegates before it returns. Only those echoes are ours to ignore.
    func withStorageMutation<Result>(_ mutate: () -> Result) -> Result {
        let wasMutating = isMutatingStorage
        isMutatingStorage = true
        defer { isMutatingStorage = wasMutating }
        return mutate()
    }

    private func present(_ work: PresentationWork, in view: PlatformEditorTextView) {
        // First, since a component that takes another size moves everything below it.
        if work.components { view.performComponentOverlayUpdate() }
        if work.tables { view.performTableOverlayUpdate() }
        if work.annotations != .none {
            view.annotationOverlays.reposition(forceAll: work.annotations == .all, in: view)
        }
        if work.controller { view.editorController?.apply(session) }
    }
}

extension PlatformEditorTextView {
    var session: EditorSession { mdEditTracker?.session ?? EditorSession() }
}
