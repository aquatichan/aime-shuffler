import AIMECore
import SwiftUI

/// Every shuffle filter as tappable chips, in one sheet. The sidebar only shows a one-line summary.
struct FilterSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss

    static let sources: [(id: String, name: String)] = [
        ("hf", "AIME & AMC 12"), ("hmmt", "HMMT"), ("pumac", "PUMaC"), ("smt", "SMT"), ("bmt", "BMT"),
        ("cmimc", "CMIMC"), ("mpfg", "Math Prize"), ("arml", "ARML"),
    ]

    var body: some View {
        @Bindable var settings = app.settings
        NavigationStack {
            Form {
                Section("Difficulty") {
                    FlowLayout {
                        ForEach(Band.allCases, id: \.self) { b in
                            SelectChip(title: b.label, symbol: "chart.bar", color: b.color,
                                       isOn: setBinding(\.bands, b, all: Set(Band.allCases)))
                        }
                    }
                }
                Section {
                    FlowLayout {
                        ForEach(MathTopic.allCases, id: \.self) { t in
                            SelectChip(title: t.rawValue, symbol: t.symbol, color: t.color,
                                       isOn: setBinding(\.topics, t.rawValue, all: Set(MathTopic.allCases.map(\.rawValue))))
                        }
                    }
                } header: {
                    Text("Topics")
                } footer: {
                    Text("Problems without topic tags only appear when every topic is on.")
                }
                Section("Sources") {
                    FlowLayout {
                        ForEach(Self.sources, id: \.id) { s in
                            SelectChip(title: s.name, symbol: nil, color: .accentColor,
                                       isOn: setBinding(\.sources, s.id, all: Set(Self.sources.map(\.id))))
                        }
                    }
                    Toggle("Include AHSME (before 2000)", isOn: $settings.filter.includeAHSME)
                }
                Section("Options") {
                    Toggle("Unseen problems only", isOn: $settings.unseenOnly)
                    Toggle("Integer or multiple-choice answers only", isOn: $settings.filter.aimeFormatOnly)
                    Toggle("Favor weak topics and reviews", isOn: $settings.weighted)
                    Toggle("Include unverified problems", isOn: $settings.filter.includeNeedsReview)
                }
            }
            .formStyle(.grouped)
            .navigationTitle("Filters")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Reset") {
                        app.settings.filter.bands = []
                        app.settings.filter.topics = []
                        app.settings.filter.sources = []
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 460, minHeight: 520)
        #else
        .presentationDetents([.medium, .large])
        #endif
    }

    /// An empty set means "no filter" (everything on); turning the last one off is not allowed.
    private func setBinding<T: Hashable>(_ path: WritableKeyPath<ProblemFilter, Set<T>>, _ value: T, all: Set<T>) -> Binding<Bool> {
        Binding(
            get: { app.settings.filter[keyPath: path].isEmpty || app.settings.filter[keyPath: path].contains(value) },
            set: { on in
                var cur = app.settings.filter[keyPath: path].isEmpty ? all : app.settings.filter[keyPath: path]
                if on { cur.insert(value) } else if cur.count > 1 { cur.remove(value) }
                app.settings.filter[keyPath: path] = cur == all ? [] : cur
            })
    }

    /// "AIME 6–10 · Geometry · All sources"
    static func summary(_ f: ProblemFilter) -> String {
        let levels = f.bands.isEmpty ? "All levels" : f.bands.sorted().map(\.label).joined(separator: ", ")
        let topics = f.topics.isEmpty ? "All topics"
            : MathTopic.allCases.filter { f.topics.contains($0.rawValue) }.map(\.short).joined(separator: ", ")
        let sources = f.sources.isEmpty ? "All sources"
            : f.sources.count == 1 ? (Self.sources.first { $0.id == f.sources.first }?.name ?? "1 source")
            : "\(f.sources.count) sources"
        return [levels, topics, sources].joined(separator: " · ")
    }
}

struct SelectChip: View {
    let title: String
    let symbol: String?
    let color: Color
    @Binding var isOn: Bool

    var body: some View {
        Button { isOn.toggle() } label: {
            HStack(spacing: 5) {
                Image(systemName: isOn ? "checkmark.circle.fill" : (symbol ?? "circle"))
                    .imageScale(.small)
                Text(title)
            }
            .font(.callout.weight(isOn ? .semibold : .regular))
            .foregroundStyle(isOn ? color : Color.secondary)
            .padding(.horizontal, 11).padding(.vertical, 6)
            .background(isOn ? color.opacity(0.15) : Color.secondary.opacity(0.08), in: Capsule())
            .overlay(Capsule().strokeBorder(isOn ? color.opacity(0.35) : .clear))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .animation(.snappy(duration: 0.15), value: isOn)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// Lays children out left to right, wrapping to a new row when one doesn't fit.
struct FlowLayout: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0, widest: CGFloat = 0
        for s in subviews {
            let size = s.sizeThatFits(.unspecified)
            if x > 0, x + size.width > maxWidth {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
            widest = max(widest, x - spacing)
        }
        return CGSize(width: proposal.width ?? widest, height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, rowHeight: CGFloat = 0
        for s in subviews {
            let size = s.sizeThatFits(.unspecified)
            if x > bounds.minX, x + size.width > bounds.maxX {
                x = bounds.minX
                y += rowHeight + spacing
                rowHeight = 0
            }
            s.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}
