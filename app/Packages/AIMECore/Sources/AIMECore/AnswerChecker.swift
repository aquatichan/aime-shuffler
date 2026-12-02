import Foundation

public enum AnswerVerdict: Equatable, Sendable {
    case correct
    case incorrect
    /// The local checker can't decide (symbolic answer it can't evaluate). The UI
    /// offers "Ask AI to judge", and the result is stored as AI-judged.
    case undetermined
}

public enum AnswerChecker {
    public static func check(_ given: String, against problem: Problem) -> AnswerVerdict {
        guard let official = problem.answer, !official.isEmpty else { return .undetermined }
        let g = given.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !g.isEmpty else { return .incorrect }

        if problem.answerFormat == .choice {
            let letter = g.uppercased().trimmingCharacters(in: CharacterSet(charactersIn: "() "))
            if letter.count == 1, "ABCDE".contains(letter) {
                return letter == official.uppercased() ? .correct : .incorrect
            }
            // Typed the value instead of the letter: compare with that choice's value.
            guard let value = problem.choices[official.uppercased()] else { return .undetermined }
            return compare(g, value)
        }
        // Some official answers accept alternatives: "080 or 081".
        let verdicts = official.components(separatedBy: " or ").map { compare(g, $0) }
        if verdicts.contains(.correct) { return .correct }
        return verdicts.allSatisfy { $0 == .incorrect } ? .incorrect : .undetermined
    }

    /// Compare two answers written as plain text or LaTeX.
    public static func compare(_ a: String, _ b: String) -> AnswerVerdict {
        let na = normalize(a), nb = normalize(b)
        if na == nb { return .correct }
        if let x = LatexNumber.evaluate(na), let y = LatexNumber.evaluate(nb) {
            let tol = 1e-9 * max(1, abs(x), abs(y))
            return abs(x - y) <= tol ? .correct : .incorrect
        }
        return .undetermined
    }

    static func normalize(_ s: String) -> String {
        var t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        t = t.replacingOccurrences(of: "$", with: "")
        for (from, to) in [
            ("\\dfrac", "\\frac"), ("\\tfrac", "\\frac"), ("\\left", ""), ("\\right", ""),
            ("\\,", ""), ("\\!", ""), ("\\ ", ""), ("\\cdot", "*"), ("\\times", "*"),
            ("\\boxed", ""), ("\u{2212}", "-"), ("\u{00B7}", "*"), ("\u{221A}", "\\sqrt"), ("\u{03C0}", "\\pi"),
        ] {
            t = t.replacingOccurrences(of: from, with: to)
        }
        t = t.replacingOccurrences(of: " ", with: "")
        // 007 -> 7
        if t.allSatisfy(\.isNumber), let n = Int(t) { return String(n) }
        return t
    }
}

/// Evaluates the numeric LaTeX that shows up in short answers:
/// integers, decimals, + - * / ^, parentheses/braces, \frac{a}{b}, \sqrt{x}, \sqrt[n]{x}, \pi, e,
/// and implicit multiplication (2\sqrt{3}, 3\pi). Returns nil for anything else.
public enum LatexNumber {
    public static func evaluate(_ s: String) -> Double? {
        var p = Parser(Array(s))
        guard let v = p.expression(), p.atEnd, v.isFinite else { return nil }
        return v
    }

    struct Parser {
        let c: [Character]
        var i = 0
        init(_ c: [Character]) { self.c = c }

        var atEnd: Bool { i >= c.count }
        func peek(_ k: Int = 0) -> Character? { i + k < c.count ? c[i + k] : nil }

        mutating func skipSpace() { while let ch = peek(), ch == " " { i += 1 } }

        mutating func expression() -> Double? {
            guard var v = term() else { return nil }
            while let ch = peek(), ch == "+" || ch == "-" {
                i += 1
                guard let r = term() else { return nil }
                v = ch == "+" ? v + r : v - r
            }
            return v
        }

        mutating func term() -> Double? {
            guard var v = power() else { return nil }
            while true {
                if let ch = peek(), ch == "*" || ch == "/" {
                    i += 1
                    guard let r = power() else { return nil }
                    v = ch == "*" ? v * r : v / r
                } else if startsFactor() {
                    guard let r = power() else { return nil }  // implicit multiplication
                    v *= r
                } else {
                    return v
                }
            }
        }

        func startsFactor() -> Bool {
            guard let ch = peek() else { return false }
            return ch.isNumber || ch == "(" || ch == "{" || ch == "\\" || ch == "e"
        }

        mutating func power() -> Double? {
            guard let base = unary() else { return nil }
            if peek() == "^" {
                i += 1
                guard let ex = unary() else { return nil }
                return pow(base, ex)
            }
            return base
        }

        mutating func unary() -> Double? {
            if peek() == "-" { i += 1; return unary().map { -$0 } }
            if peek() == "+" { i += 1; return unary() }
            return atom()
        }

        mutating func group(open: Character, close: Character) -> Double? {
            guard peek() == open else { return nil }
            i += 1
            guard let v = expression(), peek() == close else { return nil }
            i += 1
            return v
        }

        mutating func command() -> String {
            var name = ""
            while let ch = peek(), ch.isLetter { name.append(ch); i += 1 }
            return name
        }

        mutating func atom() -> Double? {
            guard let ch = peek() else { return nil }
            if ch == "(" { return group(open: "(", close: ")") }
            if ch == "{" { return group(open: "{", close: "}") }
            if ch == "e" { i += 1; return M_E }
            if ch.isNumber || ch == "." {
                var s = ""
                while let d = peek(), d.isNumber || d == "." { s.append(d); i += 1 }
                // A single digit after ^ without braces: handled by caller since we read greedily.
                return Double(s)
            }
            if ch == "\\" {
                i += 1
                switch command() {
                case "frac":
                    guard let a = group(open: "{", close: "}"), let b = group(open: "{", close: "}") else { return nil }
                    return a / b
                case "sqrt":
                    var n = 2.0
                    if peek() == "[" {
                        guard let k = group(open: "[", close: "]") else { return nil }
                        n = k
                    }
                    let x: Double?
                    if peek() == "{" { x = group(open: "{", close: "}") } else { x = atom() }
                    guard let v = x, v >= 0 else { return nil }
                    return n == 2 ? v.squareRoot() : pow(v, 1 / n)
                case "pi":
                    return Double.pi
                default:
                    return nil
                }
            }
            return nil
        }
    }
}
