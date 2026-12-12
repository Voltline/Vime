import Foundation

/// Related symbols a held key on the number and symbol pages offers, as the
/// system keyboard does: fractions and powers on the digits, dashes, quotes,
/// inverted marks and other currencies.
public nonisolated enum SymbolVariants {
    private static let table: [String: [String]] = [
        "0": ["°", "⁰"], "1": ["¹", "½", "⅓", "¼", "⅛"], "2": ["²", "⅔"], "3": ["³", "¾", "⅜"],
        "4": ["⁴"], "5": ["⅝"], "7": ["⅞"],
        "-": ["–", "—", "•"], "/": ["\\"], ".": ["…"], "?": ["¿"], "!": ["¡"],
        "'": ["‘", "’", "`"], "\"": ["“", "”", "„", "«", "»"],
        "$": ["¢", "₩", "₹", "₽", "₺", "₿"], "€": ["¢", "₩", "₹", "₽", "₺", "₿"],
        "£": ["¢", "₩", "₹", "₽", "₺", "₿"], "¥": ["¢", "₩", "₹", "₽", "₺", "₿"],
        "&": ["§"], "%": ["‰"], "+": ["±"], "=": ["≠", "≈"], "<": ["≤", "«"], ">": ["≥", "»"],
    ]

    public static func options(for symbol: String) -> [String] { table[symbol] ?? [] }
}
