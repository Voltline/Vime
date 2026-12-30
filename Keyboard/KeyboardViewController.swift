import VimeCore
import UIKit
import os

/// UIKit can keep two controllers alive during a switch. The dictionaries
/// are process-wide, so only the newest appearance can supply their data.
struct KeyboardLexiconRequests {
    private var pending: UUID?

    mutating func begin() -> UUID {
        let ticket = UUID()
        pending = ticket
        return ticket
    }

    mutating func consume(_ ticket: UUID) -> Bool {
        guard pending == ticket else { return false }
        pending = nil
        return true
    }
}

class KeyboardViewController: UIInputViewController {
    private static var lexiconRequests = KeyboardLexiconRequests()
    private var lexiconRequest: UUID?
    private static let liveControllers = NSHashTable<KeyboardViewController>.weakObjects()
    /// Marked text left in the host when the keyboard went away (WeChat keeps it on scroll-dismiss).
    private let orphanedMark = KeyboardOrphanedMark(defaults: KeyboardOrphanedMark.sharedDefaults)
    private let keyboard = KeyboardView()
    private let synchronizationLog = Logger(subsystem: "com.Voltline.Vime", category: "CompositionSync")
    private let lifecycleLog = Logger(subsystem: "com.Voltline.Vime", category: "ExtensionLifecycle")
    private let startedAt = ProcessInfo.processInfo.systemUptime
    private var knownDocument: String?
    private var knownBefore: String?
    private var knownAfter: String?
    private var knownSelected: String?
    private var isApplyingEdits = false
    /// Vime's own return key is being applied: a chat app may send (and empty
    /// the field) right inside it, which `KeyboardSentMessage` should see.
    private var returnPending = false
    /// The last edit Vime made deleted text, so an empty field is Vime's doing.
    private var lastEditDeleted = false
    private var clipboardVisible = false
    /// Between viewWillAppear and teardown in viewWillDisappear. Outside it UIKit may have
    /// torn down the proxy's connection, and reading it crashed in
    /// _UITextDocumentInterface; late candidate deliveries read it then.
    private var hostAttached = false
    /// False from the host's WillResignActive or DidEnterBackground until it
    /// comes back. The keyboard can stay attached while the host leaves the
    /// foreground, and a late candidate delivery then read a proxy whose
    /// connection was gone, crashing in _UITextDocumentInterface.
    private var hostInForeground = true
    /// Whether the host's text may be read or edited now.
    private var hostReadable: Bool { hostAttached && hostInForeground }
    /// Only iOS releases known to leave the host's top padding give it back.
    private static let compensatesHostPadding = KeyboardHostPadding.compensates(on: ProcessInfo.processInfo.operatingSystemVersion)
    /// The proxy while the host is attached.
    private var attachedProxy: UITextDocumentProxy? { hostReadable ? textDocumentProxy : nil }
    private var partialCommitReceipt: KeyboardPartialCommitReceipt?
    private var consumedLineContext: KeyboardUndoAnchor?
    /// The context and composition as the line-deletion swipe found them.
    private var lineDeletionStart: (snapshot: KeyboardUndoAnchor, mark: String?)?
    private static let documentIdentifierSelector = NSSelectorFromString("documentIdentifier")
    private let cursorLayout = KeyboardProxyCursorLayout()
    /// Set by a swipe on the keys just before its zero move, which then
    /// leaves a selection for the first step to place the caret in.
    private var cursorSwipeStarting = false
    private var selectionSwipe = KeyboardSelectionSwipe()
    /// Set after a cursor swipe stepped past the end of the known text: the
    /// next step reads the proxy again for the line the caret moved into.
    private var cursorPassedKnownEnd = false
    // The host already deduplicates marks (including their selected range).
    // Count actual writes so a candidate-only delivery needs no proxy readback.
    private var markWrites: UInt = 0
    private lazy var host = KeyboardHostConnection(
        setMarkedText: { [weak self] text, range in
            guard let self else { return }
            self.markWrites &+= 1
            self.textDocumentProxy.setMarkedText(text, selectedRange: range)
        },
        unmarkText: { [weak self] in self?.textDocumentProxy.unmarkText() },
        insertText: { [weak self] in self?.textDocumentProxy.insertText($0) },
        deleteBackward: { [weak self] in self?.textDocumentProxy.deleteBackward() },
        moveCursor: { [weak self] in self?.moveCursor(horizontal: $0, vertical: $1) },
        adjustInsertionPosition: { [weak self] in self?.textDocumentProxy.adjustTextPosition(byCharacterOffset: $0) },
        deleteToLineStart: { [weak self] in self?.deleteLinePrefix() ?? "" },
        undoAnchor: { [weak self] in self?.deletionUndoAnchor() }
    )

