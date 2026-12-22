#if os(iOS) || os(visionOS)
//
    //  MarkdownToolbarHost+UIKit.swift
    //  MarkdownEngine
//
    //  UIKit container view hosting `MarkdownUITextView` edge-to-edge plus the
    //  built-in keyboard-docked toolbar overlay when no external
    //  `MarkdownToolbar(controller:)` is mounted.
//

    import SwiftUI
    import UIKit

    @MainActor
    final class MarkdownEditorUIContainerView: UIView {
        private static let edgePadding: CGFloat = 8

        let textView: MarkdownUITextView

        private var appliedToolbarBottomInset: CGFloat = 0
        private weak var controller: MarkdownEditorController?
        private var hostingController: UIHostingController<MarkdownToolbarHostView>?
        private var observer: ToolbarHostObserver?
        private var toolbarConstraints: [NSLayoutConstraint] = []

        init(textView: MarkdownUITextView) {
            self.textView = textView
            super.init(frame: .zero)
            textView.translatesAutoresizingMaskIntoConstraints = false
            addSubview(textView)
            NSLayoutConstraint.activate([
                textView.topAnchor.constraint(equalTo: topAnchor),
                textView.leadingAnchor.constraint(equalTo: leadingAnchor),
                textView.trailingAnchor.constraint(equalTo: trailingAnchor),
                textView.bottomAnchor.constraint(equalTo: bottomAnchor),
            ])
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) {
            fatalError("init(coder:) is not supported")
        }

        func attach(controller: MarkdownEditorController?) {
            // ToolbarHostObserver owns same-controller visibility changes. Reading
            // observable editing state here subscribes the SwiftUI wrapper as well.
            guard self.controller !== controller else { return }
            hideToolbar()
            hostingController = nil
            self.controller = controller
            observeVisibility()
        }

        func detach() {
            observer = nil
            controller = nil
            hideToolbar()
            hostingController = nil
        }

        private func observeVisibility() {
            observer = ToolbarHostObserver(controller: window == nil ? nil : controller) { [weak self] in
                self?.refreshVisibility()
            }
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            observeVisibility()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            if let hostingController, hostingController.view.superview === self {
                let measuredHeight = hostingController.view.frame.height
                setAppliedBottomInset(measuredHeight > 0.5 ? measuredHeight + Self.edgePadding : 0)
            } else {
                setAppliedBottomInset(0)
            }
        }

        func refreshVisibility() {
            let shouldShow = controller.map {
                $0.toolbarConfiguration != nil
                    && !$0.hasExternalToolbarHost
                    && $0.isEditingAnything
            } ?? false

            guard shouldShow, let controller else {
                hideToolbar()
                return
            }
            guard hostingController?.view.superview == nil else { return }
            let host = hostingController ?? makeHost(controller: controller)
            hostingController = host
            addSubview(host.view)

            let constraints = [
                host.view.leadingAnchor.constraint(
                    equalTo: safeAreaLayoutGuide.leadingAnchor,
                    constant: Self.edgePadding,
                ),
                host.view.trailingAnchor.constraint(
                    equalTo: safeAreaLayoutGuide.trailingAnchor,
                    constant: -Self.edgePadding,
                ),
                host.view.bottomAnchor.constraint(equalTo: keyboardLayoutGuide.topAnchor, constant: -Self.edgePadding),
            ]
            NSLayoutConstraint.activate(constraints)
            toolbarConstraints = constraints
            setNeedsLayout()
        }

        private func makeHost(controller: MarkdownEditorController) -> UIHostingController<MarkdownToolbarHostView> {
            let host = UIHostingController(
                rootView: MarkdownToolbarHostView(
                    controller: controller,
                    onMeasuredHeightChange: { [weak self] _ in
                        self?.setNeedsLayout()
                    },
                ),
            )
            host.safeAreaRegions = []
            host.sizingOptions = [.intrinsicContentSize]
            host.view.backgroundColor = .clear
            host.view.translatesAutoresizingMaskIntoConstraints = false
            return host
        }

        private func hideToolbar() {
            if hostingController?.view.superview != nil {
                NSLayoutConstraint.deactivate(toolbarConstraints)
                toolbarConstraints = []
                hostingController?.view.removeFromSuperview()
            }
            setAppliedBottomInset(0)
        }

        private func setAppliedBottomInset(_ next: CGFloat) {
            let clamped = max(0, next)
            let delta = clamped - appliedToolbarBottomInset
            guard abs(delta) > 0.5 else { return }
            appliedToolbarBottomInset = clamped
            textView.contentInset.bottom = max(0, textView.contentInset.bottom + delta)
            textView.verticalScrollIndicatorInsets.bottom = max(
                0,
                textView.verticalScrollIndicatorInsets.bottom + delta,
            )
        }
    }
#endif
