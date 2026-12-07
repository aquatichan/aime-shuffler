import AIMECore
import Foundation
import GRDB

/// Read-only access to problems.sqlite (built by the pipeline).
///
/// Lookup order: an imported bank in Application Support, then the copy bundled
/// in Resources/Bank/problems.sqlite.
final class ProblemStore: @unchecked Sendable {
    let dbQueue: DatabaseQueue
    let assetsDirectory: URL
    let version: String
    let counts: [String: Any]

    static var importedDirectory: URL {
        URL.applicationSupportDirectory.appending(path: "Bank", directoryHint: .isDirectory)
    }

    /// The newest bank available: one imported in the app, or the one built into the app.
    /// (Versions are build timestamps like "20261203-0912", so they sort as text.)
    static func open() throws -> ProblemStore {
        var candidates: [ProblemStore] = []
        let imported = importedDirectory.appending(path: "problems.sqlite")
        if FileManager.default.fileExists(atPath: imported.path),
           let s = try? ProblemStore(url: imported, assets: importedDirectory.appending(path: "assets")) {
            candidates.append(s)
        }
        if let bundled = Bundle.main.url(forResource: "problems", withExtension: "sqlite", subdirectory: "Bank")
            ?? Bundle.main.url(forResource: "problems", withExtension: "sqlite", subdirectory: "Resources/Bank")
            ?? Bundle.main.url(forResource: "problems", withExtension: "sqlite"),
           let s = try? ProblemStore(url: bundled, assets: bundled.deletingLastPathComponent().appending(path: "assets")) {
            candidates.append(s)
        }
        guard let newest = candidates.max(by: { $0.version < $1.version }) else { throw StoreError.noBank }
        return newest
    }

    /// Copy a bank chosen in the file importer (plus its sibling assets/ folder, if present).
    static func importBank(from url: URL) throws {
        let fm = FileManager.default
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        // Validate before replacing.
        _ = try ProblemStore(url: url, assets: url.deletingLastPathComponent())
        try fm.createDirectory(at: importedDirectory, withIntermediateDirectories: true)
        let dest = importedDirectory.appending(path: "problems.sqlite")
        try? fm.removeItem(at: dest)
        try fm.copyItem(at: url, to: dest)
        let assets = url.deletingLastPathComponent().appending(path: "assets")
        if fm.fileExists(atPath: assets.path) {
            let destAssets = importedDirectory.appending(path: "assets")
            try? fm.removeItem(at: destAssets)
            try fm.copyItem(at: assets, to: destAssets)
        }
    }

    enum StoreError: LocalizedError {
        case noBank, badSchema(String)
        var errorDescription: String? {
            switch self {
            case .noBank: "No problem bank found. Build one with the pipeline and import problems.sqlite."
            case .badSchema(let m): "This file isn't an AIME Shuffler bank: \(m)"
            }
        }
    }

    init(url: URL, assets: URL) throws {
        var config = Configuration()
        config.readonly = true
        dbQueue = try DatabaseQueue(path: url.path, configuration: config)
        assetsDirectory = assets
        let meta: [String: String] = try dbQueue.read { db in
            guard try db.tableExists("problem"), try db.tableExists("meta") else { throw StoreError.badSchema("missing tables") }
            return try Dictionary(uniqueKeysWithValues: Row.fetchAll(db, sql: "SELECT key, value FROM meta").map {
                ($0["key"] as String, $0["value"] as String)
            })
        }
        version = meta["version"] ?? "?"
        counts = (try? JSONSerialization.jsonObject(with: Data((meta["counts"] ?? "{}").utf8)) as? [String: Any]) ?? [:]
    }

    // MARK: queries

    private static func arguments(_ sql: ProblemFilter.SQL) -> StatementArguments {
        StatementArguments(sql.arguments.map { a -> (any DatabaseValueConvertible)? in
            switch a {
            case .text(let s): return s
            case .int(let i): return i
            }
        })
    }

