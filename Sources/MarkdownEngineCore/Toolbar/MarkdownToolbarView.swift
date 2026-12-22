//
//  MarkdownToolbarView.swift
//  MarkdownEngine
//
//  Shared SwiftUI toolbar renderer, leaf active-state observer, standalone
//  `MarkdownToolbar(controller:)` view, wrapper sync helper, and OS-17+/14+
//  observation helper.
//

import Observation
import SwiftUI

/// Standalone toolbar view that mounts the editor's declared `.toolbar` bar
/// wherever placed and suppresses the built-in keyboard/overlay host while
/// mounted.
public struct MarkdownToolbar: View {
    private let controller: MarkdownEditorController

    public init(controller: MarkdownEditorController) {
        self.controller = controller
    }

    public var body: some View {
        Content
            .onAppear {
                controller.registerExternalToolbarHost()
            }
            .onDisappear {
                controller.unregisterExternalToolbarHost()
            }
            .id(ObjectIdentifier(controller))
    }

    @ViewBuilder
    private var Content: some View {
        let _ = controller.toolbarPresenceRevision
        if controller.toolbarConfiguration != nil {
            MarkdownToolbarHostView(controller: controller)
        }
    }
}

// MARK: - Shared wrapper sync helper

@MainActor
func syncEditorController(
    annotations: [MarkdownAnnotation],
    deferUpdates: Bool,
    explicit: MarkdownEditorController?,
    fallback: inout MarkdownEditorController?,
    textView: PlatformEditorTextView,
    toolbarConfiguration: MarkdownToolbarConfiguration?
) -> MarkdownEditorController? {
    let needsFallback = toolbarConfiguration != nil
    let previousController = textView.editorController
    let resolved: MarkdownEditorController?
    if let explicit {
        fallback = nil
        resolved = explicit
    } else if needsFallback {
        if fallback == nil {
            fallback = MarkdownEditorController()
        }
        resolved = fallback
    } else {
        fallback = nil
        resolved = nil
    }
    if previousController !== resolved {
        previousController?.detachTextView(textView, deferUpdates: deferUpdates)
    }
    resolved?.attachTextView(textView, deferUpdates: deferUpdates)
    resolved?.setToolbarConfiguration(toolbarConfiguration, deferUpdates: deferUpdates)
    resolved?.updateAnnotations(
        annotations.map { MarkdownActiveAnnotation(highlight: $0.highlight, id: $0.id, range: $0.range) },
        deferUpdates: deferUpdates
    )
    return resolved
}

// MARK: - Internal renderer

struct MarkdownToolbarHostView: View {
    #if os(iOS) || os(visionOS)
    fileprivate static let stripHeight: CGFloat = 44
    #else
    fileprivate static let stripHeight: CGFloat = 28
    #endif

    let controller: MarkdownEditorController
    var onMeasuredHeightChange: (@MainActor (CGFloat) -> Void)? = nil

    var body: some View {
        let _ = controller.toolbarPresenceRevision
        let _ = controller.toolbarContentRevision
        if let configuration = controller.toolbarConfiguration {
            let context = MarkdownToolbarContext(controller: controller)
            let rawItems = configuration.items(context)
            let partitioned = Self.partition(rawItems, controller: controller)
            let pinned = Self.keyed(partitioned.pinned)
            let scrollable = Self.keyed(partitioned.scrollable)
            if !pinned.isEmpty || !scrollable.isEmpty {
                let content: some View = Group {
                    if let style = configuration.style {
                        openStyledToolbar(
                            controller: controller,
                            pinned: pinned,
                            scrollable: scrollable,
                            style: style
                        )
                    } else {
                        MarkdownToolbarStyledRenderer(
                            controller: controller,
                            pinned: pinned,
                            scrollable: scrollable,
                            style: DefaultMarkdownToolbarStyle()
                        )
                    }
                }
                if let onMeasuredHeightChange {
                    content
                        .fixedSize(horizontal: false, vertical: true)
                        .onGeometryChange(for: CGFloat.self) { proxy in
                            proxy.size.height
                        } action: { height in
                            onMeasuredHeightChange(height)
                        }
                } else {
                    content
                }
            } else if let onMeasuredHeightChange {
                Color.clear
                    .frame(height: 0)
                    .onGeometryChange(for: CGFloat.self) { proxy in
                        proxy.size.height
                    } action: { height in
                        onMeasuredHeightChange(height)
                    }
                    .onAppear {
                        onMeasuredHeightChange(0)
                    }
            }
        } else if let onMeasuredHeightChange {
            Color.clear
                .frame(height: 0)
                .onAppear {
                    onMeasuredHeightChange(0)
                }
        }
    }

    fileprivate struct KeyedItem: Identifiable {
        let id: AnyHashable
        let item: MarkdownToolbarItem
    }

