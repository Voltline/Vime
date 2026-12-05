/// 五笔字型 86 key names (键名), the first root of each letter key's zone:
/// shown on the keys of the 五笔 layout, with the letter in a corner.
///
/// Every key holds several roots (G: 王 一 五 戋 …); the key name is the
/// one 五笔 teaching uses for the key. Z has none: it starts the pinyin
/// lookup, so the key shows its letter.
nonisolated enum WubiRoots {
    static let mapping: [Character: String] = [
        "g": "王", "f": "土", "d": "大", "s": "木", "a": "工",
        "h": "目", "j": "日", "k": "口", "l": "田", "m": "山",
        "t": "禾", "r": "白", "e": "月", "w": "人", "q": "金",
        "y": "言", "u": "立", "i": "水", "o": "火", "p": "之",
        "n": "已", "b": "子", "v": "女", "c": "又", "x": "纟",
    ]
}