    // A retained input root belongs to its original controller/host connection.
    override func loadView() { view = KeyboardInputView(keyboard: keyboard) }

    override func viewDidLoad() {
        super.viewDidLoad()
        Self.liveControllers.add(self)
        logLifecycle("loaded")
        if Self.compensatesHostPadding, let own = Bundle.main.bundleIdentifier {
            KeyboardHostPadding.SessionTracker.shared.startObserving(own: own)
        }
        VimeExtensionAudit.start()
        VimeExtensionAudit.recordLifecycle(event: .viewDidLoad)
        keyboard.hasFullAccess = hasFullAccess
        keyboard.setClipboardActive(false)
        keyboard.showsFooter = showsGlobeFooter
        keyboard.needsGlobe = needsInputModeSwitchKey
        keyboard.inputModeListAction = #selector(switchInputMode(_:event:))
        keyboard.inputModeListTarget = self
        keyboard.leftContextProvider = { [weak self] in
            guard let self, let proxy = self.attachedProxy else { return nil }
            return self.committedBefore(proxy)
        }
        keyboard.learningContextProvider = { [weak self] in
            guard let self, let proxy = self.attachedProxy else { return nil }
            return KeyboardLearningContext(document: self.documentIdentity(proxy),
                before: self.committedBefore(proxy), after: proxy.documentContextAfterInput,
                hasSelection: proxy.selectedText?.isEmpty == false)
        }
        keyboard.selectedTextProvider = { [weak self] in self?.attachedProxy?.selectedText }
        keyboard.deletionAvailabilityProvider = { [weak self] in
            guard let proxy = self?.attachedProxy else { return false }
            if proxy.selectedText?.isEmpty == false { return true }
            if let before = proxy.documentContextBeforeInput { return !before.isEmpty }
            // Some hosts redact context. Preserve deletion when UIKit reports
            // text, while an explicitly empty prefix means the caret is at start.
            return proxy.hasText
        }
        keyboard.documentHasTextProvider = { [weak self] in
            guard let proxy = self?.attachedProxy else { return false }
            if proxy.selectedText?.isEmpty == false { return true }
            let before = proxy.documentContextBeforeInput
            let after = proxy.documentContextAfterInput
            if before != nil || after != nil {
                let hasVisibleBefore = before?.contains(where: { !$0.isNewline }) == true
                let hasVisibleAfter = after?.contains(where: { !$0.isNewline }) == true
                return hasVisibleBefore || hasVisibleAfter
            }
            return proxy.hasText
        }
        keyboard.onEdit = { [weak self] edits in self?.apply(edits) }
        keyboard.onLineDeletionWillBegin = { [weak self] in
            guard let self, self.hostReadable else { return }
            self.lineDeletionStart = (self.deletionUndoAnchor(), self.host.markedText)
        }
        keyboard.onCursorGestureEnd = { [weak self] in
            self?.finishCursorGesture()
            self?.rememberContext()
        }
        keyboard.onCursorGestureBegin = { [weak self] in self?.cursorSwipeStarting = true }
        keyboard.onEditsAndPreeditChange = { [weak self] in self?.apply($0, preedit: $1) }
        keyboard.onPreeditChange = { [weak self] in self?.updatePreedit($0) }
        keyboard.onReplaceText = { [weak self] in self?.replaceText($0) ?? false }
        keyboard.onSwitchKeyboard = { [weak self] in self?.advanceToNextInputMode() }
        keyboard.onDismiss = { [weak self] in self?.dismissKeyboard() }
        keyboard.onOpenNumberSymbolSettings = { [weak self] in self?.openNumberSymbolSettings() }
        keyboard.onOpenAppSettings = { [weak self] in
            self?.openApp(KeyboardAppLinks.settings, message: String(localized: "请打开 Vime App，点击底部的“设置”。"))
        }
        NotificationCenter.default.addObserver(self, selector: #selector(hostWillResignActive),
            name: .NSExtensionHostWillResignActive, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(hostDidBecomeActive),
            name: .NSExtensionHostDidBecomeActive, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(hostDidEnterBackground),
            name: .NSExtensionHostDidEnterBackground, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(hostWillEnterForeground),
            name: .NSExtensionHostWillEnterForeground, object: nil)
        host.onUndoAvailabilityChange = { [weak self] in self?.keyboard.canUndoLineDeletion = $0 }
    }