    private static func keyed(_ items: [MarkdownToolbarItem]) -> [KeyedItem] {
        var counts: [AnyHashable: Int] = [:]
        func unique(_ base: AnyHashable) -> AnyHashable {
            let occurrence = counts[base, default: 0]
            counts[base] = occurrence + 1
            return occurrence == 0 ? base : AnyHashable("\(String(reflecting: base)):\(occurrence)")
        }

        return items.map { item in
            let baseID: AnyHashable
            switch item.kind {
            case let .badge(text):
                baseID = "badge:\(text)"
            case let .button(spec):
                baseID = spec.id ?? AnyHashable("button:\(spec.title)")
            case .defaultFormatting:
                baseID = "defaultFormatting"
            case .divider:
                baseID = "divider"
            case let .format(format):
                baseID = "format:\(format)"
            case .pinned:
                baseID = "pinned"
            case .spacer:
                baseID = "spacer"
            }
            return KeyedItem(id: unique(baseID), item: item)
        }
    }

    @MainActor
    static func partition(
        _ items: [MarkdownToolbarItem],
        controller: MarkdownEditorController
    ) -> (pinned: [MarkdownToolbarItem], scrollable: [MarkdownToolbarItem]) {
        var pinned: [MarkdownToolbarItem] = []
        var scrollable: [MarkdownToolbarItem] = []

        func appendExpanded(
            _ item: MarkdownToolbarItem,
            disabled: Bool,
            toPinned: Bool
        ) {
            let isDisabled = disabled || item.isDisabled
            switch item.kind {
            case .badge, .button, .divider, .format, .spacer:
                let expanded = item.propagatingDisabled(isDisabled)
                if toPinned {
                    pinned.append(expanded)
                } else {
                    scrollable.append(expanded)
                }
            case .defaultFormatting:
                let expanded = MarkdownToolbarItem.expandedDefaultFormatting(for: controller)
                    .map { $0.propagatingDisabled(isDisabled) }
                if toPinned {
                    pinned.append(contentsOf: expanded)
                } else {
                    scrollable.append(contentsOf: expanded)
                }
            case let .pinned(group):
                for nested in group {
                    appendExpanded(nested, disabled: isDisabled, toPinned: true)
                }
            }
        }

        for item in items {
            appendExpanded(item, disabled: false, toPinned: false)
        }
        return (pinned, scrollable)
    }
}

@MainActor
private func openStyledToolbar(
    controller: MarkdownEditorController,
    pinned: [MarkdownToolbarHostView.KeyedItem],
    scrollable: [MarkdownToolbarHostView.KeyedItem],
    style: any MarkdownToolbarStyle
) -> AnyView {
    @MainActor
    func open<S: MarkdownToolbarStyle>(_ style: S) -> AnyView {
        AnyView(
            MarkdownToolbarStyledRenderer(
                controller: controller,
                pinned: pinned,
                scrollable: scrollable,
                style: style
            )
        )
    }
    return open(style)
}

private struct MarkdownToolbarStyledRenderer<Style: MarkdownToolbarStyle>: View {
    let controller: MarkdownEditorController
    let pinned: [MarkdownToolbarHostView.KeyedItem]
    let scrollable: [MarkdownToolbarHostView.KeyedItem]
    let style: Style

    var body: some View {
        style.makeBar(content: MarkdownToolbarBarContent(BarStrip))
    }

    private var BarStrip: some View {
        HStack(spacing: 0) {
            if !scrollable.isEmpty {
                ScrollableStrip(controller: controller, items: scrollable, style: style)
            }

            if !scrollable.isEmpty && !pinned.isEmpty {
                style.makeDivider()
                    .padding(.horizontal, 2)
            }

            if !pinned.isEmpty {
                let pinnedRow = HStack(spacing: 4) {
                    ForEach(pinned) { entry in
                        Self.ItemContent(
                            controller: controller,
                            item: entry.item,
                            style: style
                        )
                    }
                }
                .frame(height: MarkdownToolbarHostView.stripHeight)
                if scrollable.isEmpty {
                    pinnedRow
                        .frame(maxWidth: .infinity, alignment: .trailing)
                } else {
                    pinnedRow
                        .fixedSize(horizontal: true, vertical: false)
                }
            }
        }
    }

    @ViewBuilder
    private static func ButtonLabel(_ spec: MarkdownToolbarItem.ButtonSpec) -> some View {
        if let customLabel = spec.customLabel {
            customLabel
        } else if let systemImage = spec.systemImage {
            Image(systemName: systemImage)
        } else if let displayText = spec.displayText {
            Text(displayText)
        } else {
            Text(EngineStrings.localized(spec.title))
        }
    }

