import EffectSwift

/// Each section reads only the inputs and the sections above it.
@Pipe
struct MarkdownEditorPipeline {
    let platform: EditorPlatform

    var body: some Pipeline {
        Input(\.isEditable, Bool.self, initial: true)
        Input(\.isFocused, Bool.self, initial: false)
        Input(\.isUpdating, Bool.self, initial: false)
        Input(\.platform, EditorPlatform.self, initial: platform)
        Input(\.systemWritingTools, Bool.self, initial: false)
        Event(\.rebuilt, RebuiltDocument.self)
        Event(\.restyleChange, RestylePlanningStage.Change.self)
        Event(\.selectionChange, SelectionChange.self)
        Event(\.widthChanged)
        Map(\.showsCaret, Bool.self) { turn in
            turn.isEditable && (turn.platform == .macOS || turn.isFocused)
        }

        DocumentStages
        EditingStages
        TableStages
        ComponentStages
        RestyleStages
        CodeBlockStages

        Map(\.committed, EditorSession.self) { turn in
            EditorSession(
                activeTokens: turn.restyle.activeTokens,
                component: turn.component,
                hasStyledDocument: turn.restyle.hasStyledDocument,
                isFocused: turn.isFocused,
                table: turn.table,
                writingTools: turn.writingTools,
            )
        }
        Output(\.heldCaret, StyledCaret?.self) { turn in
            turn.caret.isDragging
                ? StyledCaret(activeTokens: turn.restyle.activeTokens, context: turn.restyle.caret) : nil
        }
        Output(\.session, EditorSession.self) { turn in turn.committed }

        PresentationStages
        Actions
    }

    /// Only translates what the stages decided, in the order the shell carries it out.
    private var Actions: some Pipeline {
        Event(\.actions, [EditorAction].self) { turn in
            var actions: [EditorAction] = []
            switch turn.documentWrite {
            case .cancel, .deferPublish, .hold, nil: break
            case let .finishWritingTools(result): actions.append(.finishWritingTools(result))
            case let .publish(revision): actions.append(.publishBinding(revision: revision))
            case let write?: actions.append(.updateDocument(write))
            }
            let restyle = turn.restyleStep
            let table = turn.tableStep
            // Before a write can move the closed table or a switched directive.
            if let location = restyle?.refreshedTable { actions.append(.refreshTable(location: location)) }
            for location in restyle?.refreshedComponents ?? [] { actions.append(.refreshComponent(location: location)) }
            for write in table?.writes ?? [] { actions.append(.writeTable(write)) }
            if let plan = restyle?.plan { actions.append(.restyle(plan)) }
            if turn.widthReady { actions.append(.restyleWidth) }
            if let settling = restyle?.settling { actions.append(.settle(settling)) }
            switch turn.codeBlockDelivery {
            case .deliver: actions.append(.deliverCodeBlocks)
            case let .measure(ensuresLayout): actions.append(.measureCodeBlocks(ensuresLayout: ensuresLayout))
            case nil: break
            }
            if let work = turn.presentationFlush { actions.append(.present(work)) }
            return actions.isEmpty ? nil : actions
        }
    }

    private var CodeBlockStages: some Pipeline {
        Event(\.codeBlockChange, CodeBlockDeliveryStage.Change.self)
        Event(\.codeBlockDelivery, CodeBlockDelivery.self)
        Event(\.codeBlocksDue)
        Scan(
            \.codeBlocks, CodeBlockDeliveryStage.self, emits: \.codeBlockDelivery, initial: CodeBlockDeliveryStage(),
            onReset: { $0.resetting() }, reset: \.contentReset,
        ) { state, turn in
            state.receiving(
                turn.codeBlockChange,
                holdsUpdates: turn.sample.holdsUpdates,
                isDue: turn.codeBlocksDue,
                isUpdating: turn.sample.isUpdating,
                widthChanged: turn.widthChanged,
            )
        }
        Event(\.codeBlocksRequested) { turn in turn.codeBlocks.isPending && !turn.holdsUpdates }
        Effect(
            on: \.codeBlocksRequested, sends: \.codeBlocksDue, strategy: .switch,
            survives: "a document switch, which leaves nothing pending for it to measure",
        ) { _ in () }
    }