    private func openNumberSymbolSettings() {
        openApp(KeyboardNumberSymbols.settingsURL, message: String(localized: "请打开 Vime → 设置 → 符号与括号。"))
    }

    /// Opens the app, or says where to go when the system will not (without
    /// full access). A keyboard may not present UIAlertController: UIKit
    /// aborts the extension, so the message shows over the keys.
    private func openApp(_ url: URL, message: String) {
        guard let scene = view.window?.windowScene else { return }
        scene.open(url, options: nil) { [weak self] opened in
            guard !opened else { return }
            DispatchQueue.main.async {
                guard let self, self.view.window != nil else { return }
                self.keyboard.showNotice(message)
            }
        }
    }

    /// Reads the system keyboard switcher's current/next list and update date.
    private func keyboardPreferencesSnapshot() -> (list: [String]?, switchedAgo: TimeInterval?) {
        let preferences = UserDefaults(suiteName: "com.apple.keyboard.preferences")
        let list = preferences?.array(forKey: "KeyboardsCurrentAndNext") as? [String]
        let switchedAgo = (preferences?.object(forKey: "KeyboardInputModeUpdateDate") as? Date).map { Date().timeIntervalSince($0) }
        return (list, switchedAgo)
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        keyboard.correctionVisibility.allowedField = { [weak self] in
            guard let self, let proxy = self.attachedProxy, self.hasFullAccess,
                  proxy.isSecureTextEntry != true, proxy.selectedText?.isEmpty != false,
                  proxy.keyboardType == .default, let id = self.stableDocumentIdentifier(proxy) else { return nil }
            switch proxy.textContentType {
            case .password, .newPassword, .oneTimeCode, .creditCardNumber, .username: return nil
            default: return id
            }
        }
        keyboard.configurePersonalization(keyboard.session)
        if Self.compensatesHostPadding {
            let own = Bundle.main.bundleIdentifier ?? ""
            let snapshot = keyboardPreferencesSnapshot()
            let doc = stableDocumentIdentifier(textDocumentProxy)
            let procAge = KeyboardHostPadding.currentProcessAge()
            let decision = KeyboardHostPadding.SessionTracker.shared.beginShowingDecision(
                pid: ProcessInfo.processInfo.processIdentifier,
                document: doc,
                currentAndNext: snapshot.list,
                own: own,
                switchedAgo: snapshot.switchedAgo,
                processStartedAgo: procAge
            )
            if let padding = decision.padding { keyboard.hostTopPadding = padding }
            if let input = view as? KeyboardInputView {
                input.readsHostPadding = decision.padding == nil
                input.trustsCachedHostPadding = decision.trustCachedFull
            }
        }
        hostAttached = true
        hostInForeground = true
        KeyTimingRecorder.shared.beginShowing()
        // Before the clear below, which is the first command of this showing.
        RimeEngine.reopenUserDictionaries()
        keyboard.reloadPreferences()
        (view as? KeyboardInputView)?.attachKeyboard(keyboard)
        let ticket = Self.lexiconRequests.begin()
        lexiconRequest = ticket
        requestSupplementaryLexicon { [weak self] lexicon in
            var pairs: [(shortcut: String, phrase: String)] = []
            var contacts: [String] = []
            for entry in lexicon.entries {
                if entry.userInput != entry.documentText {
                    pairs.append((shortcut: entry.userInput, phrase: entry.documentText))
                } else if !entry.documentText.isEmpty {
                    contacts.append(entry.documentText)
                }
            }
            // The lexicon arrives on a background queue, and the keyboard
            // lays out views; touching them there aborts the extension.
            DispatchQueue.main.async {
                guard let self, self.hostAttached, Self.lexiconRequests.consume(ticket) else { return }
                self.lexiconRequest = nil
                self.keyboard.setTextReplacements(pairs, contacts: contacts)
            }
        }
        logLifecycle("appearing")
        VimeExtensionAudit.recordLifecycle(event: .viewWillAppear)
        host.abandon()
        consumedLineContext = nil
        keyboard.resetComposition()
        orphanedMark.beginShowing()
        clearOrphanedMarkIfNeeded()
        // A pause for memory pressure ends here once memory has recovered,
        // or is checked again when its wait is over.
        if !JapaneseCandidateWorker.LanguageModelStorage.shared.resumeAfterPressure() { scheduleModelResume() }
        keyboard.prepareForInput()
        keyboard.hasFullAccess = hasFullAccess
        updateKeyboardGeometry()
        updateTraits()
        rememberContext()
        let fullAccess = hasFullAccess
        KeyboardExtensionStatus.update { $0.lastSeen = Date(); $0.fullAccess = fullAccess }
    }

