import SwiftUI

@MainActor
extension PlatformEditorCoordinator {
    /// Always refresh the setter, even while a Writing Tools session holds
    /// the native view or a pending edit still targets the same document.
    func receiveBinding(
        _ binding: Binding<String>,
        documentId: String,
        in view: PlatformTextView,
        systemWritingTools: Bool,
    ) {
        updateTextBinding(binding)
        let externalChanged = !(text as NSString).isEqual(to: lastSyncedText)
        runtime.observe(systemWritingTools: systemWritingTools)
        runtime.send(.update(
            documentId: documentId,
            externalChanged: externalChanged,
            matchesNative: externalChanged && (view.string as NSString).isEqual(to: text),
        ))
    }

    /// Buffers the live text under its storage generation and offers it to the binding.
    func syncNative(deferred: Bool, in view: PlatformTextView) {
        let revision = storageGeneration(of: view)
        let value = view.string
        publication = (revision, value)
        runtime.send(.native(
            deferred: deferred, dirty: !(value as NSString).isEqual(to: lastSyncedText), revision: revision,
        ))
    }

    /// A binding can change without a representable update, so check both live
    /// ends again. The setter runs outside the storage guard: it may edit.
    func publishBinding(revision: UInt64, from view: PlatformTextView) {
        guard let publication, publication.revision == revision else { return }
        self.publication = nil
        guard (text as NSString).isEqual(to: lastSyncedText),
              (view.string as NSString).isEqual(to: publication.text) else { return }
        lastSyncedText = publication.text
        text = publication.text
    }

    /// Synchronizes baseline state after programmatic storage edits so the next
    /// SwiftUI update sees the binding already matches storage and does not reload.
    func adoptNativeBaseline(_ value: String) {
        publication = nil
        lastSyncedText = value
        runtime.send(.baseline)
    }

    /// Writes `value` into the SwiftUI binding when it lags behind storage.
    /// Must run outside storage-mutation and deferred-presentation guards.
    func syncBindingIfNeeded(_ value: String) {
        guard !(text as NSString).isEqual(to: value) else { return }
        text = value
    }

    func updateDocument(_ write: DocumentWrite) {
        switch write {
        case .adoptBaseline:
            lastSyncedText = text
        case .switchDocument:
            clearWritingToolsResources()
        default:
            break
        }
        wrapper?.apply(write, coordinator: self)
    }

    func storageGeneration(of view: PlatformTextView) -> UInt64 {
        storageEdits.track(view.mdTextStorage)
        return storageEdits.generation
    }

    // MARK: Writing Tools

    func beginWritingTools(in view: PlatformTextView) {
        clearWritingToolsResources()
        runtime.send(.beginWritingTools(selection: TextSpan(view.mdSelectedRange)))
        guard let manager = view.undoManager else { return }
        wtUndoObserver = NotificationObservers([NotificationCenter.default.addObserver(
            forName: .NSUndoManagerDidUndoChange, object: manager, queue: .main,
        ) { [weak self, weak view] _ in
            MainActor.assumeIsolated {
                guard let self, let view, self.session.writingTools.isActive else { return }
                self.recordWritingToolsUndo(view.string)
            }
        }])
    }

    func recordWritingToolsUndo(_ value: String) {
        wtPostUndoSnapshot = value
        runtime.send(.undoWritingTools)
    }

    func endWritingTools() {
        runtime.observe(systemWritingTools: false)
        runtime.send(.endWritingTools(externalChanged: !(text as NSString).isEqual(to: lastSyncedText)))
    }

    /// Restyles whatever the session left, then syncs it like any other native edit.
    func finishWritingTools(_ result: WritingResult, in view: PlatformEditorTextView) {
        let value = switch result {
        case .external: text
        case .native: view.string
        case .undo: wtPostUndoSnapshot ?? view.string
        }
        clearWritingToolsResources()
        reload(value, in: view, syncsBindingBaseline: result == .external)
        if result != .external { syncNative(deferred: true, in: view) }
    }

    private func clearWritingToolsResources() {
        wtUndoObserver = nil
        wtPostUndoSnapshot = nil
        #if os(macOS)
            cancelChildWindowFix()
            wtChildWindow = nil
            wtInitialChildOrigin = nil
        #endif
    }
}