    @MainActor
    @ViewBuilder
    private static func ItemContent(
        controller: MarkdownEditorController,
        item: MarkdownToolbarItem,
        style: Style
    ) -> some View {
        switch item.kind {
        case let .badge(address):
            Text(address)
                .font(.caption.monospaced().weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Color.primary.opacity(0.08), in: Capsule())
                .accessibilityLabel(String(format: EngineStrings.localized("Cell %@"), address))
        case let .button(spec):
            let configuration = MarkdownToolbarItemConfiguration(
                isActive: spec.isActive,
                isDisabled: item.isDisabled,
                isTextOnly: spec.isTextOnly,
                label: MarkdownToolbarItemLabel(ButtonLabel(spec)),
                title: spec.title
            )
            ToolbarItemButton(
                action: spec.action,
                configuration: configuration,
                style: style
            )
        case .defaultFormatting, .pinned:
            EmptyView()
        case .divider:
            style.makeDivider()
        case let .format(format):
            FormatButtonLeaf(
                controller: controller,
                format: format,
                isDisabled: item.isDisabled,
                style: style
            )
        case let .spacer(minLength):
            Spacer(minLength: minLength)
        }
    }

    private struct ScrollableStrip: View {
        let controller: MarkdownEditorController
        let items: [MarkdownToolbarHostView.KeyedItem]
        let style: Style

        @State private var scrollWidth: CGFloat = 0

        var body: some View {
            ScrollView(.horizontal, showsIndicators: false) {
                ContentRow(minWidth: scrollWidth)
            }
            .frame(height: MarkdownToolbarHostView.stripHeight)
            .onGeometryChange(for: CGFloat.self) { proxy in
                proxy.size.width
            } action: { width in
                if abs(scrollWidth - width) > 0.5 {
                    scrollWidth = width
                }
            }
        }

        private func ContentRow(minWidth: CGFloat) -> some View {
            HStack(spacing: 4) {
                ForEach(items) { entry in
                    MarkdownToolbarStyledRenderer.ItemContent(
                        controller: controller,
                        item: entry.item,
                        style: style
                    )
                }
            }
            .frame(minWidth: minWidth, alignment: .leading)
            .frame(maxHeight: .infinity)
        }
    }
}

private struct ToolbarItemButton<Style: MarkdownToolbarStyle>: View {
    let action: @MainActor () -> Void
    let configuration: MarkdownToolbarItemConfiguration
    let style: Style

    var body: some View {
        let localizedTitle = EngineStrings.localized(configuration.title)
        Button(action: action) {
            style.makeItem(configuration: configuration)
        }
        .buttonStyle(.plain)
        .disabled(configuration.isDisabled)
        .accessibilityLabel(localizedTitle)
        .accessibilityAddTraits(configuration.isActive ? .isSelected : [])
        #if os(macOS)
        .help(localizedTitle)
        #endif
    }
}

/// Leaf view for built-in formats so only the affected button re-renders when
/// `currentInlineStyles`, `currentBlockStyle`, or `tableCell` changes.
private struct FormatButtonLeaf<Style: MarkdownToolbarStyle>: View {
    let controller: MarkdownEditorController
    let format: MarkdownToolbarFormat
    let isDisabled: Bool
    let style: Style

    var body: some View {
        let context = MarkdownToolbarContext(controller: controller)
        let isActive = format.isActive(in: context)
        let isEffectivelyDisabled = isDisabled || (controller.isEditingTableCell && format.requiresProse)
        let configuration = MarkdownToolbarItemConfiguration(
            isActive: isActive,
            isDisabled: isEffectivelyDisabled,
            isTextOnly: format.systemImage == nil,
            label: MarkdownToolbarItemLabel(LabelContent),
            title: format.title
        )
        ToolbarItemButton(
            action: { format.trigger(in: context) },
            configuration: configuration,
            style: style
        )
    }

    @ViewBuilder
    private var LabelContent: some View {
        if let systemImage = format.systemImage {
            Image(systemName: systemImage)
        } else {
            Text(format.displayText ?? EngineStrings.localized(format.title))
        }
    }
}

// MARK: - Observation helper

/// Tracks `hasExternalToolbarHost`, `isEditingAnything`, and
/// `toolbarPresenceRevision` using `withObservationTracking` (iOS 17+ /
/// macOS 14+) and delivers coalesced follow-ups via `@MainActor` tasks.
@MainActor
final class ToolbarHostObserver {
    private weak var controller: MarkdownEditorController?
    private var generation = 0
    private var isTracking = false
    private let onChange: @MainActor () -> Void

    init(onChange: @escaping @MainActor () -> Void) {
        self.onChange = onChange
    }

    func attach(to controller: MarkdownEditorController?) {
        guard self.controller !== controller else { return }
        detach()
        self.controller = controller
        guard let controller else { return }
        track(controller)
    }

    func detach() {
        generation &+= 1
        isTracking = false
        controller = nil
    }

    private func track(_ controller: MarkdownEditorController) {
        guard !isTracking else { return }
        isTracking = true
        let token = generation
        withObservationTracking {
            _ = controller.hasExternalToolbarHost
            _ = controller.isEditingAnything
            _ = controller.toolbarPresenceRevision
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.generation == token, let current = self.controller else { return }
                self.isTracking = false
                self.onChange()
                self.track(current)
            }
        }
    }
}
