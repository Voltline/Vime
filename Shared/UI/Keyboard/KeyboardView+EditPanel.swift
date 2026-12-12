import VimeCore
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
            view.onTransform = { [weak self] in self?.applyTextTransform($0) }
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
            guard KeyboardEditPanel.offersCopyAndCut else { return }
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
        case .transform:
            guard let selection = context.selection, !selection.isEmpty else {
                announceEdit(String(localized: "先在文本中选中文字")); return
            }
            let options = KeyboardTextTransform.options(for: selection, convert: textTransformConverter)
            guard !options.isEmpty else {
                announceEdit(selection.count > KeyboardTextTransform.maximumLength
                    ? String(localized: "选中的文字太长，无法转换") : String(localized: "没有可用的转换"))
                return
            }
            playFeedback()
            editPanel?.showTransforms(options)
            return
        case .deleteBackward:
            // Held, it repeats with the lighter, throttled feedback the
            // keyboard's own delete key uses.
            playFeedback(editPanel?.isRepeating == true ? .repeatDelete : .letter)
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

    /// Replaces the selection with its rewrite, read again at the tap so a
    /// selection changed meanwhile is rewritten as it now stands.
    func applyTextTransform(_ transform: KeyboardTextTransform) {
        guard panel == .edit else { return }
        if session.isComposing { confirmComposition() }
        guard let selection = editContext.selection, !selection.isEmpty, selection.count <= KeyboardTextTransform.maximumLength,
              let result = transform.apply(selection, convert: textTransformConverter), result != selection else {
            refreshEditPanel(); return
        }
        playFeedback()
        session.invalidateLearningFeedback()
        session.reset(preservingContext: true)
        // Inserting over a selection replaces it.
        apply([.insert(result)])
        announceEdit(String(localized: "已转换"))
        refreshEditPanel()
    }

    private func announceEdit(_ message: String) {
        guard UIAccessibility.isVoiceOverRunning else { return }
        UIAccessibility.post(notification: .announcement, argument: NSAttributedString(
            string: message, attributes: [.accessibilitySpeechQueueAnnouncement: true]))
    }
}
