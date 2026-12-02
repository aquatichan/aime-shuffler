import Foundation
import Testing
@testable import AIMECore

@Suite struct MockExamTests {
    func pool() -> [MockCandidate] {
        var out: [MockCandidate] = []
        let topics = ["Algebra", "Geometry", "Combinatorics", "Number Theory"]
        for (bi, band) in Band.allCases.enumerated() {
            for k in 0..<12 {
                out.append(MockCandidate(id: "\(band.rawValue)-\(k)", band: band,
                                         difficulty: 3 + Double(bi) + Double(k) / 12, topics: [topics[k % 4]]))
            }
        }
        return out
    }

    @Test func curveAndOrder() throws {
        var rng = SplitMix64(seed: 7)
        let p = pool()
        let ids = try MockExam.generate(from: p, using: &rng)
        #expect(ids.count == 15 && Set(ids).count == 15)
        let byID = Dictionary(uniqueKeysWithValues: p.map { ($0.id, $0) })
        let bands = ids.map { byID[$0]!.band }
        #expect(bands == Array(repeating: .a1, count: 5) + Array(repeating: .a2, count: 5) + Array(repeating: .a3, count: 5))
        for chunk in [ids[0..<5], ids[5..<10], ids[10..<15]] {
            let d = chunk.map { byID[$0]!.difficulty }
            #expect(d == d.sorted())
            // 4 topics in the pool: the first four picks of a band cover all of them.
            #expect(Set(chunk.map { byID[$0]!.topics[0] }).count == 4)
        }
    }

    @Test func notEnoughProblems() {
        var rng = SplitMix64(seed: 1)
        let few = pool().filter { $0.band != .a3 || $0.id.hasSuffix("-0") }
        #expect(throws: MockExam.GenerateError.notEnough(band: .a3, have: 1, need: 5)) {
            try MockExam.generate(from: few, using: &rng)
        }
    }

    @Test func scoring() {
        let probs = (1...3).map {
            Problem(id: "p\($0)", source: "aops", contest: "AIME", year: 2020, number: $0, statement: "",
                    answer: String(format: "%03d", $0 * 10), answerFormat: .integer0to999)
        }
        let r = MockExam.score(answers: ["10", "", "031"], problems: probs)
        #expect(r.correct == [true, false, false] && r.score == 1)
        #expect(MockExam.sanitize("0a7x12") == "071")
        #expect(MockExam.clock(3 * 3600) == "3:00:00")
        #expect(MockExam.clock(65) == "1:05")
    }
}

@Suite struct PlainMathTests {
    @Test func commonForms() {
        #expect(PlainMath.text("Find $x^2+y^{10}$ if $a_n = \\frac{m}{n}$.") == "Find x²+y¹⁰ if aₙ = m⁄n.")
        #expect(PlainMath.text("$\\sqrt{50}$ and $\\sqrt[3]{x}$") == "√(50) and 3√(x)")
        #expect(PlainMath.text("$\\angle ABC = 90^\\circ$") == "∠ABC = 90°")
        #expect(PlainMath.text("$\\overline{AB}\\parallel\\overline{CD}$") == "AB∥CD")
        #expect(PlainMath.text("$n \\equiv 3 \\pmod{7}$") == "n ≡ 3 (mod 7)")
        #expect(PlainMath.text("$\\binom{10}{3}$, $\\leq$, $\\le$") == "C(10,3), ≤, ≤")
        #expect(PlainMath.text("$2^{xy}$") == "2^(xy)")
        #expect(PlainMath.text("Costs $\\text{\\textdollar}5$") == "Costs $5")
    }

    @Test func figuresAndTruncation() {
        let s = PlainMath.text("Shown below. [asy]draw((0,0)--(1,1));[/asy] Find $n$.", maxLength: 22)
        #expect(s == "Shown below. [figure]…")
        #expect(!PlainMath.text("a \\unknowncmd b").contains("\\"))
    }
}

@Suite struct DailyTests {
    let cal: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }()

    func date(_ s: String) -> Date {
        let f = DateFormatter()
        f.calendar = cal; f.timeZone = cal.timeZone; f.dateFormat = "yyyy-MM-dd"
        return f.date(from: s)!
    }

    @Test func deterministicAndOrderIndependent() {
        let ids = (0..<500).map { "id\($0)" }
        let d = date("2026-12-02")
        let a = DailyProblem.pick(date: d, from: ids, calendar: cal)
        #expect(a == DailyProblem.pick(date: d, from: ids.reversed(), calendar: cal))
        #expect(a != DailyProblem.pick(date: date("2026-12-03"), from: ids, calendar: cal))
        #expect(DailyProblem.dayKey(d, calendar: cal) == "2026-12-02")
    }

    @Test func weeklyBands() {
        #expect(DailyProblem.band(for: date("2026-11-30"), calendar: cal) == .a1)  // Monday
        #expect(DailyProblem.band(for: date("2026-12-04"), calendar: cal) == .a3)  // Friday
        #expect(DailyProblem.band(for: date("2026-12-06"), calendar: cal) == .a2)  // Sunday
    }

    @Test func streaks() {
        let today = date("2026-12-02")
        #expect(DailySnapshot.streak(solvedDays: ["2026-12-02", "2026-12-01", "2026-11-30"], today: today, calendar: cal) == 3)
        #expect(DailySnapshot.streak(solvedDays: ["2026-12-01", "2026-11-30"], today: today, calendar: cal) == 2)
        #expect(DailySnapshot.streak(solvedDays: ["2026-11-29"], today: today, calendar: cal) == 0)
        #expect(DailySnapshot.deepLink(problemID: "aime-2019-I-07").absoluteString == "aimeshuffler://problem/aime-2019-I-07")
    }
}
