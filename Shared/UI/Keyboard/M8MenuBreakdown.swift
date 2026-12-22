import VimeCore

/// Each stable menu has exactly one primary reason. Additional flags can overlap.
nonisolated struct M8MenuBreakdown {
    enum Reason: String, CaseIterable {
        case noSuggestion, multiple, lead, afterThird, unknownRule, eligible
    }

    let reason: Reason
    let slot: Int?
    let literal: Int?
    let couldSkipToLiteral: Bool
    let uniqueKnownBackInMultiple: Bool
    let extraSuggestionsOffscreen: Bool
    let hasRimeFlag: Bool

    init(_ items: [FeedbackListItem], visible: [Int]) {
        let suggestions = items.indices.filter {
            items[$0].coversInput && [.wordCorrection, .sentenceCorrection, .rimeRule].contains(items[$0].source)
        }
        let firstLiteral = items.firstIndex { $0.source == .rime && $0.coversInput && $0.rule == .none }
        literal = firstLiteral
        hasRimeFlag = suggestions.contains { items[$0].source == .rimeRule }
        let knownBack = suggestions.filter {
            (1...2).contains($0) && (items[$0].rule == .edit || items[$0].rule == .sentence)
        }
        let visibleBack = knownBack.filter { visible.contains($0) }
        let unique = suggestions.count > 1 && visibleBack.count == 1
        uniqueKnownBackInMultiple = unique
        extraSuggestionsOffscreen = unique && suggestions.filter { visible.contains($0) }.count == 1
        if suggestions.isEmpty { reason = .noSuggestion }
        else if suggestions.count > 1 { reason = .multiple }
        else if suggestions[0] == 0 { reason = .lead }
        else if suggestions[0] > 2 { reason = .afterThird }
        else if knownBack.isEmpty { reason = .unknownRule }
        else { reason = .eligible }
        slot = reason == .eligible ? knownBack.first : nil
        if let i = slot, let j = firstLiteral {
            couldSkipToLiteral = i < j && visible.contains(i) && visible.contains(j)
        } else { couldSkipToLiteral = false }
    }
}

/// Only newly observed menus contribute. A missing breakdown in a legacy
/// snapshot means unknown, not zero observations of every reason.
nonisolated struct M8Reasons: Codable {
    var noSuggestion = 0
    var multiple = 0
    var lead = 0
    var afterThird = 0
    var unknownRule = 0
    var eligible = 0
    var multipleWithRime = 0
    var uniqueKnownBackInMultiple = 0
    var extraSuggestionsOffscreen = 0
    var couldSkipToLiteral = 0

    mutating func observe(_ menu: M8MenuBreakdown) {
        switch menu.reason {
        case .noSuggestion: noSuggestion += 1
        case .multiple:
            multiple += 1
            if menu.hasRimeFlag { multipleWithRime += 1 }
            if menu.uniqueKnownBackInMultiple { uniqueKnownBackInMultiple += 1 }
            if menu.extraSuggestionsOffscreen { extraSuggestionsOffscreen += 1 }
        case .lead: lead += 1
        case .afterThird: afterThird += 1
        case .unknownRule: unknownRule += 1
        case .eligible:
            eligible += 1
            if menu.couldSkipToLiteral { couldSkipToLiteral += 1 }
        }
    }

    mutating func add(_ delta: M8Reasons) {
        noSuggestion += delta.noSuggestion
        multiple += delta.multiple
        lead += delta.lead
        afterThird += delta.afterThird
        unknownRule += delta.unknownRule
        eligible += delta.eligible
        multipleWithRime += delta.multipleWithRime
        uniqueKnownBackInMultiple += delta.uniqueKnownBackInMultiple
        extraSuggestionsOffscreen += delta.extraSuggestionsOffscreen
        couldSkipToLiteral += delta.couldSkipToLiteral
    }
}
