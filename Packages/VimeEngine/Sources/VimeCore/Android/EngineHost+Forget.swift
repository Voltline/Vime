#if os(Android)
import Foundation

/// A long press on a candidate (KeyboardView+Candidates.promptForget): its
/// characters one by one (以词定字), and forgetting what was learned for it.
/// The text argument is "expanded" for the grid's candidates.
extension EngineHost {
    private func token(_ index: Int, expanded: Bool) -> CandidateSelectionToken? {
        let list = expanded ? expandedTokens : tokens
        return list.indices.contains(index) ? list[index] : nil
    }

    /// `{"forget": text?, "characters": [..]}`; empty when there is nothing to offer.
    public func candidateActions(_ index: Int, expanded: Bool) -> String {
        guard let token = token(index, expanded: expanded) else { return "{}" }
        var value: [String: Any] = ["characters": session.candidateCharacters(token) ?? []]
        if let text = session.forgettableCandidate(token) { value["forget"] = text }
        return Self.json(value)
    }

    public func forgetCandidate(_ index: Int, expanded: Bool) -> String {
        guard let token = token(index, expanded: expanded) else { return state([]) }
        session.forgetCandidate(token)
        return state([])
    }

    /// The character at `offset` of candidate `index`.
    public func chooseCharacter(_ index: Int, offset: Int, expanded: Bool) -> String {
        guard let token = token(index, expanded: expanded) else { return state([]) }
        kanaToggle = nil
        return run(session.chooseCharacter(token, at: offset))
    }
}
#endif