    func count(_ filter: ProblemFilter, excluding: Set<String> = [], restrictTo: Set<String>? = nil) throws -> Int {
        let sql = filter.sql(excluding: excluding, restrictTo: restrictTo)
        return try dbQueue.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM problem WHERE \(sql.whereClause)", arguments: Self.arguments(sql)) ?? 0
        }
    }

    /// Uniform random pick: a random offset into the filtered set ordered by the precomputed `rand` column.
    func randomProblem(_ filter: ProblemFilter, excluding: Set<String> = [], restrictTo: Set<String>? = nil) throws -> Problem? {
        let n = try count(filter, excluding: excluding, restrictTo: restrictTo)
        guard n > 0 else { return nil }
        let sql = filter.sql(excluding: excluding, restrictTo: restrictTo)
        var args = Self.arguments(sql)
        args += [Int.random(in: 0..<n)]
        return try dbQueue.read { db in
            try Row.fetchOne(db, sql: "SELECT * FROM problem WHERE \(sql.whereClause) ORDER BY rand LIMIT 1 OFFSET ?", arguments: args)
                .map(Self.problem(from:))
        }
    }

    func candidates(_ filter: ProblemFilter, excluding: Set<String> = [], limit: Int = 400) throws -> [(id: String, topics: [String])] {
        let sql = filter.sql(excluding: excluding)
        var args = Self.arguments(sql)
        args += [limit]
        return try dbQueue.read { db in
            try Row.fetchAll(db, sql: "SELECT id, topics FROM problem WHERE \(sql.whereClause) ORDER BY random() LIMIT ?", arguments: args)
                .map { row in (id: row["id"] as String, topics: Self.decodeArray(row["topics"] as String?)) }
        }
    }

    func problem(id: String) throws -> Problem? {
        try dbQueue.read { db in
            try Row.fetchOne(db, sql: "SELECT * FROM problem WHERE id = ?", arguments: [id]).map(Self.problem(from:))
        }
    }

    func problems(ids: [String]) throws -> [Problem] {
        guard !ids.isEmpty else { return [] }
        let marks = Array(repeating: "?", count: ids.count).joined(separator: ",")
        return try dbQueue.read { db in
            try Row.fetchAll(db, sql: "SELECT * FROM problem WHERE id IN (\(marks))", arguments: StatementArguments(ids))
                .map(Self.problem(from:))
        }
    }

    /// Every problem, for the "All problems" list (about 1,300 rows; fine to load at once).
    func allProblems() throws -> [Problem] {
        try dbQueue.read { db in
            try Row.fetchAll(db, sql: "SELECT * FROM problem ORDER BY contest, year, season, number").map(Self.problem(from:))
        }
    }

    func solutions(problemID: String) throws -> [ProblemSolution] {
        try dbQueue.read { db in
            try Row.fetchAll(db, sql: "SELECT * FROM solution WHERE problem_id = ? ORDER BY idx", arguments: [problemID]).map {
                ProblemSolution(problemID: $0["problem_id"], idx: $0["idx"], body: $0["body"], author: $0["author"], sourceURL: $0["source_url"])
            }
        }
    }

    func search(_ query: String, band: Band? = nil, limit: Int = 10) throws -> [Problem] {
        let q = query.split(whereSeparator: \.isWhitespace)
            .map { "\"" + $0.replacingOccurrences(of: "\"", with: "") + "\"" }
            .joined(separator: " OR ")
        guard !q.isEmpty else { return [] }
        var sql = """
        SELECT problem.* FROM problem_fts JOIN problem ON problem.id = problem_fts.id
        WHERE problem_fts MATCH ?
        """
        var args: [(any DatabaseValueConvertible)?] = [q]
        if let band { sql += " AND problem.band = ?"; args.append(band.rawValue) }
        sql += " ORDER BY bm25(problem_fts) LIMIT ?"
        args.append(limit)
        return try dbQueue.read { db in
            try Row.fetchAll(db, sql: sql, arguments: StatementArguments(args)).map(Self.problem(from:))
        }
    }

    // MARK: problem of the day

    /// Pool for the daily pick: one band, 000-999 answers, nothing flagged for review.
    func dailyPool(band: Band) throws -> [String] {
        try dbQueue.read { db in
            try String.fetchAll(db, sql: """
                SELECT id FROM problem
                WHERE band = ? AND answer_format = 'integer_0_999'
                  AND flags NOT LIKE '%needs_review%' AND flags NOT LIKE '%answer_mismatch%'
                """, arguments: [band.rawValue])
        }
    }

    // MARK: mock AIME

    /// Problems usable in a generated mock: AIME-format answers (000-999), a band, no review flags.
    func mockCandidates(sources: Set<String>, excluding: Set<String>) throws -> [MockCandidate] {
        var f = ProblemFilter()
        f.sources = sources
        let sql = f.sql(excluding: excluding)
        return try dbQueue.read { db in
            try Row.fetchAll(db, sql: """
                SELECT id, band, difficulty, topics FROM problem
                WHERE \(sql.whereClause) AND answer_format = 'integer_0_999' AND band IS NOT NULL
                """, arguments: Self.arguments(sql)).compactMap { row in
                guard let band = Band(rawValue: row["band"]) else { return nil }
                return MockCandidate(id: row["id"], band: band, difficulty: row["difficulty"] ?? 4.5,
                                     topics: Self.decodeArray(row["topics"] as String?))
            }
        }
    }

    /// Real AIMEs with all 15 problems in the bank, newest first.
    func pastContests() throws -> [PastContest] {
        try dbQueue.read { db in
            try Row.fetchAll(db, sql: """
                SELECT year, season FROM problem WHERE contest = 'AIME'
                GROUP BY year, season HAVING COUNT(*) = 15 ORDER BY year DESC, season DESC
                """).map { PastContest(year: $0["year"], season: $0["season"]) }
        }
    }

    func contestProblemIDs(_ c: PastContest) throws -> [String] {
        try dbQueue.read { db in
            try String.fetchAll(db, sql: """
                SELECT id FROM problem WHERE contest = 'AIME' AND year = ? AND season IS ? ORDER BY number
                """, arguments: [c.year, c.season])
        }
    }

    func figureURL(_ relativePath: String) -> URL {
        // Paths in the bank look like "assets/<id>.png".
        assetsDirectory.deletingLastPathComponent().appending(path: relativePath)
    }

    // MARK: row mapping

    static func decodeArray(_ s: String?) -> [String] {
        guard let s, let d = s.data(using: .utf8) else { return [] }
        return (try? JSONDecoder().decode([String].self, from: d)) ?? []
    }

    static func problem(from r: Row) -> Problem {
        let choicesJSON: String = r["choices"] ?? "{}"
        let choices = (try? JSONDecoder().decode([String: String].self, from: Data(choicesJSON.utf8))) ?? [:]
        return Problem(
            id: r["id"], source: r["source"], contest: r["contest"], year: r["year"], season: r["season"],
            round: r["round"], number: r["number"], statement: r["statement"], answer: r["answer"],
            answerFormat: (r["answer_format"] as String?).flatMap(AnswerFormat.init(rawValue:)),
            choices: choices, difficulty: r["difficulty"],
            band: (r["band"] as String?).flatMap(Band.init(rawValue:)),
            confidence: r["confidence"] ?? 1, topics: decodeArray(r["topics"]), asy: decodeArray(r["asy"]),
            figures: decodeArray(r["figures"]), sourceURL: r["source_url"], attribution: r["attribution"],
            flags: decodeArray(r["flags"])
        )
    }
}