    override func viewDidAppear(_ animated: Bool) {
        keyboard.startKeyTimingReplayIfRequested()
        super.viewDidAppear(animated)
        clearOrphanedMarkIfNeeded()
        if orphanedMark.isArmed {
            // The host's context can arrive after the keyboard appears.
            let delays = KeyboardOrphanedMark.retryDelays
            for (index, delay) in delays.enumerated() {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                    guard let self else { return }
                    self.clearOrphanedMarkIfNeeded()
                    if index == delays.count - 1 { self.orphanedMark.finishShowing() }
                }
            }
        }
        clipboardVisible = true
        keyboard.setClipboardActive(true)
    }

    override func viewWillLayoutSubviews() {
        super.viewWillLayoutSubviews()
        updateKeyboardGeometry()
    }

    /// Only the floating iPad keyboard keeps a footer for its globe. A phone puts
    /// it in the toolbar, and the docked iPad layout does so by itself.
    private var showsGlobeFooter: Bool {
        needsInputModeSwitchKey && traitCollection.userInterfaceIdiom == .pad
    }

    private func updateKeyboardGeometry() {
        let landscape = view.window?.windowScene?.interfaceOrientation.isLandscape ?? false
        keyboard.compact = traitCollection.userInterfaceIdiom == .phone && landscape
        // The floating iPad keyboard is narrower than KeyboardMetrics.padMinimumWidth
        // and falls back to the iPhone layout by itself.
        keyboard.pad = traitCollection.userInterfaceIdiom == .pad
        // 13" iPads get the full-size layout in both orientations, as Apple's keyboard does.
        let screen = view.window?.windowScene?.screen.bounds.size ?? .zero
        keyboard.padLarge = keyboard.pad && min(screen.width, screen.height) >= 1000
        keyboard.showsFooter = showsGlobeFooter
        keyboard.needsGlobe = needsInputModeSwitchKey
        (view as? KeyboardInputView)?.refreshSizing()
    }

    override func viewWillDisappear(_ animated: Bool) {
        logLifecycle("disappearing")
        VimeExtensionAudit.recordLifecycle(event: .viewWillDisappear)
        if Self.compensatesHostPadding, let own = Bundle.main.bundleIdentifier {
            let list = UserDefaults(suiteName: "com.apple.keyboard.preferences")?.array(forKey: "KeyboardsCurrentAndNext") as? [String]
            KeyboardHostPadding.SessionTracker.shared.endShowing(
                pid: ProcessInfo.processInfo.processIdentifier, currentAndNext: list, own: own)
        }
        KeyTimingRecorder.shared.endShowing()
        if let lexiconRequest {
            _ = Self.lexiconRequests.consume(lexiconRequest)
            self.lexiconRequest = nil
        }
        keyboard.stopInteractions()
        clipboardVisible = false
        keyboard.setClipboardActive(false)
        keyboard.finishLearningFeedback()
        recordOrphanedMarkedTextIfNeeded()
        host.abandon()
        keyboard.resetComposition()
        // Ignore delayed proxy callbacks during dismissal, including those
        // between willDisappear and didDisappear.
        hostAttached = false
        clearFieldState()
        super.viewWillDisappear(animated)
    }

    private func finishCursorGesture() {
        cursorSwipeStarting = false
        cursorPassedKnownEnd = false
        selectionSwipe.cancel()
        cursorLayout.endGesture()
    }

    private func clearFieldState() {
        knownDocument = nil
        knownBefore = nil
        knownAfter = nil
        knownSelected = nil
        lastEditDeleted = false
        returnPending = false
        partialCommitReceipt = nil
        consumedLineContext = nil
        lineDeletionStart = nil
        finishCursorGesture()
        KeyboardSentMessage.shared.forget()
    }

    private func recordOrphanedMarkedTextIfNeeded() {
        guard let mark = host.markedText, !mark.isEmpty else { return }
        orphanedMark.record()
    }

    /// Clears a mark the host kept from an earlier showing; see `KeyboardOrphanedMark`.
    private func clearOrphanedMarkIfNeeded() {
        guard !isApplyingEdits, let proxy = attachedProxy,
              orphanedMark.shouldClear(hasComposition: host.markedText != nil, selectedText: proxy.selectedText) else { return }
        isApplyingEdits = true
        defer { isApplyingEdits = false }
        host.clearOrphanedMarkedText()
        orphanedMark.noteCleared()
        rememberContext()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        keyboard.correctionVisibility.cancel()
        hostAttached = false
        keyboard.releaseInactiveResources()
        Self.closeSharedFiles()
        if let input = view as? KeyboardInputView {
            input.detachKeyboard()
        }
        VimeExtensionAudit.recordLifecycle(event: .viewDidDisappear)
        logLifecycle("hidden-cleanup-enqueued")
    }

    override func didReceiveMemoryWarning() {
        super.didReceiveMemoryWarning()
        logLifecycle("memory-warning")
        VimeExtensionAudit.recordLifecycle(event: .memoryWarning)
        keyboard.handleMemoryPressure()
        scheduleModelResume()
    }

    private var modelResume: DispatchWorkItem?
    /// Brings the model back by itself once a pressure pause has waited
    /// long enough and memory allows, so typing never needs a retry. While
    /// memory stays short it looks again every `resumeDelays[0]`; a hidden
    /// keyboard leaves it to the next appearance.
    private func scheduleModelResume(atLeast minimum: TimeInterval = 0) {
        modelResume?.cancel()
        let storage = JapaneseCandidateWorker.LanguageModelStorage.shared
        guard let wait = storage.resumeWait() else { return }
        let item = DispatchWorkItem { [weak self] in
            guard let self, self.viewIfLoaded?.window != nil, !storage.resumeAfterPressure() else { return }
            self.scheduleModelResume(atLeast: JapaneseCandidateWorker.LanguageModelStorage.resumeDelays[0])
        }
        modelResume = item
        DispatchQueue.main.asyncAfter(deadline: .now() + max(wait, minimum) + 0.5, execute: item)
    }

    private func logLifecycle(_ event: String) {
        let seconds = Int(ProcessInfo.processInfo.systemUptime - startedAt)
        let instance = String(describing: ObjectIdentifier(self))
        lifecycleLog.notice("Keyboard \(event, privacy: .public); pid=\(ProcessInfo.processInfo.processIdentifier) instance=\(instance, privacy: .public) liveControllers=\(Self.liveControllers.allObjects.count) age=\(seconds)s footprint=\(VimeLanguageModel.footprintMB())MB")
    }

    /// The app switcher, Control Center and the like: the host may be
    /// suspended next, and the extension with it, so the dictionary closes
    /// now rather than on DidEnterBackground, which can come too late.
    @objc private func hostWillResignActive() {
        hostInForeground = false
        keyboard.setClipboardActive(false)
        Self.closeSharedFiles()
    }
    @objc private func hostDidBecomeActive() {
        hostInForeground = true
        guard hostAttached, isViewLoaded, view.window != nil else { return }
        RimeEngine.reopenUserDictionaries()
        guard clipboardVisible else { return }
        keyboard.reloadPreferences()
        keyboard.setClipboardActive(true)
    }

    @objc private func hostDidEnterBackground() {
        hostInForeground = false
        Self.closeSharedFiles()
    }
    @objc private func hostWillEnterForeground() {
        hostInForeground = true
        guard hostAttached, isViewLoaded, view.window != nil else { return }
        RimeEngine.reopenUserDictionaries()
    }

    /// iOS kills a suspended extension that holds a file lock in the App Group
    /// (0xdead10cc), and Rime's open user dictionary holds one. Closing it
    /// waits for Rime's queue, so the process is kept awake meanwhile.
    private static func closeSharedFiles() {
        ProcessInfo.processInfo.performExpiringActivity(withReason: "Close the learned-word dictionary") { expired in
            guard !expired else { return }
            RimeEngine.closeUserDictionaries()
        }
    }

    deinit {
        let instance = String(describing: ObjectIdentifier(self))
        lifecycleLog.notice("Keyboard deallocated; instance=\(instance, privacy: .public) footprint=\(VimeLanguageModel.footprintMB())MB")
    }

    override func textDidChange(_ textInput: UITextInput?) {
        super.textDidChange(textInput)
        if Self.compensatesHostPadding, let own = Bundle.main.bundleIdentifier,
           KeyboardHostPadding.SessionTracker.shared.observedCurrent != own {
            let list = UserDefaults(suiteName: "com.apple.keyboard.preferences")?.array(forKey: "KeyboardsCurrentAndNext") as? [String]
            KeyboardHostPadding.SessionTracker.shared.noteCurrentInputMode(list, own: own)
        }
        hostTextDidChange(updatingTraits: true)
    }

    override func selectionDidChange(_ textInput: UITextInput?) {
        super.selectionDidChange(textInput)
        hostTextDidChange(updatingTraits: false)
    }

    /// The host's text or selection changed: an edit Vime did not make drops
    /// the composition.
    private func hostTextDidChange(updatingTraits: Bool) {
        guard hostReadable else { return }
        clearOrphanedMarkIfNeeded()
        // The caret drag confirmed the composition when it began, and each of
        // its steps reports here. Reading the context and refreshing for each
        // step lagged the caret; the drag's end catches up once.
        if keyboard.isMovingCursor { keyboard.hostContextDidChange(); return }
        // Only reuse a snapshot inside this callback. Resetting the session
        // or updating field traits can edit the document, invalidating it.
        var snapshot = isApplyingEdits ? nil : attachedProxy.map({ documentSnapshot($0) })
        if let context = snapshot, contextChanged(context) {
            if let knownDocument, knownDocument != context.document {
                keyboard.stopInteractions()
                clearFieldState()
            }
            snapshot = nil
            partialCommitReceipt = nil
            recordOrphanedMarkedTextIfNeeded()
            host.abandon()
            keyboard.resetComposition()
        }
        if updatingTraits { updateTraits() }
        rememberContext(updatingTraits ? nil : snapshot)
        if !isApplyingEdits { keyboard.hostContextDidChange() }
    }

    private func updateTraits() {
        keyboard.hasFullAccess = hasFullAccess
        keyboard.returnKeyType = textDocumentProxy.returnKeyType ?? .default
        keyboard.setField(keyboardType: textDocumentProxy.keyboardType ?? .default,
                          textContentType: textDocumentProxy.textContentType ?? nil)
        keyboard.autocapitalizationType = textDocumentProxy.autocapitalizationType ?? .sentences
        keyboard.autocorrectionType = textDocumentProxy.autocorrectionType ?? .default
    }

    private func committedBefore(_ proxy: any UITextDocumentProxy) -> String? {
        guard let left = proxy.documentContextBeforeInput else { return nil }
        guard let mark = host.markedText, left.hasSuffix(mark) else { return left }
        return String(left.dropLast(mark.count))
    }

    private func rememberContext(_ snapshot: KeyboardUndoAnchor? = nil) {
        guard hostReadable, let context = snapshot ?? attachedProxy.map({ documentSnapshot($0) }) else { return }
        knownDocument = context.document
        knownBefore = context.before
        knownAfter = context.after
        knownSelected = context.selection
        if context.selection?.isEmpty == false {
            // A selection can hide all text in the field without a send.
            KeyboardSentMessage.shared.forget()
        } else {
            KeyboardSentMessage.shared.observe(document: context.document, before: knownBefore, after: knownAfter,
                ownDeletion: lastEditDeleted || (isApplyingEdits && !returnPending))
        }
        if let consumedLineContext, context != consumedLineContext {
            self.consumedLineContext = nil
        }
    }

    private func contextChanged(_ context: KeyboardUndoAnchor) -> Bool {
        if partialCommitReceipt?.acknowledges(document: context.document, before: context.before,
            after: context.after, selection: context.selection) == true { return false }
        let documentChanged = knownDocument != context.document
        let beforeChanged = knownBefore != context.before
        let afterChanged = knownAfter != context.after
        let selectionChanged = knownSelected != context.selection
        let changed = documentChanged || beforeChanged || afterChanged || selectionChanged
        if changed && host.markedText != nil {
            // Counts/flags only: never expose host text or the user's candidates.
            synchronizationLog.notice("Composition reset: document=\(documentChanged) before=\(beforeChanged) after=\(afterChanged) selection=\(selectionChanged) partial=\(self.partialCommitReceipt != nil) markedLength=\(self.host.markedText?.utf16.count ?? 0)")
        }
        return changed
    }

    private func apply(_ edits: [KeyboardEdit]) {
        guard hostReadable else { return }
        orphanedMark.cancel()
        partialCommitReceipt = nil
        if edits.contains(.undoLineDeletion) { consumedLineContext = nil }
        noteOwnEdits(edits)
        isApplyingEdits = true
        defer { isApplyingEdits = false; returnPending = false }
        host.apply(edits)
        rememberContext()
    }

    private func replaceText(_ replacement: KeyboardTextReplacement) -> Bool {
        guard hostReadable else { return false }
        isApplyingEdits = true
        defer { isApplyingEdits = false }
        guard host.replaceText(replacement) else { return false }
        lastEditDeleted = true
        partialCommitReceipt = KeyboardPartialCommitReceipt(replacement: replacement)
        rememberContext()
        return true
    }

    private func apply(_ edits: [KeyboardEdit], preedit: KeyboardPreedit?) {
        guard let proxy = attachedProxy else { return }
        partialCommitReceipt = KeyboardPartialCommitReceipt(document: documentIdentity(proxy),
            before: proxy.documentContextBeforeInput, after: proxy.documentContextAfterInput,
            selection: proxy.selectedText, ownedMark: host.markedText, edits: edits, preedit: preedit)
        noteOwnEdits(edits)
        isApplyingEdits = true
        defer { isApplyingEdits = false; returnPending = false }
        host.apply(edits, preedit: preedit)
        rememberContext()
    }

    private func noteOwnEdits(_ edits: [KeyboardEdit]) {
        returnPending = edits.contains(.returnKey)
        for edit in edits {
            switch edit {
            case .deleteBackward, .deleteToLineStart: lastEditDeleted = true
            case .insert, .insertPair, .returnKey, .undoLineDeletion: lastEditDeleted = false
            case .moveCursor: break
            }
        }
    }

    private func stableDocumentIdentifier(_ proxy: any UITextDocumentProxy) -> String? {
        // Read the Objective-C object before bridging: a disconnected UIKit
        // proxy sometimes returns nil despite the Swift UUID signature.
        if let object = proxy as? NSObject,
           object.responds(to: Self.documentIdentifierSelector),
           let identifier = object.perform(Self.documentIdentifierSelector)?.takeUnretainedValue() as? NSUUID {
            return identifier.uuidString
        }
        return nil
    }

    private func documentIdentity(_ proxy: any UITextDocumentProxy) -> String {
        stableDocumentIdentifier(proxy) ?? String(describing: ObjectIdentifier(proxy as AnyObject))
    }

    private func moveCursor(horizontal: Int, vertical: Int) {
        let proxy = textDocumentProxy
        let width = keyboard.bounds.width - 48
        if horizontal == 0 && vertical == 0 {
            let before = proxy.documentContextBeforeInput ?? ""
            let selected = proxy.selectedText ?? ""
            let after = proxy.documentContextAfterInput ?? ""
            let swipe = cursorSwipeStarting
            cursorSwipeStarting = false
            selectionSwipe.cancel()
            if !selected.isEmpty, swipe {
                // The first step's direction decides which end the caret appears at.
                selectionSwipe.begin(before: before, selected: selected, after: after)
            } else if !selected.isEmpty {
                // The edit panel's arrows count from the selection's right edge.
                collapseSelectionToEnd(selected)
            }
            cursorPassedKnownEnd = false
            cursorLayout.beginGesture(before: before + selected, after: after, width: width)
            return
        }
        if cursorPassedKnownEnd {
            let before = proxy.documentContextBeforeInput ?? ""
            let after = proxy.documentContextAfterInput ?? ""
            if cursorLayout.isUnchanged(before: before, after: after) {
                // The host has not moved yet, or the document ends here: a
                // further right step waits; any other keeps the known text.
                if vertical == 0, horizontal > 0 { return }
                cursorPassedKnownEnd = false
            } else {
                cursorPassedKnownEnd = false
                cursorLayout.beginGesture(before: before, after: after, width: width)
            }
        }
        if let placement = selectionSwipe.place(horizontal: horizontal, vertical: vertical) {
            collapseSelectionToEnd(placement.selected)
            if placement.backFromEnd > 0 { proxy.adjustTextPosition(byCharacterOffset: -placement.backFromEnd) }
            cursorLayout.beginGesture(before: placement.before, after: placement.after, width: width)
            if placement.consumesStep { return }
        }
        if vertical == 0, horizontal > 0, cursorLayout.isAtRecordedEnd {
            // The proxy's after-context ends at the line break: step over it
            // and read the next line on the following step.
            proxy.adjustTextPosition(byCharacterOffset: 1)
            cursorPassedKnownEnd = true
            return
        }
        let offset = cursorLayout.moveInGesture(horizontal: horizontal, vertical: vertical)
        if offset != 0 { proxy.adjustTextPosition(byCharacterOffset: offset) }
    }

    /// Collapses the selection to its right edge without editing text
    /// (preserving rich-text attributes and undo history): stepping -1 then +1
    /// always has at least the selected text to the left of range.end.
    private func collapseSelectionToEnd(_ selected: String) {
        guard !selected.isEmpty else { return }
        let lastStep = selected.last.map { $0.utf16.count } ?? 1
        textDocumentProxy.adjustTextPosition(byCharacterOffset: -lastStep)
        textDocumentProxy.adjustTextPosition(byCharacterOffset: lastStep)
        knownSelected = nil
    }

    private func deletionUndoAnchor() -> KeyboardUndoAnchor {
        documentSnapshot(textDocumentProxy)
    }

    private func documentSnapshot(_ proxy: any UITextDocumentProxy) -> KeyboardUndoAnchor {
        return KeyboardUndoAnchor(document: documentIdentity(proxy),
            before: proxy.documentContextBeforeInput, after: proxy.documentContextAfterInput, selection: proxy.selectedText)
    }

    private func deleteLinePrefix() -> String {
        let proxy = textDocumentProxy
        var deleted = ""
        // A context snapshot authorizes one batch only. Remote proxies can
        // return the same snapshot after every delete (and the next gesture).
        // Continue through a truncated line only when the host shows progress.
        // The first batch reads the context from before the composition was
        // dropped: the proxy may not show that edit yet.
        let start = lineDeletionStart
        lineDeletionStart = nil
        let document = start?.snapshot.document ?? documentIdentity(proxy)
        for batch in 0..<64 {
            guard hostReadable, documentIdentity(proxy) == document else { return "" }
            let snapshot = batch == 0 ? start?.snapshot ?? deletionUndoAnchor() : deletionUndoAnchor()
            guard snapshot.document == document else { return "" }
            guard snapshot != consumedLineContext else { break }
            var selected = snapshot.selection ?? ""
            var before = snapshot.before ?? ""
            if batch == 0, let mark = start?.mark, !mark.isEmpty {
                // The mark sits at the caret and was taken away, with any
                // selection inside it.
                selected = ""
                if before.hasSuffix(mark) { before.removeLast(mark.count) }
            }
            let prefix = before.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).last ?? ""
            guard !prefix.isEmpty || !selected.isEmpty else { break }
            consumedLineContext = snapshot
            if !selected.isEmpty { proxy.deleteBackward() }
            for _ in prefix { proxy.deleteBackward() }
            deleted = prefix + selected + deleted
            if before.contains(where: \.isNewline) { break }
        }
        return deleted
    }

    private func updatePreedit(_ preedit: KeyboardPreedit?) {
        guard hostReadable else { return }
        if let preedit { orphanedMark.cancel(); partialCommitReceipt?.updatePreedit(preedit) }
        else { partialCommitReceipt = nil }
        isApplyingEdits = true
        defer { isApplyingEdits = false }
        let writes = markWrites
        host.updatePreedit(preedit)
        if preedit == nil || writes != markWrites { rememberContext() }
    }

    @objc private func switchInputMode(_ sender: UIView, event: UIEvent) {
        keyboard.confirmComposition()
        keyboard.stopInteractions()
        handleInputModeList(from: sender, with: event)
    }
}
