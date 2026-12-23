import EffectSwift

/// The mounted editor's side of the pipe. It owns every AppKit and UIKit resource.
@MainActor
protocol EditorHost: AnyObject {
    func perform(_ action: EditorAction)
}

/// Values go in, ordered actions come out. Nothing here answers a caller.
@MainActor
final class MarkdownEditorRuntime {
    /// What a dragged caret leaves styled as it was. Nil if none is dragged.
    private(set) var heldCaret: StyledCaret?
    /// Plain storage, not the observable output: SwiftUI updates the editor from
    /// inside its own tracking, and must not subscribe to every caret move.
    private(set) var session: EditorSession

    private weak var host: any EditorHost?
    private let pipe: PipeRuntime<MarkdownEditorPipeline>

    init(host: any EditorHost, platform: EditorPlatform) {
        self.host = host
        let mounted = mountPipe(MarkdownEditorPipeline(platform: platform)) { LiveTime() }
        pipe = mounted
        session = mounted.outputs.snapshot().session
        pipe.didCommit = { [weak self] turn, _ in
            guard let self else { return }
            let outputs = pipe.outputs.snapshot()
            heldCaret = outputs.heldCaret
            session = outputs.session
            for action in MarkdownEditorPipeline.EffectSnapshot(turn: turn).actions ?? [] {
                self.host?.perform(action)
            }
        }
    }

    /// Ends a drag the platform won't end, without a caret to report.
    func cancelDrag() {
        pipe.send(\.dragCancelled)
    }

    func observe(isEditable: Bool) {
        pipe.send(\.isEditable, isEditable)
    }

    func observe(isFocused: Bool) {
        pipe.send(\.isFocused, isFocused)
    }

    func observe(systemWritingTools: Bool) {
        pipe.send(\.systemWritingTools, systemWritingTools)
    }

    func present(_ work: PresentationWork) {
        pipe.send(\.presentationWork, work)
    }

    func send(_ change: CodeBlockDeliveryStage.Change) {
        pipe.send(\.codeBlockChange, change)
    }

    func send(_ intent: ComponentIntent) {
        pipe.send(\.componentIntent, intent)
    }

    func send(_ change: DocumentChange) {
        pipe.send(\.change, change)
    }

    func send(_ change: PendingEditStage.Change) {
        pipe.send(\.editChange, change)
    }

    func send(_ document: RebuiltDocument) {
        pipe.send(\.rebuilt, document)
    }

    func send(_ change: RestylePlanningStage.Change) {
        pipe.send(\.restyleChange, change)
    }

    func send(_ change: SelectionChange) {
        pipe.send(\.selectionChange, change)
    }

    func send(_ intent: TableIntent) {
        pipe.send(\.tableIntent, intent)
    }

    func widthChanged() {
        pipe.send(\.widthChanged)
    }

    /// Session changes made while SwiftUI updates the editor reach observers afterwards.
    func withDeferredPresentation(_ update: () -> Void) {
        pipe.send(\.isUpdating, true)
        update()
        pipe.send(\.isUpdating, false)
    }
}
