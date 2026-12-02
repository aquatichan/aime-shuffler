import AIMECore
import SwiftUI

/// Pan/zoom whiteboard. Layers: problem figure, the AI's vector items, the student's ink.
/// Ink is stored as strokes in board coordinates so it stays aligned at any zoom and
/// syncs the same way on iPhone, iPad and Mac. (Apple Pencil works through the drag
/// gesture; PencilKit pressure/tilt is a possible later upgrade.)
struct BoardView: View {
    @Bindable var session: TutorSession
    let figureURL: URL?

    @State private var camera = Camera()
    @State private var mode: Mode = .pan
    @State private var ink: [Stroke] = []
    @State private var current: Stroke?
    @State private var penColor: Color = .primary
    @GestureState private var dragDelta: CGSize = .zero
    @GestureState private var pinch: CGFloat = 1

    enum Mode: String, CaseIterable { case pan = "Move", draw = "Pen", erase = "Eraser" }

    struct Camera: Equatable {
        var center = CGPoint(x: 300, y: 200)  // board point at view center
        var zoom: CGFloat = 1
    }

    struct Stroke: Codable, Equatable {
        var points: [CGPoint]
        var colorName: String
    }

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            GeometryReader { geo in
                let cam = effectiveCamera
                ZStack {
                    Color.clear.contentShape(Rectangle())
                    if let url = figureURL, let fig = session.board.figure, let img = PlatformImage(contentsOfFile: url.path) {
                        let r = toScreen(fig.frame, cam, geo.size)
                        Image(platformImage: img).resizable()
                            .frame(width: r.width, height: r.height)
                            .position(x: r.midX, y: r.midY)
                    }
                    Canvas { ctx, size in
                        for item in session.board.items { draw(item, in: &ctx, cam: cam, size: size) }
                        for s in ink + (current.map { [$0] } ?? []) { drawStroke(s, in: &ctx, cam: cam, size: size) }
                    }
                }
                .clipped()
                .gesture(mode == .pan ? AnyGesture(panGesture.simultaneously(with: zoomGesture).map { _ in () })
                                      : AnyGesture(drawGesture(size: geo.size).map { _ in () }))
                .onAppear { fit(geo.size) }
                .onChange(of: session.board.focused) { _, name in focus(name, size: geo.size) }
            }
            if !session.board.frames.isEmpty { frameStrip }
        }
        .onAppear(perform: loadInk)
    }

    // MARK: toolbar

    private var toolbar: some View {
        HStack {
            Picker("", selection: $mode) {
                ForEach(Mode.allCases, id: \.self) { Text($0.rawValue) }
            }
            .pickerStyle(.segmented).labelsHidden().frame(maxWidth: 240)
            if mode == .draw {
                ForEach([Color.primary, .red, .blue, .green], id: \.self) { c in
                    Circle().fill(c).frame(width: 18, height: 18)
                        .overlay(Circle().stroke(.secondary, lineWidth: penColor == c ? 2 : 0).padding(-3))
                        .onTapGesture { penColor = c }
                }
            }
            Spacer()
            Button { withAnimation { camera.zoom *= 1.25 } } label: { Image(systemName: "plus.magnifyingglass") }
            Button { withAnimation { camera.zoom /= 1.25 } } label: { Image(systemName: "minus.magnifyingglass") }
            Menu {
                Button("Clear my ink") { ink = []; saveInk() }
                Button("Clear AI drawings") { _ = session.board.clear() }
            } label: { Image(systemName: "trash") }
                .menuStyle(.borderlessButton).fixedSize()
        }
        .buttonStyle(.borderless)
        .padding(8)
    }

    private var frameStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack {
                ForEach(session.board.frames) { f in
                    Button(f.name) { session.board.focused = nil; session.board.focused = f.name }
                        .buttonStyle(.bordered).controlSize(.small)
                        .tint(session.board.focused == f.name ? .accentColor : .secondary)
                }
            }
            .padding(8)
        }
    }

    // MARK: camera

    private var effectiveCamera: Camera {
        var c = camera
        c.zoom *= pinch
        c.center.x -= dragDelta.width / c.zoom
        c.center.y -= dragDelta.height / c.zoom
        return c
    }

    private func toScreen(_ p: BPoint, _ cam: Camera, _ size: CGSize) -> CGPoint {
        CGPoint(x: (p.x - cam.center.x) * cam.zoom + size.width / 2,
                y: (p.y - cam.center.y) * cam.zoom + size.height / 2)
    }

    private func toScreen(_ r: BRect, _ cam: Camera, _ size: CGSize) -> CGRect {
        let o = toScreen(BPoint(r.x, r.y), cam, size)
        return CGRect(x: o.x, y: o.y, width: r.width * cam.zoom, height: r.height * cam.zoom)
    }

    private func toBoard(_ p: CGPoint, _ cam: Camera, _ size: CGSize) -> CGPoint {
        CGPoint(x: (p.x - size.width / 2) / cam.zoom + cam.center.x,
                y: (p.y - size.height / 2) / cam.zoom + cam.center.y)
    }

    private func fit(_ size: CGSize) {
        guard let b = session.board.contentBounds, b.width > 0, b.height > 0, size.width > 0 else { return }
        camera.center = CGPoint(x: b.center.x, y: b.center.y)
        camera.zoom = min(size.width / (b.width * 1.1), size.height / (b.height * 1.1), 3)
    }

    private func focus(_ name: String?, size: CGSize) {
        guard let name, let f = session.board.frames.first(where: { $0.name == name }) else { return }
        withAnimation(.spring(duration: 0.5)) {
            camera.center = CGPoint(x: f.rect.center.x, y: f.rect.center.y)
            camera.zoom = min(size.width / f.rect.width, size.height / f.rect.height, 4)
        }
    }

    // MARK: gestures

    private var panGesture: some Gesture {
        DragGesture(minimumDistance: 2)
            .updating($dragDelta) { v, s, _ in s = v.translation }
            .onEnded { v in
                camera.center.x -= v.translation.width / camera.zoom
                camera.center.y -= v.translation.height / camera.zoom
            }
    }

    private var zoomGesture: some Gesture {
        MagnifyGesture()
            .updating($pinch) { v, s, _ in s = v.magnification }
            .onEnded { v in camera.zoom = min(max(camera.zoom * v.magnification, 0.1), 10) }
    }

    private func drawGesture(size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { v in
                let p = toBoard(v.location, camera, size)
                if mode == .erase {
                    let r = 12 / camera.zoom
                    ink.removeAll { s in s.points.contains { hypot($0.x - p.x, $0.y - p.y) < r } }
                } else {
                    if current == nil { current = Stroke(points: [], colorName: colorName(penColor)) }
                    current?.points.append(p)
                }
            }
            .onEnded { _ in
                if let c = current, c.points.count > 1 { ink.append(c) }
                current = nil
                saveInk()
            }
    }

    // MARK: drawing

    private func color(_ c: BoardColor) -> Color {
        switch c {
        case .red: .red
        case .blue: .blue
        case .green: .green
        case .orange: .orange
        case .purple: .purple
        case .gray: .gray
        case .black: .primary
        }
    }

    private func colorName(_ c: Color) -> String {
        switch c {
        case .red: "red"
        case .blue: "blue"
        case .green: "green"
        default: "black"
        }
    }

    private func drawStroke(_ s: Stroke, in ctx: inout GraphicsContext, cam: Camera, size: CGSize) {
        guard let first = s.points.first else { return }
        var path = Path()
        path.move(to: toScreen(BPoint(first.x, first.y), cam, size))
        for p in s.points.dropFirst() { path.addLine(to: toScreen(BPoint(p.x, p.y), cam, size)) }
        ctx.stroke(path, with: .color(color(BoardColor(rawValue: s.colorName) ?? .black)),
                   style: StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
    }

    private func draw(_ it: BoardItem, in ctx: inout GraphicsContext, cam: Camera, size: CGSize) {
        let pts = it.points.map { toScreen($0, cam, size) }
        let col = color(it.style.color)
        let style = StrokeStyle(lineWidth: max(it.style.width, 1), lineCap: .round, dash: it.style.dashed ? [6, 4] : [])
        func line(_ a: CGPoint, _ b: CGPoint, extendA: Bool = false, extendB: Bool = false) {
            let dx = b.x - a.x, dy = b.y - a.y
            let k: CGFloat = 4000 / max(hypot(dx, dy), 0.001)
            let a2 = extendA ? CGPoint(x: a.x - dx * k, y: a.y - dy * k) : a
            let b2 = extendB ? CGPoint(x: b.x + dx * k, y: b.y + dy * k) : b
            var p = Path(); p.move(to: a2); p.addLine(to: b2)
            ctx.stroke(p, with: .color(col), style: style)
        }
        switch it.kind {
        case .point:
            let p = pts[0]
            ctx.fill(Path(ellipseIn: CGRect(x: p.x - 4, y: p.y - 4, width: 8, height: 8)), with: .color(col))
            if let t = it.text { label(t, at: CGPoint(x: p.x + 8, y: p.y - 10), ctx: &ctx, col: col) }
        case .segment: line(pts[0], pts[1])
        case .line: line(pts[0], pts[1], extendA: true, extendB: true)
        case .ray: line(pts[0], pts[1], extendB: true)
        case .arrow:
            line(pts[0], pts[1])
            let a = atan2(pts[1].y - pts[0].y, pts[1].x - pts[0].x)
            var head = Path()
            head.move(to: pts[1])
            head.addLine(to: CGPoint(x: pts[1].x - 12 * cos(a - 0.4), y: pts[1].y - 12 * sin(a - 0.4)))
            head.move(to: pts[1])
            head.addLine(to: CGPoint(x: pts[1].x - 12 * cos(a + 0.4), y: pts[1].y - 12 * sin(a + 0.4)))
            ctx.stroke(head, with: .color(col), style: style)
        case .circle:
            let r = (it.radius ?? 0) * cam.zoom
            let c = pts[0]
            let path = Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r))
            if it.style.fill { ctx.fill(path, with: .color(col.opacity(0.15))) }
            ctx.stroke(path, with: .color(col), style: style)
        case .polygon, .highlightRegion:
            var p = Path(); p.addLines(pts); p.closeSubpath()
            if it.style.fill || it.kind == .highlightRegion { ctx.fill(p, with: .color(col.opacity(0.18))) }
            if it.kind == .polygon { ctx.stroke(p, with: .color(col), style: style) }
        case .arc, .angleMark, .rightAngle:
            let (a, v, b) = (pts[0], pts[1], pts[2])
            let r: CGFloat = it.kind == .arc ? hypot(a.x - v.x, a.y - v.y) : 22
            let t1 = atan2(a.y - v.y, a.x - v.x), t2 = atan2(b.y - v.y, b.x - v.x)
            var d = t2 - t1
            while d <= -.pi { d += 2 * .pi }
            while d > .pi { d -= 2 * .pi }
            var p = Path()
            if it.kind == .rightAngle {
                let u1 = CGPoint(x: cos(t1) * 14, y: sin(t1) * 14), u2 = CGPoint(x: cos(t2) * 14, y: sin(t2) * 14)
                p.move(to: CGPoint(x: v.x + u1.x, y: v.y + u1.y))
                p.addLine(to: CGPoint(x: v.x + u1.x + u2.x, y: v.y + u1.y + u2.y))
                p.addLine(to: CGPoint(x: v.x + u2.x, y: v.y + u2.y))
            } else {
                p.addArc(center: v, radius: r, startAngle: .radians(t1), endAngle: .radians(t1 + d), clockwise: d < 0)
            }
            ctx.stroke(p, with: .color(col), style: style)
            if let t = it.text {
                let mid = t1 + d / 2
                label(t, at: CGPoint(x: v.x + cos(mid) * (r + 14), y: v.y + sin(mid) * (r + 14)), ctx: &ctx, col: col)
            }
        case .equalTicks:
            let (a, b) = (pts[0], pts[1])
            let m = CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
            let ang = atan2(b.y - a.y, b.x - a.x) + .pi / 2
            let n = max(1, Int(it.radius ?? 1))
            for k in 0..<n {
                let off = (CGFloat(k) - CGFloat(n - 1) / 2) * 5
                let c = CGPoint(x: m.x + cos(ang - .pi / 2) * off, y: m.y + sin(ang - .pi / 2) * off)
                line(CGPoint(x: c.x - cos(ang) * 6, y: c.y - sin(ang) * 6), CGPoint(x: c.x + cos(ang) * 6, y: c.y + sin(ang) * 6))
            }
        case .label:
            label(it.text ?? "", at: pts[0], ctx: &ctx, col: col)
        case .textBox:
            let t = ctx.resolve(Text(LatexLite.unicode(it.text ?? "")).font(.callout).foregroundColor(col))
            let sz = t.measure(in: CGSize(width: 260, height: 400))
            let rect = CGRect(origin: pts[0], size: CGSize(width: sz.width + 16, height: sz.height + 12))
            ctx.fill(Path(roundedRect: rect, cornerRadius: 8), with: .color(col.opacity(0.08)))
            ctx.stroke(Path(roundedRect: rect, cornerRadius: 8), with: .color(col.opacity(0.5)))
            ctx.draw(t, in: rect.insetBy(dx: 8, dy: 6))
        }
    }

    private func label(_ s: String, at p: CGPoint, ctx: inout GraphicsContext, col: Color) {
        ctx.draw(Text(LatexLite.unicode(s)).font(.system(size: 15, weight: .semibold, design: .serif)).foregroundColor(col), at: p)
    }

    // MARK: ink persistence

    private func loadInk() {
        if let t = session.inkData, let s = try? JSONDecoder().decode([Stroke].self, from: t) { ink = s }
    }

    private func saveInk() {
        session.inkData = try? JSONEncoder().encode(ink)
    }
}

