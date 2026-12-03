import AIMECore
import SwiftData
import SwiftUI

/// The first screen: start practicing in one tap, by level or topic, plus today's problem,
/// reviews and mock tests.
struct HomeView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.horizontalSizeClass) private var hSize
    @Query(sort: \Attempt.date, order: .reverse) private var attempts: [Attempt]
    var onStartMock: () -> Void

    private var compact: Bool { hSize == .compact }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                header
                if let msg = app.emptyFilterMessage {
                    Label(msg, systemImage: "exclamationmark.circle")
                        .font(.callout).foregroundStyle(.orange)
                }
                shuffleCard
                section("Pick a level") {
                    LazyVGrid(columns: grid(min: compact ? 100 : 160), spacing: 10) {
                        ForEach(Band.allCases, id: \.self) { levelCard($0) }
                    }
                }
                section("Pick a topic") {
                    LazyVGrid(columns: grid(min: compact ? 150 : 170), spacing: 10) {
                        ForEach(MathTopic.allCases, id: \.self) { topicCard($0) }
                    }
                }
                section("Keep going") {
                    LazyVGrid(columns: grid(min: 240), spacing: 10) {
                        todayCard
                        reviewCard
                        mockCard
                    }
                }
                bankFooter
            }
            .padding(compact ? 16 : 28)
            .frame(maxWidth: 820)
            .frame(maxWidth: .infinity)
        }
        .navigationTitle(compact ? "Home" : "")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }

    // MARK: header

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(greeting).font(compact ? .title.bold() : .largeTitle.bold())
            HStack(spacing: 10) {
                StatPill(value: "\(streak)", label: "day streak",
                         symbol: "flame.fill", color: streak > 0 ? .orange : .secondary)
                StatPill(value: "\(solved.count)", label: "solved", symbol: "checkmark.seal.fill", color: .green)
                if !tried.isEmpty {
                    StatPill(value: "\(Int((Double(solved.count) / Double(tried.count) * 100).rounded()))%",
                             label: "hit rate", symbol: "target", color: .blue)
                }
            }
        }
    }

    private var greeting: String {
        switch Calendar.current.component(.hour, from: .now) {
        case 5..<12: "Good morning"
        case 12..<18: "Good afternoon"
        default: "Good evening"
        }
    }

    private var tried: Set<String> { Set(attempts.map(\.problemID)) }
    private var solved: Set<String> { Set(attempts.filter(\.isCorrect).map(\.problemID)) }

    /// Consecutive days, up to today or yesterday, with at least one problem solved.
    private var streak: Int {
        let days = Set(attempts.filter(\.isCorrect).map { DailyProblem.dayKey($0.date) })
        return DailySnapshot.streak(solvedDays: days, today: .now)
    }

    // MARK: cards

    private var shuffleCard: some View {
        Button { app.shuffle() } label: {
            HStack(spacing: 16) {
                Image(systemName: "shuffle")
                    .font(.title.weight(.semibold))
                    .frame(width: 56, height: 56)
                    .background(.white.opacity(0.2), in: RoundedRectangle(cornerRadius: 14))
                VStack(alignment: .leading, spacing: 4) {
                    Text("Shuffle").font(.title2.bold())
                    Text(FilterSheet.summary(app.settings.filter))
                        .font(.subheadline).opacity(0.85).lineLimit(2)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.headline).opacity(0.7)
            }
            .foregroundStyle(.white)
            .padding(18)
            .background(
                LinearGradient(colors: [Color.accentColor, Color.accentColor.opacity(0.75)],
                               startPoint: .topLeading, endPoint: .bottomTrailing),
                in: RoundedRectangle(cornerRadius: 20))
            .contentShape(RoundedRectangle(cornerRadius: 20))
        }
        .buttonStyle(PressableStyle())
    }

    private func levelCard(_ b: Band) -> some View {
        let n = count { $0.bands = [b] }
        return Button { app.shuffle { $0.bands = [b] } } label: {
            VStack(alignment: .leading, spacing: 6) {
                Image(systemName: b.symbol).font(.title3).foregroundStyle(b.color)
                Text(b.label).font(.headline).foregroundStyle(.primary)
                Text(b.blurb).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                Text("\(n.formatted()) problems").font(.caption2.monospacedDigit()).foregroundStyle(.tertiary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
            .background(b.color.opacity(0.1), in: RoundedRectangle(cornerRadius: 16))
            .contentShape(RoundedRectangle(cornerRadius: 16))
        }
        .buttonStyle(PressableStyle())
        .disabled(n == 0)
    }

    private func topicCard(_ t: MathTopic) -> some View {
        let n = count { $0.topics = [t.rawValue] }
        return Button { app.shuffle { $0.topics = [t.rawValue] } } label: {
            HStack(spacing: 10) {
                Image(systemName: t.symbol).font(.headline).foregroundStyle(t.color)
                    .frame(width: 34, height: 34)
                    .background(t.color.opacity(0.14), in: RoundedRectangle(cornerRadius: 9))
                VStack(alignment: .leading, spacing: 1) {
                    Text(t.rawValue).font(.subheadline.weight(.semibold)).foregroundStyle(.primary).lineLimit(1)
                    Text("\(n.formatted())").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            .padding(10)
            .background(.background.secondary, in: RoundedRectangle(cornerRadius: 14))
            .contentShape(RoundedRectangle(cornerRadius: 14))
        }
        .buttonStyle(PressableStyle())
        .disabled(n == 0)
    }

    private var todayCard: some View {
        let id = app.store.flatMap { DailyWriter.todayID(store: $0) }
        let p = id.flatMap { try? app.store?.problem(id: $0) }
        let done = id.map(solved.contains) ?? false
        return Button { app.openToday() } label: {
            ActionCard(symbol: done ? "checkmark.circle.fill" : "calendar", color: done ? .green : .red,
                       title: "Problem of the day",
                       detail: p.map { "\($0.title)\(done ? " · solved" : "")" } ?? "Not available")
        }
        .buttonStyle(PressableStyle())
        .disabled(p == nil)
    }

    private var reviewCard: some View {
        let due = app.reviewQueue()
        return Button { if let id = due.first { app.open(id: id) } } label: {
            ActionCard(symbol: "arrow.counterclockwise", color: .purple, title: "Review",
                       detail: due.isEmpty ? "Nothing due. Missed problems come back here."
                           : "\(due.count) problem\(due.count == 1 ? "" : "s") due")
        }
        .buttonStyle(PressableStyle())
        .disabled(due.isEmpty)
    }

    private var mockCard: some View {
        Button(action: onStartMock) {
            ActionCard(symbol: "timer", color: .indigo, title: "Mock AIME",
                       detail: "15 problems, 3 hours, scored at the end")
        }
        .buttonStyle(PressableStyle())
    }

    // MARK: helpers

    private static let everything: ProblemFilter = {
        var f = ProblemFilter()
        f.includeNeedsReview = true
        return f
    }()

    /// Shuffle skips unverified problems unless the filter says otherwise; the All problems list shows every one.
    @ViewBuilder private var bankFooter: some View {
        if let total = try? app.store?.count(Self.everything), let ready = try? app.store?.count(ProblemFilter()) {
            let hidden = total - ready
            Text(hidden > 0 && !app.settings.filter.includeNeedsReview
                 ? "\(total.formatted()) problems in the bank. Shuffle skips \(hidden.formatted()) whose answer or figure hasn't been checked; turn on \"Include unverified problems\" in Filters to get them too."
                 : "\(total.formatted()) problems in the bank.")
                .font(.footnote).foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
        }
    }

    private func count(_ tweak: (inout ProblemFilter) -> Void) -> Int {
        var f = app.settings.filter
        tweak(&f)
        return (try? app.store?.count(f)) ?? 0
    }

    private func grid(min: CGFloat) -> [GridItem] { [GridItem(.adaptive(minimum: min), spacing: 10)] }

    private func section(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.title3.weight(.semibold))
            content()
        }
    }
}

private struct StatPill: View {
    let value: String
    let label: String
    let symbol: String
    let color: Color

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: symbol).foregroundStyle(color)
            Text(value).fontWeight(.semibold).monospacedDigit()
            Text(label).foregroundStyle(.secondary)
        }
        .font(.subheadline)
        .padding(.horizontal, 10).padding(.vertical, 5)
        .background(.background.secondary, in: Capsule())
    }
}

private struct ActionCard: View {
    let symbol: String
    let color: Color
    let title: String
    let detail: String

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: symbol).font(.title3).foregroundStyle(color)
                .frame(width: 40, height: 40)
                .background(color.opacity(0.14), in: RoundedRectangle(cornerRadius: 11))
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline).foregroundStyle(.primary)
                Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 16))
        .contentShape(RoundedRectangle(cornerRadius: 16))
    }
}

/// Shrinks a little while pressed; dims when disabled.
struct PressableStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .opacity(isEnabled ? 1 : 0.5)
            .animation(.snappy(duration: 0.15), value: configuration.isPressed)
    }
}

extension Band {
    var symbol: String {
        switch self {
        case .a1: "gauge.with.dots.needle.33percent"
        case .a2: "gauge.with.dots.needle.50percent"
        case .a3: "gauge.with.dots.needle.67percent"
        }
    }

    var blurb: String {
        switch self {
        case .a1: "Warm-up"
        case .a2: "Solid"
        case .a3: "Hard"
        }
    }
}
