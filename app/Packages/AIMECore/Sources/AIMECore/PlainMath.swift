import Foundation

/// Turns competition LaTeX into readable plain Unicode text, for places that can't
/// run KaTeX: widgets, notifications, board labels. It is lossy on purpose.
public enum PlainMath {
    static let commands: [(String, String)] = [
        ("\\angle", "∠"), ("\\triangle", "△"), ("\\circ", "°"), ("\\cdot", "·"), ("\\times", "×"),
        ("\\div", "÷"), ("\\pm", "±"), ("\\mp", "∓"), ("\\leq", "≤"), ("\\geq", "≥"), ("\\le", "≤"),
        ("\\ge", "≥"), ("\\neq", "≠"), ("\\ne", "≠"), ("\\approx", "≈"), ("\\equiv", "≡"),
        ("\\parallel", "∥"), ("\\perp", "⊥"), ("\\sim", "∼"), ("\\cong", "≅"), ("\\infty", "∞"),
        ("\\in", "∈"), ("\\subseteq", "⊆"), ("\\subset", "⊂"), ("\\cup", "∪"), ("\\cap", "∩"),
        ("\\emptyset", "∅"), ("\\to", "→"), ("\\rightarrow", "→"), ("\\Rightarrow", "⇒"),
        ("\\ldots", "…"), ("\\cdots", "⋯"), ("\\dots", "…"), ("\\mid", "∣"), ("\\nmid", "∤"),
        ("\\sum", "∑"), ("\\prod", "∏"), ("\\lfloor", "⌊"), ("\\rfloor", "⌋"), ("\\lceil", "⌈"),
        ("\\rceil", "⌉"), ("\\{", "{"), ("\\}", "}"), ("\\%", "%"), ("\\$", "$"), ("\\textdollar", "$"),
        ("\\alpha", "α"), ("\\beta", "β"), ("\\gamma", "γ"), ("\\delta", "δ"), ("\\epsilon", "ε"),
        ("\\varepsilon", "ε"), ("\\theta", "θ"), ("\\lambda", "λ"), ("\\mu", "μ"), ("\\pi", "π"),
        ("\\rho", "ρ"), ("\\sigma", "σ"), ("\\tau", "τ"), ("\\phi", "φ"), ("\\varphi", "φ"),
        ("\\omega", "ω"), ("\\Omega", "Ω"), ("\\Delta", "Δ"), ("\\Gamma", "Γ"), ("\\Sigma", "Σ"),
        ("\\log", "log"), ("\\ln", "ln"), ("\\sin", "sin"), ("\\cos", "cos"), ("\\tan", "tan"),
        ("\\gcd", "gcd"), ("\\lcm", "lcm"), ("\\max", "max"), ("\\min", "min"),
        ("\\left", ""), ("\\right", ""), ("\\displaystyle", ""), ("\\quad", " "), ("\\qquad", "  "),
        ("\\,", " "), ("\\;", " "), ("\\!", ""), ("\\ ", " "), ("~", " "),
    ]

    static let superscripts: [Character: Character] = [
        "0": "⁰", "1": "¹", "2": "²", "3": "³", "4": "⁴", "5": "⁵", "6": "⁶", "7": "⁷", "8": "⁸", "9": "⁹",
        "+": "⁺", "-": "⁻", "n": "ⁿ", "i": "ⁱ", "(": "⁽", ")": "⁾", "k": "ᵏ", "x": "ˣ",
    ]
    static let subscripts: [Character: Character] = [
        "0": "₀", "1": "₁", "2": "₂", "3": "₃", "4": "₄", "5": "₅", "6": "₆", "7": "₇", "8": "₈", "9": "₉",
        "+": "₊", "-": "₋", "n": "ₙ", "i": "ᵢ", "k": "ₖ", "a": "ₐ", "x": "ₓ", "(": "₍", ")": "₎",
    ]

