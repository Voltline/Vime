import Foundation

/// The Japanese comma and full stop: 、。 by default, ，． as in science and
/// legal writing, or a mix. What the keys type as 、 and 。 follows it; the
/// symbol panel still offers every form.
public nonisolated enum JapanesePunctuationStyle: String, CaseIterable, Codable, Sendable {
    case touten = "、。"
    case comma = "，．"
    case toutenPeriod = "、．"
    case commaKuten = "，。"

    var commaMark: String { String(rawValue.first!) }
    var periodMark: String { String(rawValue.last!) }
}
