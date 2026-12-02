import AIMECore
import SwiftUI
import WidgetKit

/// Problem of the day. Reads the snapshot the app writes to the shared App Group;
/// the widget never opens the problem database itself.
struct DailyEntry: TimelineEntry {
    let date: Date
    let item: DailySnapshot.Entry?
    let solved: Bool
    let streak: Int
}

struct DailyProvider: TimelineProvider {
    func load() -> DailySnapshot? {
        guard let url = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: DailySnapshot.appGroup)?
            .appending(path: DailySnapshot.fileName),
            let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(DailySnapshot.self, from: data)
    }

    func entry(for date: Date, in snap: DailySnapshot?) -> DailyEntry {
        let item = snap?.entry(for: date)
        return DailyEntry(date: date, item: item,
                          solved: item.map { snap?.solvedIDs.contains($0.problemID) ?? false } ?? false,
                          streak: snap?.streak ?? 0)
    }

    func placeholder(in context: Context) -> DailyEntry {
        DailyEntry(date: .now, item: .init(day: "", problemID: "", title: "2019 AIME I #7", band: "AIME 6–10",
                                           text: "There are positive integers x and y that satisfy the system of equations…",
                                           hasFigure: false), solved: false, streak: 3)
    }

    func getSnapshot(in context: Context, completion: @escaping (DailyEntry) -> Void) {
        let snap = load()
        completion(snap == nil ? placeholder(in: context) : entry(for: .now, in: snap))
    }

    /// One entry per day at local midnight, for every day the app has precomputed.
    func getTimeline(in context: Context, completion: @escaping (Timeline<DailyEntry>) -> Void) {
        let snap = load()
        let cal = Calendar.current
        var entries = [entry(for: .now, in: snap)]
        var day = cal.startOfDay(for: .now)
        for _ in 0..<(snap?.entries.count ?? 0) {
            day = cal.date(byAdding: .day, value: 1, to: day)!
            if snap?.entry(for: day) != nil { entries.append(entry(for: day, in: snap)) }
        }
        // When the precomputed days run out, ask again; opening the app also refreshes them.
        completion(Timeline(entries: entries, policy: .after(cal.date(byAdding: .day, value: 1, to: day)!)))
    }
}

struct DailyWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: DailyEntry

    var body: some View {
        Group {
            if let item = entry.item {
                switch family {
                case .accessoryInline:
                    Text("\(item.title)\(entry.solved ? " ✓" : "")")
                case .accessoryRectangular:
                    VStack(alignment: .leading, spacing: 1) {
                        Text(item.title).font(.headline).widgetAccentable()
                        Text(item.text).font(.caption).lineLimit(2)
                    }
                case .systemSmall:
                    small(item)
                default:
                    large(item)
                }
            } else {
                VStack(spacing: 6) {
                    Image(systemName: "shuffle")
                    Text("Open AIME Shuffler to load today's problem.").font(.caption).multilineTextAlignment(.center)
                }
            }
        }
        .widgetURL(entry.item.map { DailySnapshot.deepLink(problemID: $0.problemID) })
        .containerBackground(.fill.tertiary, for: .widget)
    }

    private func header(_ item: DailySnapshot.Entry) -> some View {
        HStack(spacing: 6) {
            Text("Problem of the day").font(.caption2.bold()).foregroundStyle(.secondary)
            Spacer(minLength: 0)
            if entry.streak > 0 {
                Label("\(entry.streak)", systemImage: "flame.fill").font(.caption2.bold()).foregroundStyle(.orange)
                    .labelStyle(.titleAndIcon)
            }
            if entry.solved { Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).font(.caption) }
        }
    }

    private func small(_ item: DailySnapshot.Entry) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            header(item)
            Text(item.title).font(.headline).lineLimit(2).minimumScaleFactor(0.8)
            if let b = item.band { Text(b).font(.caption).foregroundStyle(.secondary) }
            Spacer(minLength: 0)
            Text(entry.solved ? "Solved" : "Tap to solve").font(.caption.bold()).foregroundStyle(.tint)
        }
    }

    private func large(_ item: DailySnapshot.Entry) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            header(item)
            HStack(alignment: .firstTextBaseline) {
                Text(item.title).font(.headline)
                if let b = item.band { Text(b).font(.caption).foregroundStyle(.secondary) }
            }
            Text(item.text)
                .font(.system(.callout, design: .serif))
                .lineLimit(family == .systemLarge ? 14 : 4)
            Spacer(minLength: 0)
            if item.hasFigure {
                Label("Has a figure. Open the app to see it.", systemImage: "photo").font(.caption2).foregroundStyle(.secondary)
            }
        }
    }
}

struct DailyProblemWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "DailyProblem", provider: DailyProvider()) { entry in
            DailyWidgetView(entry: entry)
        }
        .configurationDisplayName("Problem of the Day")
        .description("One AIME-level problem a day. Easier early in the week, harder on Friday and Saturday.")
        #if os(iOS)
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge, .accessoryRectangular, .accessoryInline])
        #else
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
        #endif
    }
}

@main
struct AIMEWidgetBundle: WidgetBundle {
    var body: some Widget {
        DailyProblemWidget()
    }
}
