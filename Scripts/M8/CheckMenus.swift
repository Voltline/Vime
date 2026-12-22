import VimeCore
import Foundation

@main struct CheckMenus {
    static func main() throws {
        let options = [FeedbackListItem(text: "", source: .generated),
                       FeedbackListItem(text: "", source: .rime),
                       FeedbackListItem(text: "", source: .rimeRule, rule: .unknown),
                       FeedbackListItem(text: "", source: .wordCorrection, rule: .edit),
                       FeedbackListItem(text: "", source: .sentenceCorrection, rule: .sentence),
                       FeedbackListItem(text: "", source: .wordCorrection, rule: .edit, coversInput: false)]
        var total = 0
        for length in 0...5 {
            for code in 0..<Int(pow(6.0, Double(length))) {
                var n = code
                let items = (0..<length).map { _ in
                    defer { n /= options.count }
                    return options[n % options.count]
                }
                let old = items.indices.filter {
                    [.wordCorrection, .sentenceCorrection, .rimeRule].contains(items[$0].source) && items[$0].coversInput
                }
                let first = old.first ?? -1
                let eligible = old.count == 1 && (1...2).contains(first)
                    && (items[first].rule == .edit || items[first].rule == .sentence)
                for width in 0...length {
                    let menu = M8MenuBreakdown(items, visible: Array(0..<width))
                    precondition((menu.reason == .noSuggestion) == old.isEmpty)
                    precondition(menu.slot == (eligible ? first : nil))
                    let literal = items.firstIndex { $0.source == .rime }
                    precondition(menu.couldSkipToLiteral == (eligible && (literal ?? -1) > first && (literal ?? 0) < width))
                    let window = items.prefix(width)
                    precondition(menu.extraSuggestionsOffscreen == (old.count > 1 && old.filter { $0 < width }.count == 1
                        && (1...2).contains(first) && first < width && window[first].source != .rimeRule))
                    total += 1
                }
            }
        }
        var batch = M8Reasons()
        batch.observe(M8MenuBreakdown([options[0], options[3], options[1], options[2]], visible: [0,1,2]))
        batch.observe(M8MenuBreakdown([options[0], options[4], options[1]], visible: [0,1,2]))
        var sum = M8Reasons()
        sum.add(batch)
        sum.add(batch)
        precondition(sum.multiple == 2 && sum.multipleWithRime == 2 && sum.extraSuggestionsOffscreen == 2)
        precondition(sum.eligible == 2 && sum.couldSkipToLiteral == 2)
        print("PASS", total, "menu/viewport pairs")
    }
}