    private var ComponentStages: some Pipeline {
        Event(\.componentIntent, ComponentIntent.self)
        Event(\.componentStep, ComponentStep.self)
        Scan(
            \.component, ComponentSessionStage.self, emits: \.componentStep, initial: ComponentSessionStage(),
            reset: \.contentReset,
        ) { state, turn in
            if let selection = turn.selectionChange {
                return state.selecting(
                    selection, isEditPending: turn.sample.pendingEdit.isPending, showsCaret: turn.sample.showsCaret,
                )
            }
            if let edit = turn.finishedEdit { return state.typing(edit) }
            switch turn.restyleChange {
            case let .focus(facts, _): return state.focusing(facts.component, showsCaret: turn.sample.showsCaret)
            case let .refresh(facts, _, _):
                // A component can take another size at any time, and a dragged caret is only passing by.
                return turn.sample.caret.isDragging ? (state, nil) : state.following(facts.component)
            case nil: return state.receiving(turn.componentIntent)
            }
        }
    }

    private var DocumentStages: some Pipeline {
        Event(\.change, DocumentChange.self)
        Event(\.outgoingDocument, String.self)
        Scan(
            \.documentIdentity, DocumentIdentityStage.self, emits: \.outgoingDocument, initial: DocumentIdentityStage(),
            survives: "the mounted editor, which shows one document after another",
        ) { state, turn in
            state.receiving(turn.change)
        }
        Event(\.documentSwitched) { turn in turn.outgoingDocument != nil }
        Event(\.writingResult, WritingResult.self)
        Scan(
            \.writingTools, WritingToolsStage.self, emits: \.writingResult, initial: WritingToolsStage(),
            reset: \.documentSwitched,
        ) { state, turn in
            state.receiving(turn.change)
        }
        Map(\.holdsUpdates, Bool.self) { turn in turn.systemWritingTools || turn.writingTools.isActive }
        Event(\.documentWrite, DocumentWrite.self)
        Event(\.publicationReady, UInt64.self)
        Scan(
            \.document, DocumentSyncStage.self, emits: \.documentWrite, initial: DocumentSyncStage(),
            survives: "a document switch, which it answers by dropping the outgoing revision",
        ) { state, turn in
            state.receiving(
                turn.change,
                holdsUpdates: turn.sample.holdsUpdates,
                isWritingToolsActive: turn.sample.writingTools.isActive,
                outgoingDocument: turn.outgoingDocument,
                ready: turn.publicationReady,
                result: turn.writingResult,
            )
        }
        Event(\.contentReset) { turn in
            switch turn.documentWrite {
            case .finishWritingTools(.external), .replace, .switchDocument: true
            case .adoptBaseline, .cancel, .deferPublish, .finishWritingTools, .hold, .keep, .publish, nil: false
            }
        }
        Event(\.publicationCancelled) { turn in
            switch turn.documentWrite {
            case .adoptBaseline, .cancel, .finishWritingTools(.external), .publish, .replace, .switchDocument: true
            case .deferPublish, .finishWritingTools, .hold, .keep, nil: false
            }
        }
        Event(\.publication, UInt64.self) { turn in
            guard case let .deferPublish(revision) = turn.documentWrite else { return nil }
            return revision
        }
        Effect(
            on: \.publication, reset: \.publicationCancelled, sends: \.publicationReady, strategy: .switch,
        ) { revision, _ in
            revision
        }
    }

