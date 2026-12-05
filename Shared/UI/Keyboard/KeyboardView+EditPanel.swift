import UIKit

/// The clipboard the editing panel copies to and pastes from. A keyboard
/// reaches the system pasteboard only with Full Access.
struct KeyboardEditPasteboard {
    var readText: () -> String?
    var writeText: (String) -> Void

    static let system = KeyboardEditPasteboard(
        readText: { UIPasteboard.general.hasStrings ? UIPasteboard.general.string : nil },
        writeText: { UIPasteboard.general.string = $0 })
}

// The text editing panel: caret keys, copy/cut/paste and editing keys.
extension KeyboardView {
    func openEditPanel() {
        // Moving the caret under marked text would end it in the host without
        // the session knowing, so commit the composition first, as the cursor
        // gesture does.
        emojiSearchActive = false
        confirmComposition()
        session.finishLearningFeedback()
        panel = .edit
        if editPanel == nil {
            let view = KeyboardEditPanel()
            view.onAction = { [weak self] in self?.performEditAction($0) }
            addSubview(view)
            editPanel = view
        }
        refresh()
        UIAccessibility.post(notification: .screenChanged, argument: editPanel)
    }

    var editContext: KeyboardEditContext {
        let context = learningContextProvider?()
        return KeyboardEditContext(before: context?.before, after: context?.after, selection: selectedTextProvider?())
    }

    func refreshEditPanel() {
        guard panel == .edit else { return }
        editPanel?.update(hasFullAccess: hasFullAccess, hasSelection: editContext.hasSelection)
    }

    func performEditAction(_ action: KeyboardEditAction) {
        guard panel == .edit else { return }
        // A composition started elsewhere (a delayed delivery) is committed
        // before any edit lands beside it.
        if session.isComposing { confirmComposition() }
        let context = editContext
        switch action {
        case .copy, .cut:
            guard hasFullAccess, let selection = context.selection, !selection.isEmpty else {
                announceEdit(hasFullAccess ? String(localized: "先在文本中选中文字") : String(localized: "需要允许键盘完全访问"))
                return
            }
            playFeedback()
            editPasteboard.writeText(selection)
            if action == .cut {
                session.invalidateLearningFeedback()
                // The proxy's delete removes the whole selection.
                apply([.deleteBackward])
                announceEdit(String(localized: "已剪切"))
            } else {
                announceEdit(String(localized: "已复制"))
            }
        case .paste:
            guard hasFullAccess else { announceEdit(String(localized: "需要允许键盘完全访问")); return }
            guard let text = editPasteboard.readText(), !text.isEmpty else {
                announceEdit(String(localized: "剪贴板里没有文字")); return
            }
            playFeedback()
            session.invalidateLearningFeedback()
            session.reset(preservingContext: true)
            apply([.insert(text)])
            announceEdit(String(localized: "已粘贴"))
        case .deleteBackward:
            playFeedback(.letter)
            session.invalidateLearningFeedback()
            apply([.deleteBackward])
        case .newline:
            playFeedback()
            apply(KeyboardEditCommands.edits(for: action, context: context))
        default:
            playFeedback(.cursorTick)
            session.finishLearningFeedback()
            apply(KeyboardEditCommands.edits(for: action, context: context))
            onCursorGestureEnd?()
        }
        refreshEditPanel()
    }

    private func announceEdit(_ message: String) {
        guard UIAccessibility.isVoiceOverRunning else { return }
        UIAccessibility.post(notification: .announcement, argument: NSAttributedString(
            string: message, attributes: [.accessibilitySpeechQueueAnnouncement: true]))
    }
}
