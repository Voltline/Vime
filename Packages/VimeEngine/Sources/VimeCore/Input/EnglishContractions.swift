import Foundation

/// Words typed without their apostrophe that are not words themselves
/// (dont, im), and a lone i. Words that are also words (cant, wont, ill,
/// id, lets, were, hell, shell) are left alone.
public nonisolated enum EnglishContractions {
    private static let table: [String: String] = [
        "i": "I", "im": "I'm", "ive": "I've",
        "dont": "don't", "doesnt": "doesn't", "didnt": "didn't", "isnt": "isn't", "arent": "aren't",
        "wasnt": "wasn't", "werent": "weren't", "havent": "haven't", "hasnt": "hasn't", "hadnt": "hadn't",
        "couldnt": "couldn't", "shouldnt": "shouldn't", "wouldnt": "wouldn't", "mustnt": "mustn't",
        "neednt": "needn't", "aint": "ain't",
        "thats": "that's", "whats": "what's", "theres": "there's", "heres": "here's", "wheres": "where's",
        "whos": "who's", "hows": "how's", "youre": "you're", "theyre": "they're",
        "youve": "you've", "weve": "we've", "theyve": "they've", "couldve": "could've",
        "shouldve": "should've", "wouldve": "would've", "youll": "you'll", "theyll": "they'll",
        "youd": "you'd", "theyd": "they'd", "itd": "it'd", "shes": "she's", "hed": "he'd",
    ]

    /// The fixed spelling in the word's case (Dont → Don't, DONT → DON'T),
    /// or nil when the word is fine.
    public static func fix(_ word: String) -> String? {
        guard let fixed = table[word.lowercased()] else { return nil }
        if word == "i" || word == "I" { return word == "i" ? "I" : nil }
        if word.count >= 2, word.allSatisfy(\.isUppercase) { return fixed.uppercased() }
        if word.first?.isUppercase == true { return fixed.prefix(1).uppercased() + fixed.dropFirst() }
        return fixed
    }
}