/// Plain-text rendering of the short LaTeX used in board labels.
enum LatexLite {
    static let symbols: [(String, String)] = [
        ("\\angle", "∠"), ("\\triangle", "△"), ("\\circ", "°"), ("\\cdot", "·"), ("\\times", "×"),
        ("\\pi", "π"), ("\\theta", "θ"), ("\\alpha", "α"), ("\\beta", "β"), ("\\gamma", "γ"),
        ("\\sqrt", "√"), ("\\le", "≤"), ("\\ge", "≥"), ("\\ne", "≠"), ("\\parallel", "∥"),
        ("\\perp", "⊥"), ("\\sim", "∼"), ("\\cong", "≅"), ("\\overline", ""), ("\\left", ""), ("\\right", ""),
    ]

    static func unicode(_ s: String) -> String {
        var t = s.replacingOccurrences(of: "$", with: "")
        t = t.replacingOccurrences(of: #"\\frac\{([^{}]*)\}\{([^{}]*)\}"#, with: "($1)/($2)", options: .regularExpression)
        for (k, v) in symbols { t = t.replacingOccurrences(of: k, with: v) }
        t = t.replacingOccurrences(of: "^2", with: "²").replacingOccurrences(of: "^3", with: "³")
        t = t.replacingOccurrences(of: "{", with: "").replacingOccurrences(of: "}", with: "")
        return t
    }
}
