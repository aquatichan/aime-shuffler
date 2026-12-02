import Foundation

/// Shuffler filter, turned into SQL for problems.sqlite. User-history filters
/// (unseen, missed) are passed in as id sets because attempts live in the user store.
public struct ProblemFilter: Codable, Equatable, Sendable {
    public var sources: Set<String> = []  // empty = all
    public var bands: Set<Band> = []
    public var topics: Set<String> = []
    public var yearRange: ClosedRange<Int>? = nil
    public var aimeFormatOnly = false
    public var includeAHSME = true
    public var includeNeedsReview = false

    public init() {}

    public struct SQL: Equatable {
        public var whereClause: String
        public var arguments: [SQLArgument]
    }

    public enum SQLArgument: Equatable, Sendable {
        case text(String)
        case int(Int)
    }

    /// `excluding`: ids to leave out (e.g. already-seen when "unseen only" is on).
    /// `restrictTo`: ids to choose from (e.g. "previously missed").
    public func sql(excluding: Set<String> = [], restrictTo: Set<String>? = nil) -> SQL {
        var parts: [String] = []
        var args: [SQLArgument] = []

        func inList(_ column: String, _ values: [String]) {
            parts.append("\(column) IN (\(Array(repeating: "?", count: values.count).joined(separator: ",")))")
            args += values.map { .text($0) }
        }

        if !sources.isEmpty { inList("source", sources.sorted()) }
        if !bands.isEmpty { inList("band", bands.map(\.rawValue).sorted()) }
        if let r = yearRange {
            parts.append("year BETWEEN ? AND ?")
            args += [.int(r.lowerBound), .int(r.upperBound)]
        }
        if aimeFormatOnly {
            parts.append("(answer_format = 'integer_0_999' OR answer_format = 'choice')")
        }
        if !includeAHSME { parts.append("contest <> 'AHSME'") }
        if !includeNeedsReview {
            parts.append("flags NOT LIKE '%needs_review%' AND flags NOT LIKE '%answer_mismatch%'")
        }
        if !topics.isEmpty {
            let ors = topics.sorted().map { _ in "topics LIKE ?" }.joined(separator: " OR ")
            parts.append("(\(ors))")
            args += topics.sorted().map { .text("%\"\($0)\"%") }
        }
        if !excluding.isEmpty {
            parts.append("id NOT IN (\(Array(repeating: "?", count: excluding.count).joined(separator: ",")))")
            args += excluding.sorted().map { .text($0) }
        }
        if let only = restrictTo {
            if only.isEmpty {
                parts.append("0")
            } else {
                inList("id", only.sorted())
            }
        }
        return SQL(whereClause: parts.isEmpty ? "1" : parts.joined(separator: " AND "), arguments: args)
    }
}

/// Picks a problem id with weights (weak topics and due reviews count more).
public struct WeightedPicker {
    public init() {}

    public func pick<G: RandomNumberGenerator>(_ weights: [(id: String, weight: Double)], using rng: inout G) -> String? {
        let total = weights.reduce(0) { $0 + max($1.weight, 0) }
        guard total > 0 else { return weights.randomElement(using: &rng)?.id }
        var r = Double.random(in: 0..<total, using: &rng)
        for w in weights where w.weight > 0 {
            r -= w.weight
            if r < 0 { return w.id }
        }
        return weights.last?.id
    }

    /// Weight for one candidate: base 1, x3 if a review is due, up to x2 for topics with low accuracy.
    public static func weight(reviewDue: Bool, topicAccuracy: Double?) -> Double {
        var w = 1.0
        if reviewDue { w *= 3 }
        if let acc = topicAccuracy { w *= 1 + (1 - min(max(acc, 0), 1)) }
        return w
    }
}
