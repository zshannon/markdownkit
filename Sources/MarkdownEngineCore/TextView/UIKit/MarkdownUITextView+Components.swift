#if os(iOS) || os(visionOS)
//
    //  MarkdownUITextView+Components.swift
    //  MarkdownEngine
//
    //  The arrow keys of a hardware keyboard, which UITextView handles without
    //  asking its delegate the way AppKit does.
//

    import UIKit

    extension MarkdownUITextView {
        /// Offered only beside a component, since they take the arrows from the text view.
        override var keyCommands: [UIKeyCommand]? {
            // The commands of an editor inside a component come by here as well.
            guard isFirstResponder else { return super.keyCommands }
            let arrows = ComponentStep.allCases.filter { component(entered: $0) != nil }.map { step in
                let command = UIKeyCommand(
                    input: step.keyInput, modifierFlags: [], action: #selector(stepIntoComponent(with:)),
                )
                command.wantsPriorityOverSystemBehavior = true
                return command
            }
            return (super.keyCommands ?? []) + arrows
        }

        @objc private func stepIntoComponent(with command: UIKeyCommand) {
            guard let step = ComponentStep.allCases.first(where: { $0.keyInput == command.input }) else { return }
            stepIntoComponent(step)
        }
    }

    private extension PlatformEditorTextView.ComponentStep {
        var keyInput: String {
            switch self {
            case .left: UIKeyCommand.inputLeftArrow
            case .right: UIKeyCommand.inputRightArrow
            case .up: UIKeyCommand.inputUpArrow
            }
        }
    }
#endif