    public static func text(_ latex: String, maxLength: Int? = nil) -> String {
        var s = latex
        s = s.replacingOccurrences(of: #"\[asy\][\s\S]*?\[/asy\]"#, with: " [figure] ", options: [.regularExpression, .caseInsensitive])
        s = s.replacingOccurrences(of: #"\\begin\{tikzpicture\}[\s\S]*?\\end\{tikzpicture\}"#, with: " [figure] ", options: .regularExpression)
        s = s.replacingOccurrences(of: "$$", with: " ").replacingOccurrences(of: "$", with: "")
        s = s.replacingOccurrences(of: "\\[", with: " ").replacingOccurrences(of: "\\]", with: " ")
        s = s.replacingOccurrences(of: "\\(", with: "").replacingOccurrences(of: "\\)", with: "")
        s = s.replacingOccurrences(of: "\\dfrac", with: "\\frac").replacingOccurrences(of: "\\tfrac", with: "\\frac")
        // Multi-line environments (align*, cases, eqnarray, array): one line per row.
        s = s.replacingOccurrences(of: #"\\begin\{array\}\{[^{}]*(?:\{[^{}]*\}[^{}]*)*\}"#, with: "\n", options: .regularExpression)
        s = s.replacingOccurrences(of: #"\\(?:begin|end)\{[A-Za-z*]+\}"#, with: "\n", options: .regularExpression)
        s = s.replacingOccurrences(of: #"\\\\(\[[^\]]*\])?"#, with: "\n", options: .regularExpression)
        s = s.replacingOccurrences(of: "&", with: " ")
        s = s.replacingOccurrences(of: #"\\frac\s+\{"#, with: NSRegularExpression.escapedTemplate(for: "\\frac{"), options: .regularExpression)
        s = s.replacingOccurrences(of: #"\\frac\s*([A-Za-z0-9])\s*([A-Za-z0-9])"#, with: "$1⁄$2", options: .regularExpression)
        s = s.replacingOccurrences(of: #"\}\s+\{"#, with: "}{", options: .regularExpression)

        // Symbols first, so a structure like \overline{CD} can't glue onto a preceding name.
        s = s.replacingOccurrences(of: #"\^\s*\{?\s*\\circ\s*\}?"#, with: "°", options: .regularExpression)
        for (k, v) in commands.sorted(by: { $0.0.count > $1.0.count }) {
            if k.last!.isLetter {
                // Whole command name only (\in must not eat \infty). A following space is dropped
                // only before a letter, where LaTeX needs it to end the name ("\angle ABC").
                let pattern = NSRegularExpression.escapedPattern(for: k) + "(?![A-Za-z])(?: (?=[A-Za-z]))?"
                s = s.replacingOccurrences(of: pattern, with: NSRegularExpression.escapedTemplate(for: v), options: .regularExpression)
            } else {
                s = s.replacingOccurrences(of: k, with: v)
            }
        }

        // Structures with arguments, innermost first (repeat for nesting).
        for _ in 0..<4 {
            s = s.replacingOccurrences(of: #"\\frac\{([^{}]*)\}\{([^{}]*)\}"#, with: "$1⁄$2", options: .regularExpression)
            s = s.replacingOccurrences(of: #"\\binom\{([^{}]*)\}\{([^{}]*)\}"#, with: "C($1,$2)", options: .regularExpression)
            s = s.replacingOccurrences(of: #"\\sqrt\[([^\]]*)\]\{([^{}]*)\}"#, with: "$1√($2)", options: .regularExpression)
            s = s.replacingOccurrences(of: #"\\sqrt\{([^{}]*)\}"#, with: "√($1)", options: .regularExpression)
            s = s.replacingOccurrences(of: #"\\pmod\{([^{}]*)\}"#, with: " (mod $1)", options: .regularExpression)
            s = s.replacingOccurrences(of: #"\\(?:text|textbf|textit|mathrm|mathbf|mathit|operatorname|overline|overrightarrow|widehat|hat|mbox|boxed)\{([^{}]*)\}"#,
                                       with: "$1", options: .regularExpression)
        }
        s = s.replacingOccurrences(of: #"\\sqrt\s*(\d+|[A-Za-z])"#, with: "√$1", options: .regularExpression)
        s = s.replacingOccurrences(of: "\\mod", with: "mod")
        s = scripts(s, marker: "^", map: superscripts, fallback: "^")
        s = scripts(s, marker: "_", map: subscripts, fallback: "_")
        s = s.replacingOccurrences(of: #"\\[A-Za-z]+"#, with: "", options: .regularExpression)  // unknown commands
        s = s.replacingOccurrences(of: "{", with: "").replacingOccurrences(of: "}", with: "")
        s = s.replacingOccurrences(of: #"[ \t]+"#, with: " ", options: .regularExpression)
        s = s.replacingOccurrences(of: #"\s*\n\s*"#, with: "\n", options: .regularExpression)
        s = s.replacingOccurrences(of: " ,", with: ",").replacingOccurrences(of: " .", with: ".")
        s = s.trimmingCharacters(in: .whitespacesAndNewlines)
        if let n = maxLength, s.count > n {
            s = String(s.prefix(n - 1)).trimmingCharacters(in: .whitespaces) + "…"
        }
        return s
    }

    /// x^{12} -> x¹², a_n -> aₙ. Falls back to ^(...) when a character has no script form.
    static func scripts(_ s: String, marker: Character, map: [Character: Character], fallback: String) -> String {
        var out = ""
        var i = s.startIndex
        while i < s.endIndex {
            let ch = s[i]
            guard ch == marker else { out.append(ch); i = s.index(after: i); continue }
            var j = s.index(after: i)
            var body = ""
            if j < s.endIndex, s[j] == "{" {
                var depth = 0
                var k = j
                while k < s.endIndex {
                    if s[k] == "{" { depth += 1 } else if s[k] == "}" { depth -= 1; if depth == 0 { break } }
                    k = s.index(after: k)
                }
                body = String(s[s.index(after: j)..<min(k, s.endIndex)])
                j = k < s.endIndex ? s.index(after: k) : k
            } else if j < s.endIndex {
                body = String(s[j]); j = s.index(after: j)
            }
            if !body.isEmpty, body.allSatisfy({ map[$0] != nil }) {
                out += String(body.map { map[$0]! })
            } else {
                out += fallback + (body.count > 1 ? "(\(body))" : body)
            }
            i = j
        }
        return out
    }
}
