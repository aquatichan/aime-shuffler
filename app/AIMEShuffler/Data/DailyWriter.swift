import AIMECore
import Foundation
import SwiftData
import WidgetKit

/// Writes the problem-of-the-day snapshot that the widget reads from the App Group.
/// The pick is deterministic per day and bank, so iPhone, iPad and Mac agree.
enum DailyWriter {
    static let daysAhead = 14
    static let daysBack = 60  // for the streak

    static var fileURL: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: DailySnapshot.appGroup)?
            .appending(path: DailySnapshot.fileName)
    }

    /// Picks for each day in `range` (offsets from today).
    static func picks(store: ProblemStore, days: ClosedRange<Int>, today: Date = .now) -> [(day: Date, id: String)] {
        let cal = Calendar.current
        var pools: [Band: [String]] = [:]
        var out: [(Date, String)] = []
        for k in days {
            guard let d = cal.date(byAdding: .day, value: k, to: today) else { continue }
            let band = DailyProblem.band(for: d)
            if pools[band] == nil { pools[band] = (try? store.dailyPool(band: band)) ?? [] }
            if let id = DailyProblem.pick(date: d, from: pools[band]!) { out.append((d, id)) }
        }
        return out
    }

    static func todayID(store: ProblemStore) -> String? {
        picks(store: store, days: 0...0).first?.id
    }

    @MainActor static func write(store: ProblemStore, context: ModelContext) {
        let upcoming = picks(store: store, days: 0...(daysAhead - 1))
        let past = picks(store: store, days: -daysBack...0)
        let problems = Dictionary(uniqueKeysWithValues: ((try? store.problems(ids: upcoming.map(\.id))) ?? []).map { ($0.id, $0) })

        let solvedAll = Set(((try? context.fetch(FetchDescriptor<Attempt>())) ?? []).filter(\.isCorrect).map(\.problemID))
        let solvedDays = Set(past.filter { solvedAll.contains($0.id) }.map { DailyProblem.dayKey($0.day) })

        let entries = upcoming.compactMap { d, id -> DailySnapshot.Entry? in
            guard let p = problems[id] else { return nil }
            return DailySnapshot.Entry(day: DailyProblem.dayKey(d), problemID: id, title: p.title, band: p.band?.label,
                                       text: PlainMath.text(p.statement, maxLength: 700),
                                       hasFigure: !p.figures.isEmpty || !p.asy.isEmpty)
        }
        let snap = DailySnapshot(entries: entries,
                                 solvedIDs: entries.map(\.problemID).filter(solvedAll.contains),
                                 streak: DailySnapshot.streak(solvedDays: solvedDays, today: .now),
                                 updated: .now)
        guard let url = fileURL, let data = try? JSONEncoder().encode(snap) else { return }
        try? data.write(to: url, options: .atomic)
        WidgetCenter.shared.reloadAllTimelines()
    }
}

extension AppModel {
    func refreshDaily() {
        guard let store, let ctx = modelContext else { return }
        DailyWriter.write(store: store, context: ctx)
    }

    func markDailySolved(_ id: String) {
        guard let store, DailyWriter.todayID(store: store) == id else { return }
        try? modelContext?.save()
        refreshDaily()
    }

    func openToday() {
        guard let store, let id = DailyWriter.todayID(store: store) else { return }
        open(id: id)
    }

    /// aimeshuffler://problem/<id> from the widget. Ignored mid-test so a tap can't end a mock.
    func handle(url: URL) {
        guard url.scheme == DailySnapshot.urlScheme, url.host() == "problem", mock == nil else { return }
        open(id: url.lastPathComponent)
    }
}
