import Foundation

/// A bounded decimal parser; never evaluates code or uses NSExpression/KVC.
public nonisolated struct KeyboardCalculation: Equatable, Sendable {
    static let maximumCharacters = 128
    /// Default full-keyboard number strip symbols (CJK full-width punctuation).
    static let symbols = ["+", "−", "×", "÷", "%", "=", "@", "¥", "€", "$", "…", "〜", "#", "（", "）", "「", "」", "[", "]"]

    /// Top-strip shortcut symbols for the number page, tailored to layout (nine-key pad
    /// vs full keyboard) and active language (full-width punctuation for Chinese/Japanese,
    /// half-width for English; `「」「」` placed within the visible range on Japanese nine-key).
    public static func symbols(nineKey: Bool, language: KeyboardInputLanguage) -> [String] {
        if nineKey {
            switch language {
            case .chinese:
                return ["。", "？", "！", "…", "-", "&", ".", "%", "：", "=", "@", "¥", "€", "$", "〜", "#", "（", "）", "「", "」", "[", "]"]
            case .japanese:
                return ["。", "？", "！", "…", "「", "」", "-", "：", "%", "&", ".", "=", "@", "¥", "€", "$", "〜", "#", "（", "）", "[", "]"]
            case .korean, .english:
                return [".", "?", "!", "…", "-", "&", ",", "%", ":", "=", "@", "¥", "€", "$", "~", "#", "(", ")", "[", "]"]
            }
        }
        switch language {
        case .chinese, .japanese:
            return symbols
        case .korean, .english:
            return ["+", "−", "×", "÷", "%", "=", "@", "¥", "€", "$", "…", "~", "#", "(", ")", "[", "]"]
        }
    }
    public let expression: String
    public let result: String
    public var equation: String { expression.hasSuffix("=") || expression.hasSuffix("＝") ? expression + result : expression + "=" + result }

    /// Take the complete arithmetic run before the caret, never a valid tail
    /// carved out of a malformed/overlong expression or an existing equation.
    public static func trailing(in text: String) -> Self? {
        let tail = String(text.suffix(maximumCharacters + 1))
        let run = String(tail.reversed().prefix { isExpressionCharacter($0) }.reversed())
        let expression = run.trimmingCharacters(in: .whitespaces)
        guard !expression.isEmpty, run.count <= maximumCharacters,
              text.last?.isWhitespace != true else { return nil }
        let preceding = text.dropLast(run.count).last
        guard run.first?.isWhitespace == true || preceding?.isASCII != true || preceding?.isLetter != true else { return nil }
        return evaluate(expression)
    }

    static func evaluate(_ expression: String) -> Self? {
        guard expression.count <= maximumCharacters else { return nil }
        var normalized = ""
        for character in expression {
            switch character {
            case "０"..."９":
                guard let digit = character.wholeNumberValue else { return nil }
                normalized += String(digit)
            case "＋": normalized += "+"
            case "−", "－": normalized += "-"
            case "×", "＊": normalized += "*"
            case "÷", "／": normalized += "/"
            case "（": normalized += "("
            case "）": normalized += ")"
            case "．": normalized += "."
            case "％": normalized += "%"
            case "＝": normalized += "="
            default: normalized.append(character)
            }
        }
        if normalized.hasSuffix("=") { normalized.removeLast() }
        guard !looksLikeDateOrPhone(normalized) else { return nil }
        var parser = Parser(characters: Array(normalized))
        guard let value = parser.sum(depth: 0), parser.atEnd, parser.operations > 0 else { return nil }
        let result = NSDecimalNumber(decimal: rounded(value)).stringValue
        guard result != "NaN", result.count <= 80 else { return nil }
        return Self(expression: expression, result: result)
    }

    /// 2026-12-6, 6/12/2026, 138-1234-5678: three digit groups joined by one
    /// kind of dash or slash, shaped like a date or a phone number.
    static func looksLikeDateOrPhone(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        for separator: Character in ["-", "/"] {
            let groups = trimmed.split(separator: separator, omittingEmptySubsequences: false)
            guard groups.count == 3, groups.allSatisfy({ !$0.isEmpty && $0.allSatisfy { $0.isASCII && $0.isNumber } }) else { continue }
            let lengths = groups.map(\.count)
            let short = { (n: Int) in n == 1 || n == 2 }
            if lengths[0] == 4, short(lengths[1]), short(lengths[2]) { return true }
            if short(lengths[0]), short(lengths[1]), lengths[2] == 4 { return true }
            if separator == "-", lengths.reduce(0, +) >= 10 { return true }
        }
        return false
    }

    /// At most 10 significant digits after the point: 10÷3 → 3.333333333.
    /// Whole numbers keep every digit.
    static func rounded(_ value: Decimal) -> Decimal {
        let digits = NSDecimalNumber(decimal: value).stringValue.filter(\.isNumber)
        guard value != 0, value.exponent < 0 else { return value }
        let magnitude = abs(value)
        let wholeDigits = magnitude >= 1 ? NSDecimalNumber(decimal: magnitude).stringValue.prefix { $0 != "." }.count : 0
        var scale = max(0, 10 - wholeDigits)
        if wholeDigits == 0 {
            // 0.000123…: the zeros after the point are not significant.
            let fraction = NSDecimalNumber(decimal: magnitude).stringValue.drop { $0 != "." }.dropFirst()
            scale = fraction.prefix { $0 == "0" }.count + 10
        }
        guard digits.count > 10 else { return value }
        var input = value, result = Decimal()
        NSDecimalRound(&result, &input, scale, .plain)
        return result
    }

    private static func isExpressionCharacter(_ c: Character) -> Bool {
        "0123456789０１２３４５６７８９+-−－＋*/×÷＊／().（）．%％=＝ \t".contains(c)
    }

    private struct Parser {
        let characters: [Character]
        var index = 0
        var operations = 0
        mutating func skipSpaces() { while index < characters.count, characters[index] == " " || characters[index] == "\t" { index += 1 } }
        var atEnd: Bool {
            mutating get { skipSpaces(); return index == characters.count }
        }
        mutating func take(_ c: Character) -> Bool {
            skipSpaces()
            guard index < characters.count, characters[index] == c else { return false }
            index += 1; return true
        }
        mutating func sum(depth: Int) -> Decimal? {
            guard var value = product(depth: depth) else { return nil }
            while true {
                let operation: Character
                if take("+") { operation = "+" }
                else if take("-") { operation = "-" }
                else { return value }
                guard let rhs = product(depth: depth), let next = calculate(value, rhs, operation) else { return nil }
                value = next
            }
        }
        mutating func product(depth: Int) -> Decimal? {
            guard var value = unary(depth: depth) else { return nil }
            while true {
                let operation: Character
                if take("*") { operation = "*" }
                else if take("/") { operation = "/" }
                else { return value }
                guard let rhs = unary(depth: depth), let next = calculate(value, rhs, operation) else { return nil }
                value = next
            }
        }
        mutating func unary(depth: Int) -> Decimal? {
            guard depth <= 16 else { return nil }
            if take("+") { return unary(depth: depth + 1) }
            if take("-") { return unary(depth: depth + 1).map { -$0 } }
            var value: Decimal
            if take("(") {
                guard let inner = sum(depth: depth + 1), take(")") else { return nil }
                value = inner
            } else {
                skipSpaces()
                let start = index
                var digits = 0, dots = 0
                while index < characters.count {
                    let c = characters[index]
                    if c.isASCII && c.isNumber { digits += 1 }
                    else if c == "." { dots += 1 }
                    else { break }
                    index += 1
                }
                let literal = characters[start..<index]
                // 03, 0013: a date or phone number written with dashes/slashes, not arithmetic.
                let leadingZero = literal.first == "0" && literal.dropFirst().first?.isNumber == true
                guard digits > 0, digits <= 28, dots <= 1, !leadingZero,
                      let number = Decimal(string: String(literal), locale: Locale(identifier: "en_US_POSIX")) else { return nil }
                value = number
            }
            if take("%") {
                guard let percent = calculate(value, 100, "/") else { return nil }
                value = percent
            }
            return value
        }
        mutating func calculate(_ lhs: Decimal, _ rhs: Decimal, _ operation: Character) -> Decimal? {
            var a = lhs, b = rhs, result = Decimal()
            let error: Decimal.CalculationError
            switch operation {
            case "+": error = NSDecimalAdd(&result, &a, &b, .plain)
            case "-": error = NSDecimalSubtract(&result, &a, &b, .plain)
            case "*": error = NSDecimalMultiply(&result, &a, &b, .plain)
            default:
                guard b != 0 else { return nil }
                error = NSDecimalDivide(&result, &a, &b, .plain)
            }
            guard error == .noError || error == .lossOfPrecision else { return nil }
            operations += 1
            return result
        }
    }
}

/// Carries the entire host/mark snapshot so a held result cannot delete text
/// after a field change, selection change or new input.
public nonisolated struct KeyboardTextReplacement: Equatable, Sendable {

    public init(anchor: KeyboardLearningContext, markedText: String?, committedSuffix: String, text: String, kind: Kind = .calculation) {
        self.anchor = anchor
        self.markedText = markedText
        self.committedSuffix = committedSuffix
        self.text = text
        self.kind = kind
    }

    public let anchor: KeyboardLearningContext
    public let markedText: String?
    public let committedSuffix: String
    public let text: String
    /// What the replacement is, for VoiceOver: a calculation result or a word.
    public enum Kind: Equatable, Sendable { case calculation, word }
    public var kind = Kind.calculation
}
