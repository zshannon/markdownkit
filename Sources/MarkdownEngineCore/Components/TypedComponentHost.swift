//
//  TypedComponentHost.swift
//  MarkdownEngine
//
//  Hosts one component's SwiftUI view for as long as its directive is in the
//  text. The hosting controller keeps the view's concrete type, so replacing
//  its root view updates it in place, `@State` and nested editors included.
//

import SwiftUI

#if os(macOS)
    typealias PlatformViewController = NSViewController
#else
    typealias PlatformViewController = UIViewController
#endif

/// A ``TypedComponentHost`` whose props and view only its registration knows.
@MainActor
protocol HostedComponentBox: AnyObject {
    /// Called when the view took another size on its own, e.g. because something in it unfolded.
    var onSizeChange: (@MainActor () -> Void)? { get set }
    /// What the view last measured, or was last seen to take.
    var size: CGSize { get }
    var viewController: PlatformViewController { get }

    /// Measures the view in a column of `width`, unless it is the size it already has there.
    func sizeThatFits(width: CGFloat) -> CGSize

    /// Shows what the directive says now. Throws a ``MarkdownDirectiveError`` and
    /// keeps the last valid view if its attributes don't fit the props.
    func update(_ directive: MarkdownDirective, isEditable: Bool) throws

    /// Lets the view know that the editor starts or stops taking edits.
    func update(isEditable: Bool)
}

@MainActor
final class TypedComponentHost<Props: MarkdownComponent, Content: View>: HostedComponentBox {
    /// Everything the view shows that comes from the editor.
    struct Input: Equatable {
        let body: String
        let form: MarkdownDirective.Form
        var isEditable: Bool
        let props: Props

        init(_ directive: MarkdownDirective, isEditable: Bool) throws {
            body = directive.body
            form = directive.form
            self.isEditable = isEditable
            props = try MarkdownDirectiveDecoder().decode(Props.self, from: directive)
        }
    }

    typealias Render = @MainActor (Input, MarkdownComponentActions) -> Content

    let controller: PlatformHostingController<SizedComponent<Content>>
    var onSizeChange: (@MainActor () -> Void)?
    var size: CGSize { measured?.size ?? .zero }
    var viewController: PlatformViewController { controller }

    private let actions: MarkdownComponentActions
    private var input: Input
    /// Nil once the view shows something else than what was measured.
    private var measured: (size: CGSize, width: CGFloat)?
    private var render: Render

    init(
        actions: MarkdownComponentActions,
        directive: MarkdownDirective,
        isEditable: Bool,
        render: @escaping Render,
    ) throws {
        let input = try Input(directive, isEditable: isEditable)
        self.actions = actions
        self.input = input
        self.render = render
        controller = makeOverlayHostingController(
            rootView: SizedComponent(content: render(input, actions), isInline: input.form == .text),
        )
        controller.rootView.onSizeChange = { [weak self] in self?.resized(to: $0) }
    }

    /// Takes over the closure of a newer registration, which may have captured newer state.
    func refresh(_ render: @escaping Render) {
        self.render = render
        controller.rootView.content = render(input, actions)
    }

    func sizeThatFits(width: CGFloat) -> CGSize {
        if let measured, measured.width == width { return measured.size }
        controller.rootView.width = width
        let size = controller.sizeThatFits(in: CGSize(width: width, height: .greatestFiniteMagnitude))
        let rounded = Self.rounded(size, width: width)
        measured = (rounded, width)
        return rounded
    }

    /// Leaves the view alone unless the directive now says something else.
    func update(_ directive: MarkdownDirective, isEditable: Bool) throws {
        try show(Input(directive, isEditable: isEditable))
    }

    func update(isEditable: Bool) {
        var next = input
        next.isEditable = isEditable
        show(next)
    }

    private func resized(to size: CGSize) {
        guard let measured else { return }
        let next = Self.rounded(size, width: measured.width)
        guard next != measured.size else { return }
        self.measured = (next, measured.width)
        onSizeChange?()
    }

    /// Whole points, so that a fraction SwiftUI rounds away can't cut off the last line.
    private static func rounded(_ size: CGSize, width: CGFloat) -> CGSize {
        CGSize(width: min(size.width.rounded(.up), width), height: size.height.rounded(.up))
    }

    private func show(_ next: Input) {
        guard next != input else { return }
        input = next
        measured = nil
        var root = controller.rootView
        root.content = render(next, actions)
        root.isInline = next.form == .text
        controller.rootView = root
    }
}

/// A component at the size it wants in its column, whatever size the text has made room for so far.
struct SizedComponent<Content: View>: View {
    var content: Content
    var isInline: Bool
    var onSizeChange: (@MainActor (CGSize) -> Void)?
    var width: CGFloat?

    var body: some View {
        ColumnLayout(isInline: isInline, width: width) {
            // A closure may return several views, which a hosting controller would stack as well.
            VStack(alignment: .leading) { content }
        }
        .onGeometryChange(for: CGSize.self) { $0.size } action: { onSizeChange?($0) }
    }
}

/// Gives a block the whole width of the column, and a component inside a line as much of it as it needs.
private struct ColumnLayout: Layout {
    let isInline: Bool
    let width: CGFloat?

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache _: inout ()) {
        for subview in subviews {
            subview.place(at: bounds.origin, proposal: self.proposal(for: subview, in: proposal))
        }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache _: inout ()) -> CGSize {
        guard let subview = subviews.first else { return .zero }
        let proposal = self.proposal(for: subview, in: proposal)
        let size = subview.sizeThatFits(proposal)
        return CGSize(width: isInline ? size.width : proposal.width ?? size.width, height: size.height)
    }

    private func proposal(for subview: LayoutSubview, in proposal: ProposedViewSize) -> ProposedViewSize {
        let column = width ?? proposal.width
        if isInline, subview.sizeThatFits(.unspecified).width <= column ?? .infinity { return .unspecified }
        return ProposedViewSize(width: column, height: nil)
    }
}
