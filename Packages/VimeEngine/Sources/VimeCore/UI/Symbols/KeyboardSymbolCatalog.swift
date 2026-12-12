import Foundation

public enum KeyboardSymbolCatalog {
    public struct Item: Decodable, Sendable { public let text: String; public let name: String }
    public struct Group: Decodable, Sendable { public let name: String; public let items: [Item] }
    struct Catalog: Decodable { let version: String; let groups: [Group] }
    static let emoji: Catalog = {
        guard let url = Bundle.sharedResources.url(forResource: "EmojiCatalog", withExtension: "json"),
              let data = try? Data(contentsOf: url), let catalog = try? JSONDecoder().decode(Catalog.self, from: data)
        else { return Catalog(version: "", groups: []) }
        return catalog
    }()
    /// The emoji panel's categories: skin-tone components and Unicode's
    /// symbol emoji stay out (the symbol panel holds symbols).
    public static let emojiGroups = emoji.groups.filter { $0.name != "Component" && $0.name != "Symbols" }
    static let emojiNames = Dictionary(emoji.groups.flatMap(\.items).map { ($0.text, $0.name) }, uniquingKeysWith: { first, _ in first })
    /// Group names stay stable Chinese IDs; the catalog localizes them for display.
    public static func title(for name: String) -> String {
        let key = ["Smileys & Emotion": "表情", "People & Body": "人物", "Component": "组件",
                   "Animals & Nature": "自然", "Food & Drink": "饮食", "Travel & Places": "出行",
                   "Activities": "活动", "Objects": "物品", "Symbols": "符号", "Flags": "旗帜"][name] ?? name
        return String(localized: String.LocalizationValue(key))
    }
    /// Text symbols use text presentation even when Unicode also has an emoji
    /// form. In particular arrows must stay small monochrome arrow characters.
    /// The first group is the common page for the current input language:
    /// one screen of 7 × 5 keys, read row by row, commonest first.
    public static func symbols(for language: KeyboardInputLanguage) -> [Group] {
        let common = switch language {
        case .japanese: commonJapanese
        case .chinese: commonChinese
        case .korean: commonKorean
        case .english: commonEnglish
        }
        return [common] + symbolGroups
    }
    /// 常用 fills the symbol panel's first page: 7 × 5 less ABC and delete.
    static let commonChinese = group("常用", "， | 。 | ？ | ！ | 、 | ： | ； | “ | ” | （ | ） | 《 | 》 | …… | —— | · | 【 | 】 | 「 | 」 | ～ | ℃ | % | ¥ | @ | # | & | → | ‘ | ’ | * | + | ×")
    /// Korean writes half-width punctuation, plus the jamo and marks of ㅋㅋ, ㅠㅠ and ^^.
    static let commonKorean = group("常用", ". | , | ? | ! | ~ | … | · | ' | \" | ( | ) | ^ | ♡ | ♥ | ★ | ☆ | ㅋ | ㅎ | ㅠ | ㅜ | @ | # | % | & | * | + | - | = | / | : | ; | ₩ | →")
    static let commonEnglish = group("常用", ". | , | ? | ! | ' | \" | - | ( | ) | : | ; | / | @ | # | $ | % | & | * | + | = | _ | ~ | ^ | … | • | → | ← | ★ | ♥ | ° | € | £ | ¥")
    static let commonJapanese = group("常用", "、 | 。 | ？ | ！ | 「 | 」 | ・ | ー | 〜 | … | 『 | 』 | （ | ） | ： | ／ | ※ | ♪ | ☆ | 【 | 】 | 〒 | 々 | → | ＠ | ＃ | ％ | ＆ | ＊ | ＋ | ＝ | ○ | ★")
    private static let symbolGroups: [Group] = [
        group("括号", "( | ) | [ | ] | { | } | < | > | （ | ） | ［ | ］ | ｛ | ｝ | ＜ | ＞ | 「 | 」 | 『 | 』 | 【 | 】 | 〔 | 〕 | 〈 | 〉 | 《 | 》 | 〖 | 〗 | 〘 | 〙 | 〚 | 〛 | ⌈ | ⌉ | ⌊ | ⌋ | ⟨ | ⟩"),
        group("标点", "| | \\ | _ | 。 | 、 | ， | ． | ！ | ？ | ： | ； | … | ‥ | · | ・ | 〜 | ～ | ー | — | – | ＿ | ﹏ | ' | \" | ‘ | ’ | “ | ” | « | » | ‹ | › | ¡ | ¿ | ‧ | ′ | ″ | § | ¶ | † | ‡ | ※ | 々 | 〃 | 〆"),
        group("数学", "+ | − | × | ÷ | = | ≠ | ≈ | ≃ | ≅ | ≡ | < | > | ≤ | ≥ | ± | ∓ | ∞ | √ | ∛ | ∜ | ∑ | ∏ | ∫ | ∬ | ∮ | ∂ | ∆ | ∇ | ∈ | ∉ | ∋ | ∅ | ⊂ | ⊃ | ⊆ | ⊇ | ∪ | ∩ | ∧ | ∨ | ¬ | ∀ | ∃ | ∴ | ∵ | ⊥ | ∥ | ∠ | ° | ‰ | ‱"),
        group("单位", "¥ | ￥ | $ | € | £ | ₩ | ¢ | ₽ | ₹ | ฿ | ₫ | ₱ | ₺ | ₴ | ₿ | °C | °F | ℃ | ℉ | ㎜ | ㎝ | ㎞ | ㎡ | ㎢ | ㎥ | ㎎ | ㎏ | ㏄ | ㍑ | μm | nm | Hz | kHz | MHz | GHz | mL | L | Pa | kPa | W | kW | V | A | Ω | mol"),
        group("箭头", "↑ | ↓ | ← | → | ↔︎ | ↕︎ | ↖︎ | ↗︎ | ↘︎ | ↙︎ | ⇧ | ⇩ | ⇦ | ⇨ | ⇐ | ⇒ | ⇑ | ⇓ | ⇔ | ⇕ | ↩︎ | ↪︎ | ↶ | ↷ | ↺ | ↻ | ⟵ | ⟶ | ⟷ | ⤴︎ | ⤵︎ | ➜ | ➝ | ➞ | ➟ | ➠ | ➤ | ➢ | ➣ | ➥ | ➦ | ➧ | ➨ | ➩ | ➪ | ➫ | ➬ | ➭ | ➮ | ➯ | ➱ | ➲"),
        group("序号", "① | ② | ③ | ④ | ⑤ | ⑥ | ⑦ | ⑧ | ⑨ | ⑩ | ⑪ | ⑫ | ⑬ | ⑭ | ⑮ | ⑯ | ⑰ | ⑱ | ⑲ | ⑳ | ❶ | ❷ | ❸ | ❹ | ❺ | ❻ | ❼ | ❽ | ❾ | ❿ | Ⅰ | Ⅱ | Ⅲ | Ⅳ | Ⅴ | Ⅵ | Ⅶ | Ⅷ | Ⅸ | Ⅹ | Ⅺ | Ⅻ | ⅰ | ⅱ | ⅲ | ⅳ | ⅴ | ⅵ | ⅶ | ⅷ | ⅸ | ⅹ"),
        group("图形", "○ | ● | ◎ | ◉ | ◌ | ◍ | ◐ | ◑ | ◒ | ◓ | ◔ | ◕ | ◯ | □ | ■ | ▢ | ▣ | ▤ | ▥ | ▦ | ▧ | ▨ | ▩ | ▪︎ | ▫︎ | △ | ▲ | ▽ | ▼ | ◁ | ◀︎ | ▷ | ▶︎ | ◇ | ◆ | ◊ | ★ | ☆ | ✦ | ✧ | ✩ | ✪ | ✫ | ✬ | ✭ | ✮ | ✯ | ✰ | ♡ | ♥︎ | ♤ | ♠︎ | ♧ | ♣︎ | ♢ | ♦︎"),
        group("字母", "α | β | γ | δ | ε | ζ | η | θ | ι | κ | λ | μ | ν | ξ | ο | π | ρ | σ | τ | υ | φ | χ | ψ | ω | Α | Β | Γ | Δ | Ε | Ζ | Η | Θ | Ι | Κ | Λ | Μ | Ν | Ξ | Ο | Π | Ρ | Σ | Τ | Υ | Φ | Χ | Ψ | Ω"),
        group("上下标", "⁰ | ¹ | ² | ³ | ⁴ | ⁵ | ⁶ | ⁷ | ⁸ | ⁹ | ⁺ | ⁻ | ⁼ | ⁽ | ⁾ | ⁿ | ⁱ | ₀ | ₁ | ₂ | ₃ | ₄ | ₅ | ₆ | ₇ | ₈ | ₉ | ₊ | ₋ | ₌ | ₍ | ₎ | ₐ | ₑ | ₒ | ₓ | ₕ | ₖ | ₗ | ₘ | ₙ | ₚ | ₛ | ₜ"),
        group("其他", "© | ® | ™ | ✓ | ✔︎ | ✕ | ✖︎ | ✗ | ✘ | ☐ | ☑︎ | ☒ | ♩ | ♪ | ♫ | ♬ | ♭ | ♮ | ♯ | ⌘ | ⌥ | ⌃ | ⇧ | ⎋ | ⏎ | ⌫ | ⌦ | ␣ | ⌂ | ☎︎ | ☏ | ✉︎ | ♂︎ | ♀︎ | ⚥ | ♈︎ | ♉︎ | ♊︎ | ♋︎ | ♌︎ | ♍︎ | ♎︎ | ♏︎ | ♐︎ | ♑︎ | ♒︎ | ♓︎ | ☼ | ☽ | ☾ | ☯︎"),
    ]
    public static let kaomoji: [Group] = [
        group("开心", "(^_^) | (＾▽＾) | (≧▽≦) | (´▽`) | (o^▽^o) | (⌒▽⌒) | (´∀`) | (✧∀✧) | ヽ(・∀・)ﾉ | ＼(＾▽＾)／ | (☆▽☆) | (⌒ω⌒) | (*^ω^) | (o´∀`o) | (≧◡≦) | (*´▽`*) | (◕‿◕) | (´｡• ω •｡`) | (๑˃ᴗ˂)ﻭ | (❁´◡`❁)"),
        group("难过", "(T_T) | (╥_╥) | (´；ω；`) | (｡•́︿•̀｡) | (っ˘̩╭╮˘̩)っ | (ಥ_ಥ) | (；＿；) | (｡•́︵•̀｡) | (ノ_<。) | (μ_μ) | (╯︵╰,) | (个_个) | (ಡ‸ಡ) | (ಥ﹏ಥ) | (つω`｡) | (｡T ω T｡) | (ノωヽ) | (´-ω-`) | (◞‸◟) | (ಥωಥ)"),
        group("惊讶", "(ﾟдﾟ) | (°ロ°) | (⊙_⊙) | Σ(°△°；) | (O_O) | (・о・) | (⊙ω⊙) | (ʘᗩʘ) | (°〇°) | (゜ロ゜) | (ﾉﾟ0ﾟ)ﾉ | (⊙﹏⊙) | (＠_＠) | (°◇°;) | (☉_☉) | (；￣Д￣) | (･o･;) | (￣□￣) | (⊙△⊙) | (°□°)"),
        group("加油", "(ง •̀_•́)ง | (๑•̀ㅂ•́)و✧ | ٩(๑❛ᴗ❛๑)۶ | (•̀ᴗ•́)و | (ง'̀-'́)ง | (☞ﾟヮﾟ)☞ | (ノ´∀`)ノ | ୧(๑•̀⌄•́๑)૭ | (๑˃̵ᴗ˂̵)و | (☆ω☆) | (｀・ω・´) | ( •̀ ω •́ )✧ | (ง ͠° ͟ل͜ ͡°)ง | (ﾉ◕ヮ◕)ﾉ*:･ﾟ✧ | ᕦ(ò_óˇ)ᕤ | (๑•̀ω•́๑) | (￣^￣)ゞ | (oゝω・o) | (๑•̀ㅁ•́๑)✧ | (≧ω≦)"),
        group("问候", "(｡･ω･)ﾉﾞ | (・∀・)ノ | (＾ω＾) | ( ´ ▽ ` )ﾉ | ヾ(・ω・) | (￣▽￣)ノ | (｡•̀ᴗ-)✧ | (o´ω`o)ﾉ | (⌒‿⌒) | (＾-＾) | (￣ω￣) | (・ω<) | (´• ω •`)ﾉ | (｡･∀･)ﾉ | (^人^) | (人´∀`) | (〃＾▽＾〃) | ( ˘ω˘ ) | (o･ω･o) | ( ´ ▽ ` )"),
        group("生气", "(＃`Д´) | (╬ Ò﹏Ó) | (｀Д´) | (￣へ￣) | (눈_눈) | (¬_¬) | (ಠ_ಠ) | (￢_￢) | (；¬д¬) | (＃￣0￣) | (；￣皿￣) | (｀皿´＃) | (╬ಠ益ಠ) | (＃｀ω´) | ( •̀_•́ ) | (งಠ_ಠ)ง | (¬‿¬) | (ノಠ益ಠ)ノ | (҂ `з´ ) | (ಠ益ಠ)"),
        group("害羞", "(⁄ ⁄•⁄ω⁄•⁄ ⁄) | (〃ω〃) | (*/ω＼*) | (´,,•ω•,,`) | (｡・//ε//・｡) | (⁄ ⁄>⁄ ▽ ⁄<⁄ ⁄) | (〃▽〃) | (//ω//) | (๑´ㅂ`๑) | (´艸`) | (*/▽＼*) | (｡ﾉω＼｡) | (´ε` ) | (♡°▽°♡) | (♡˙︶˙♡) | (´｡• ᵕ •｡`) | (♥ω♥) | (´,,•∀•,,`) | (〃∀〃) | (っ˘з(˘⌣˘ )"),
        group("小动物", "(=^･ω･^=) | (=^-ω-^=) | (=｀ω´=) | (=^･ｪ･^=) | ฅ(＾・ω・＾ฅ) | (=①ω①=) | (◕ᴥ◕) | ʕ•ᴥ•ʔ | ʕ•ﻌ•ʔ | ʕ´•ᴥ•`ʔ | U・ᴥ・U | U^ｪ^U | (U・x・U) | (ᵔᴥᵔ) | (・Θ・) | (•ө•) | (･`ω´･) | ／(=･ x ･=)＼ | (ᵔ◡ᵔ) | (≚ᄌ≚)"),
    ]
    private static func group(_ name: String, _ values: String) -> Group {
        Group(name: name, items: values.components(separatedBy: " | ").map {
            let text = $0.trimmingCharacters(in: .whitespaces); return Item(text: text, name: text)
        })
    }
}
