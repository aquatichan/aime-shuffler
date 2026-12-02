import Foundation

/// Spaced repetition for missed or slow problems (SM-2 style intervals).
/// Kept deliberately small; it can be swapped for FSRS later without changing callers.
public struct ReviewState: Codable, Equatable, Sendable {
    public var ease: Double = 2.5
    public var intervalDays: Double = 0
    public var repetitions: Int = 0
    public var due: Date

    public init(due: Date) { self.due = due }
}

public enum ReviewGrade: Int, Codable, Sendable {
    case again = 0  // wrong, or revealed the solution
    case hard = 1  // right but slow / needed hints
    case good = 2  // right
    case easy = 3  // right and fast
}

public enum ReviewScheduler {
    public static func grade(correct: Bool, usedHints: Bool, seconds: Double, band: Band?) -> ReviewGrade {
        guard correct else { return .again }
        if usedHints { return .hard }
        let par: Double = switch band {
        case .a1: 6 * 60
        case .a2: 12 * 60
        case .a3, .none: 20 * 60
        }
        if seconds > par * 1.5 { return .hard }
        if seconds < par * 0.5 { return .easy }
        return .good
    }

    public static func next(_ s: ReviewState?, grade: ReviewGrade, now: Date) -> ReviewState {
        var st = s ?? ReviewState(due: now)
        switch grade {
        case .again:
            st.repetitions = 0
            st.intervalDays = 1
            st.ease = max(1.3, st.ease - 0.2)
        case .hard, .good, .easy:
            st.repetitions += 1
            let q = Double(grade.rawValue + 2)  // map to SM-2 quality 3...5
            st.ease = max(1.3, st.ease + (0.1 - (5 - q) * (0.08 + (5 - q) * 0.02)))
            switch st.repetitions {
            case 1: st.intervalDays = grade == .hard ? 2 : 4
            case 2: st.intervalDays = grade == .hard ? 5 : 10
            default: st.intervalDays = (st.intervalDays * st.ease * (grade == .hard ? 0.8 : grade == .easy ? 1.3 : 1)).rounded()
            }
        }
        st.due = now.addingTimeInterval(st.intervalDays * 86_400)
        return st
    }
}