    private var EditingStages: some Pipeline {
        Event(\.dragCancelled)
        Event(\.editChange, PendingEditStage.Change.self)
        Event(\.finishedEdit, FinishedEdit.self)
        Scan(
            \.pendingEdit, PendingEditStage.self, emits: \.finishedEdit, initial: PendingEditStage(),
            reset: \.contentReset,
        ) { state, turn in
            state.receiving(turn.editChange, isRebuilt: turn.rebuilt != nil)
        }
        Pairwise(\.focusChange, of: \.isFocused)
        Scan(\.caret, CaretStage.self, initial: CaretStage(), reset: \.contentReset) { state, turn in
            state.receiving(
                // A drag can begin before the editor has the focus, but doesn't go on without it.
                dragCancelled: turn.dragCancelled || turn.focusChange?.current == false,
                edited: turn.finishedEdit?.selection,
                rebuilt: turn.rebuilt?.selection,
                selected: turn.selectionChange,
            )
        }
    }

    private var PresentationStages: some Pipeline {
        Event(\.presentationDue)
        Event(\.presentationFlush, PresentationWork.self)
        Event(\.presentationWork, PresentationWork.self)
        Pairwise(\.sessionChange, of: \.committed)
        Scan(
            \.presentation, PresentationFlushStage.self, emits: \.presentationFlush, initial: PresentationFlushStage(),
            survives: "a content reset, which it still has to tell the controller about",
        ) { state, turn in
            state.receiving(
                turn.presentationWork,
                contentReset: turn.contentReset,
                isDue: turn.presentationDue,
                isUpdating: turn.sample.isUpdating,
                sessionChanged: turn.sessionChange != nil,
            )
        }
        Event(\.presentationRequested) { turn in !turn.presentation.pending.isEmpty }
        Effect(
            on: \.presentationRequested, sends: \.presentationDue, strategy: .switch,
            survives: "a document switch, whose controller update is still pending",
        ) { _ in () }
    }

    private var RestyleStages: some Pipeline {
        Event(\.restyleStep, RestyleStep.self)
        Scan(
            \.restyle, RestylePlanningStage.self, emits: \.restyleStep, initial: RestylePlanningStage(),
            reset: \.contentReset,
        ) { state, turn in
            if let document = turn.rebuilt {
                return (state.rebuilding(document, isDragging: turn.sample.caret.isDragging), nil)
            }
            let table = turn.tableStep
            let context = RestylePlanningStage.Context(
                closedReveal: table?.closedReveal,
                componentStep: turn.componentStep,
                heldTokens: turn.sample.caret.isDragging ? state.activeTokens : nil,
                platform: turn.sample.platform,
                revealed: turn.sample.table.revealed,
                revealedComponent: turn.sample.component.revealed,
                showsCaret: turn.sample.showsCaret,
                writingTools: turn.sample.writingTools,
            )
            if let selection = turn.selectionChange {
                return state.selecting(
                    selection,
                    enteredGrid: table?.enteredGrid == true,
                    in: context,
                    isEditPending: turn.sample.pendingEdit.isPending,
                    previousSelection: turn.sample.caret.previous,
                )
            }
            if let edit = turn.finishedEdit { return state.finishing(edit, in: context) }
            return state.receiving(turn.restyleChange, in: context)
        }
        Event(\.widthReady)
        Effect(on: \.widthChanged, reset: \.contentReset, sends: \.widthReady, strategy: .switch) { _ in
            try? await use(Time.self).sleep(for: .milliseconds(150))
        }
    }

    private var TableStages: some Pipeline {
        Event(\.tableIntent, TableIntent.self)
        Event(\.tableStep, TableStep.self)
        Scan(
            \.table, TableSessionStage.self, emits: \.tableStep, initial: TableSessionStage(),
            survives: "a content reset, which it answers by letting go of the keyboard",
        ) { state, turn in
            if turn.contentReset { return state.resetting(platform: turn.sample.platform) }
            if let selection = turn.selectionChange {
                return state.selecting(
                    selection,
                    isEditPending: turn.sample.pendingEdit.isPending,
                    isFocused: turn.sample.isFocused,
                    platform: turn.sample.platform,
                    previousCaret: turn.sample.caret.previous?.location,
                )
            }
            if let facts = turn.finishedEdit?.facts ?? turn.restyleChange?.facts {
                return turn.sample.caret.isDragging ? (state, nil) : state.following(facts.table)
            }
            return state.receiving(turn.tableIntent, platform: turn.sample.platform)
        }
    }
}
