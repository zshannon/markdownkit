#if os(macOS)
//
    //  MarkdownToolbarHost+AppKit.swift
    //  MarkdownEngine
//
    //  AppKit overlay host pinning the built-in declarative toolbar to the bottom
    //  of the editor's scroll view and keeping `NativeTextView.toolbarBottomInset`
    //  in sync whenever no external `MarkdownToolbar(controller:)` is mounted.
//

    import AppKit
    import SwiftUI

    @MainActor
    final class MarkdownToolbarAppKitHost {
        private static let edgePadding: CGFloat = 12

        private weak var controller: MarkdownEditorController?
        private var hostingController: NSHostingController<MarkdownToolbarHostView>?
        private var layoutTask: Task<Void, Never>?
        private var observer: ToolbarHostObserver?
        private weak var scrollView: NSScrollView?
        private var scrollViewFrameObserver: NSObjectProtocol?
        private weak var textView: NativeTextView?

        init(
            scrollView: NSScrollView,
            textView: NativeTextView,
        ) {
            self.scrollView = scrollView
            self.textView = textView
            scrollView.postsFrameChangedNotifications = true
            scrollViewFrameObserver = NotificationCenter.default.addObserver(
                forName: NSView.frameDidChangeNotification,
                object: scrollView,
                queue: .main,
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.layoutToolbar()
                }
            }
        }

        func attach(controller: MarkdownEditorController?) {
            // ToolbarHostObserver owns same-controller visibility changes. Reading
            // observable editing state here subscribes the SwiftUI wrapper as well.
            guard self.controller !== controller else { return }
            hideToolbar()
            hostingController = nil
            self.controller = controller
            observer = ToolbarHostObserver(controller: controller) { [weak self] in self?.refreshVisibility() }
        }

        func detach() {
            observer = nil
            if let scrollViewFrameObserver {
                NotificationCenter.default.removeObserver(scrollViewFrameObserver)
                self.scrollViewFrameObserver = nil
            }
            controller = nil
            hideToolbar()
            hostingController = nil
        }

        func refreshVisibility() {
            let shouldShow = controller.map {
                $0.toolbarConfiguration != nil
                    && !$0.hasExternalToolbarHost
                    && $0.isEditingAnything
            } ?? false

            guard shouldShow, let controller, let scrollView else {
                hideToolbar()
                return
            }

            guard hostingController?.view.superview == nil else { return }
            let host = hostingController ?? makeHost(controller: controller)
            hostingController = host
            scrollView.addSubview(host.view)
            layoutToolbar()
            layoutTask?.cancel()
            layoutTask = Task { @MainActor [weak self, weak host] in
                guard !Task.isCancelled, let self, let host, hostingController === host else { return }
                layoutToolbar()
            }
        }

        private func makeHost(controller: MarkdownEditorController) -> NSHostingController<MarkdownToolbarHostView> {
            let host = NSHostingController(
                rootView: MarkdownToolbarHostView(
                    controller: controller,
                    onMeasuredHeightChange: { [weak self] _ in
                        self?.layoutToolbar()
                    },
                ),
            )
            host.sizingOptions = []
            host.safeAreaRegions = []
            host.view.translatesAutoresizingMaskIntoConstraints = true
            host.view.autoresizingMask = [.width, .maxYMargin]
            return host
        }

        private func hideToolbar() {
            layoutTask?.cancel()
            layoutTask = nil
            if hostingController?.view.superview != nil {
                hostingController?.view.removeFromSuperview()
            }
            textView?.toolbarBottomInset = 0
        }

        private func layoutToolbar() {
            guard let host = hostingController, let scrollView, host.view.superview === scrollView else { return }
            let width = max(0, scrollView.bounds.width - Self.edgePadding * 2)
            guard width > 0 else { return }
            let measured = host.sizeThatFits(in: CGSize(width: width, height: .greatestFiniteMagnitude)).height
            let height = measured.isFinite && measured > 0 ? measured : 0
            let y = scrollView.isFlipped
                ? max(0, scrollView.bounds.height - height - Self.edgePadding)
                : Self.edgePadding
            let targetFrame = CGRect(x: Self.edgePadding, y: y, width: width, height: height)
            if !host.view.frame.equalTo(targetFrame) {
                host.view.frame = targetFrame
            }
            let desiredInset = height > 0.5 ? height + Self.edgePadding : 0
            let isHidden = height <= 0.5
            if host.view.isHidden != isHidden {
                host.view.isHidden = isHidden
            }
            if let textView, abs(textView.toolbarBottomInset - desiredInset) > 0.5 {
                textView.toolbarBottomInset = desiredInset
            }
        }
    }
#endif
