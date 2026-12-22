/// Where the directive and the table start that show as Markdown.
struct RevealedSource: Equatable, Sendable {
    var component: Int?
    var table: Int?
}

/// Everything the shell and the controller may know about a committed turn.
struct EditorSession: Equatable, Sendable {
    var activeTokens: Set<Int> = []
    var component = ComponentSessionStage()
    var hasStyledDocument = false
    var isFocused = false
    var revealed: RevealedSource { RevealedSource(component: component.revealed, table: table.revealed) }
    var table = TableSessionStage()
    var writingTools = WritingToolsStage()
}

/// What the shell does after a turn, in order. Anything it sends meanwhile is
/// queued by the pipe and commits next.
enum EditorAction: Equatable, Sendable {
    case deliverCodeBlocks
    case finishWritingTools(WritingResult)
    case measureCodeBlocks(ensuresLayout: Bool)
    case present(PresentationWork)
    case publishBinding(revision: UInt64)
    /// Reads the directive's source again, since the turn that switched it brought no facts to plan with.
    case refreshComponent(location: Int)
    /// Reads the table's source again, since the turn that closed it brought no facts to plan with.
    case refreshTable(location: Int)
    case restyle(RestylePlan)
    case restyleWidth
    case settle(RestyleStep.Settling)
    case updateDocument(DocumentWrite)
    case writeTable(TableWrite)
}
