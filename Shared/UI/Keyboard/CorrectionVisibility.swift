@_spi(M8Survey) import VimeCore
import UIKit

/// Credit a skip only for a stable, fully visible correction in the same input field.
@MainActor final class CorrectionVisibility {
    var allowedField: (() -> String?)?
    private var task: Task<Void, Never>?
    private var current: CandidateSelectionToken?
    private var field: String?
    private var visible: [Int] = []
    private var offset: CGPoint = .zero
    func cancel() {
        task?.cancel()
        task = nil
        current = nil
        field = nil
        visible = []
    }

    private func visibleIndices(_ view: KeyboardView) -> [Int] {
        let scroll = view.candidateScroll
        guard let window = view.window, !window.isHidden, view.panel == .keyboard,
              !scroll.isDragging, !scroll.isDecelerating, !scroll.bounds.isEmpty else { return [] }
        var ancestor: UIView? = scroll
        while let item = ancestor {
            if item.isHidden || item.alpha < 0.99 { return [] }
            ancestor = item.superview
        }
        return view.stripButtons.indices.filter { i in
            let button = view.stripButtons[i]
            return !button.isHidden && button.isUserInteractionEnabled && !button.bounds.isEmpty
                && scroll.bounds.contains(button.convert(button.bounds, to: scroll))
                && window.bounds.contains(button.convert(button.bounds, to: window))
        }
    }

    private func active(_ session: ChineseInputSession) -> Bool {
        return session.observesTrialCorrections
    }

    func schedule(_ view: KeyboardView) {
        guard view.panel == .keyboard,
              let session = view.session as? ChineseInputSession, active(session), session.candidatesAreCurrent,
              session.isComposing, let token = view.displayedCandidates.first?.selectionToken else {
            cancel()
            return
        }
        guard current != token else { return }
        cancel()
        current = token
        task = Task { [weak self, weak view, weak session] in
            do { try await Task.sleep(for: .milliseconds(50)) } catch { return }
            guard let self, let view, let session, let doc = self.allowedField?(),
                  self.current == token, session.candidatesAreCurrent else { return }
            let initial = self.visibleIndices(view)
            let origin = view.candidateScroll.contentOffset
            guard !initial.isEmpty else { return }
            do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
            guard self.current == token, self.active(session), self.allowedField?() == doc,
                  view.candidateScroll.contentOffset == origin, self.visibleIndices(view) == initial,
                  case .list(_, let items) = session.shadowMenu(for: token) else { return }
            guard let slot = M8MenuBreakdown(items, visible: initial).slot, initial.contains(slot) else { return }
            self.field = doc
            self.visible = initial
            self.offset = origin
        }
    }

    func tapped(_ token: CandidateSelectionToken, in view: KeyboardView) {
        defer { cancel() }
        guard let field, allowedField?() == field,
              view.displayedCandidates.first?.selectionToken == current,
              let session = view.session as? ChineseInputSession, active(session),
              session.shadowMenu(for: token) != nil,
              let i = view.displayedCandidates.firstIndex(where: { $0.selectionToken == token }),
              offset == view.candidateScroll.contentOffset, visible.contains(i),
              visibleIndices(view) == visible else { return }
        session.trialTap(token, visible: visible)
    }
}
