import AIMECore
import SwiftUI

/// Freeform-style whiteboard. Layers, bottom to top: the problem figure, the AI's markings,
/// and the student's own strokes and shapes.
///
/// Tools: select (move a shape, resize it with the green dot), move the board, pen, shapes, eraser.
/// "Draw and hold": pause at the end of a pen stroke and a rough circle, box, triangle or line
/// snaps to a clean shape. The wand button snaps every stroke instead.
struct BoardView: View {
    @Bindable var session: TutorSession
    let figureURL: URL?

    @Environment(\.self) private var environment
    @State private var camera = Camera()
    @State private var tool: Tool = .pen
    @State private var shapeKind: UserShapeKind = .rectangle
    @State private var layer = UserLayer()
    @State private var current: InkStroke?
    @State private var previewShape: UserShape?
    @State private var selectedID: String?
    @State private var drag: DragState?
    @State private var penColor = "primary"
    @State private var customColor = Color.purple
    @State private var penWidth: Double = 2.5
    @State private var autoSnap = false
    @State private var holdTask: Task<Void, Never>?
    @State private var snappedThisStroke = false
    @GestureState private var pinch: CGFloat = 1

    enum Tool: String, CaseIterable, Identifiable {
        case select, pan, pen, shape, eraser
        var id: String { rawValue }
        var symbol: String {
            switch self {
            case .select: "cursorarrow"
            case .pan: "hand.raised"
            case .pen: "pencil.tip"
            case .shape: "square.on.circle"
            case .eraser: "eraser"
            }
        }
        var label: String {
            switch self {
            case .select: "Select"
            case .pan: "Move board"
            case .pen: "Pen (draw and hold to snap a shape)"
            case .shape: "Shapes"
            case .eraser: "Eraser"
            }
        }
    }

    enum DragState {
        case panning(start: CGPoint)
        case moving(original: UserShape, start: BPoint)
        case resizing(original: UserShape)
        case creating(start: BPoint)
        case drawing
        case erasing
    }

    struct Camera: Equatable {
        var center = CGPoint(x: 300, y: 200)  // board point at view center
        var zoom: CGFloat = 1
    }

    static let presets: [String] = ["primary", "#FF3B30", "#007AFF", "#34C759", "#FF9500", "#AF52DE"]
    static let widths: [Double] = [1.5, 2.5, 4, 7]

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            Divider()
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
                        for s in layer.strokes { drawInk(s, in: &ctx, cam: cam, size: size) }
                        if let s = current { drawInk(s, in: &ctx, cam: cam, size: size) }
                        for sh in layer.shapes { drawShape(sh, in: &ctx, cam: cam, size: size) }
                        if let sh = previewShape { drawShape(sh, in: &ctx, cam: cam, size: size) }
                        if let sel = selectedShape { drawSelection(sel, in: &ctx, cam: cam, size: size) }
                    }
                }
                .clipped()
                .gesture(mainGesture(size: geo.size))
                .simultaneousGesture(zoomGesture)
                .onAppear { fit(geo.size) }
                .onChange(of: session.board.focused) { _, name in focus(name, size: geo.size) }
            }
            if !session.board.frames.isEmpty { frameStrip }
        }
        .onAppear { layer = UserLayer.decode(session.inkData) }
        #if os(macOS)
        .onDeleteCommand { deleteSelected() }
        #endif
    }

    // MARK: toolbar

    private var toolbar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                Picker("Tool", selection: $tool) {
                    ForEach(Tool.allCases) { t in
                        Image(systemName: t.symbol).accessibilityLabel(t.label).tag(t)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                .onChange(of: tool) { _, t in if t != .select { selectedID = nil } }

                if tool == .shape {
                    Menu {
                        ForEach(UserShapeKind.allCases, id: \.self) { k in
                            Button { shapeKind = k } label: { Label(k.label, systemImage: k.symbol) }
                        }
                    } label: { Image(systemName: shapeKind.symbol) }
                        .menuStyle(.borderlessButton).fixedSize()
                        .help("Shape to drag out")
                }

                Divider().frame(height: 20)
                ForEach(Self.presets, id: \.self) { hex in
                    Circle().fill(uiColor(hex)).frame(width: 18, height: 18)
                        .overlay(Circle().stroke(Color.secondary, lineWidth: activeColor == hex ? 2 : 0).padding(-3))
                        .onTapGesture { applyColor(hex) }
                }
                // System color wheel for any other color.
                ColorPicker("Custom color", selection: $customColor, supportsOpacity: false)
                    .labelsHidden()
                    .onChange(of: customColor) { _, c in applyColor(hexString(c)) }
                Menu {
                    ForEach(Self.widths, id: \.self) { w in
                        Button { applyWidth(w) } label: {
                            Text(String(format: "%.1f pt", w) + (w == penWidth ? "  ✓" : ""))
                        }
                    }
                } label: { Image(systemName: "lineweight") }
                    .menuStyle(.borderlessButton).fixedSize()
                    .help("Line width")
                Toggle(isOn: $autoSnap) { Image(systemName: "wand.and.stars") }
                    .toggleStyle(.button)
                    .help("Snap every pen stroke to a shape. Without this, draw and hold to snap one.")

                Divider().frame(height: 20)
                if selectedShape != nil {
                    Button { toggleFill() } label: { Image(systemName: "paintbrush.fill") }.help("Fill on/off")
                    Button(role: .destructive) { deleteSelected() } label: { Image(systemName: "trash") }.help("Delete shape")
                }
                Button { withAnimation { camera.zoom = min(camera.zoom * 1.25, 10) } } label: { Image(systemName: "plus.magnifyingglass") }
                Button { withAnimation { camera.zoom = max(camera.zoom / 1.25, 0.1) } } label: { Image(systemName: "minus.magnifyingglass") }
                Menu {
                    Button("Clear my drawing") { layer = UserLayer(); selectedID = nil; save() }
                    Button("Clear AI drawings") { _ = session.board.clear() }
                } label: { Image(systemName: "ellipsis.circle") }
                    .menuStyle(.borderlessButton).fixedSize()
            }
            .buttonStyle(.borderless)
            .padding(.horizontal, 10).padding(.vertical, 6)
        }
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

    // MARK: state helpers

    private var selectedShape: UserShape? { layer.shapes.first { $0.id == selectedID } }
    private var activeColor: String { selectedShape?.color ?? penColor }

    private func replace(_ s: UserShape) {
        if let i = layer.shapes.firstIndex(where: { $0.id == s.id }) { layer.shapes[i] = s }
    }

    private func applyColor(_ hex: String) {
        penColor = hex
        if var s = selectedShape { s.color = hex; replace(s); save() }
    }

    private func applyWidth(_ w: Double) {
        penWidth = w
        if var s = selectedShape { s.width = w; replace(s); save() }
    }

    private func toggleFill() {
        if var s = selectedShape { s.filled.toggle(); replace(s); save() }
    }

    private func deleteSelected() {
        guard let id = selectedID else { return }
        layer.shapes.removeAll { $0.id == id }
        selectedID = nil
        save()
    }

    private func save() { session.inkData = layer.encoded() }

    // MARK: camera

    private var effectiveCamera: Camera {
        var c = camera
        c.zoom *= pinch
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

    private func toBoard(_ p: CGPoint, _ size: CGSize) -> BPoint {
        BPoint((p.x - size.width / 2) / camera.zoom + camera.center.x,
               (p.y - size.height / 2) / camera.zoom + camera.center.y)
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

    private var zoomGesture: some Gesture {
        MagnifyGesture()
            .updating($pinch) { v, s, _ in s = v.magnification }
            .onEnded { v in camera.zoom = min(max(camera.zoom * v.magnification, 0.1), 10) }
    }

    private func mainGesture(size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { v in changed(v, size: size) }
            .onEnded { _ in ended() }
    }

    private func isOnHandle(_ screen: CGPoint, _ s: UserShape, _ size: CGSize) -> Bool {
        let b = s.bounds
        let h = toScreen(BPoint(b.x + b.width, b.y + b.height), camera, size)
        return hypot(screen.x - h.x, screen.y - h.y) < 16
    }

    private func begin(at start: CGPoint, size: CGSize) {
        let p = toBoard(start, size)
        switch tool {
        case .pan:
            drag = .panning(start: camera.center)
        case .select:
            if let sel = selectedShape, isOnHandle(start, sel, size) {
                drag = .resizing(original: sel)
            } else if let hit = layer.shape(at: p, tolerance: 8 / camera.zoom) {
                selectedID = hit.id
                drag = .moving(original: hit, start: p)
            } else {
                selectedID = nil
                drag = .panning(start: camera.center)
            }
        case .pen:
            current = InkStroke(points: [p], color: penColor, width: penWidth)
            snappedThisStroke = false
            drag = .drawing
        case .shape:
            drag = .creating(start: p)
        case .eraser:
            drag = .erasing
            layer.erase(at: p, radius: 10 / camera.zoom)
        }
    }

    private func changed(_ v: DragGesture.Value, size: CGSize) {
        if drag == nil { begin(at: v.startLocation, size: size) }
        let p = toBoard(v.location, size)
        switch drag {
        case .panning(let start)?:
            camera.center = CGPoint(x: start.x - v.translation.width / camera.zoom,
                                    y: start.y - v.translation.height / camera.zoom)
        case .moving(let original, let start)?:
            replace(original.moved(dx: p.x - start.x, dy: p.y - start.y))
        case .resizing(let original)?:
            let b = original.bounds
            let minSize = 4 / camera.zoom
            replace(original.resized(to: BRect(x: b.x, y: b.y, width: max(p.x - b.x, minSize), height: max(p.y - b.y, minSize))))
        case .creating(let a)?:
            previewShape = UserShape.make(shapeKind, from: a, to: p, color: penColor, width: penWidth)
        case .drawing?:
            guard !snappedThisStroke else { return }
            current?.points.append(p)
            scheduleHoldSnap()
        case .erasing?:
            layer.erase(at: p, radius: 10 / camera.zoom)
        case nil:
            break
        }
    }

    private func ended() {
        holdTask?.cancel()
        switch drag {
        case .drawing?:
            if let s = current, !snappedThisStroke, s.points.count > 1 {
                if autoSnap, let r = ShapeRecognizer.recognize(s.points) {
                    layer.shapes.append(UserShape.from(r, color: s.color, width: s.width))
                } else {
                    layer.strokes.append(s)
                }
            }
            current = nil
        case .creating?:
            if let sh = previewShape, sh.bounds.width + sh.bounds.height > 6 / camera.zoom {
                layer.shapes.append(sh)
                selectedID = sh.id
                tool = .select  // ready to move or resize it
            }
            previewShape = nil
        default:
            break
        }
        drag = nil
        save()
    }

    /// "Draw and hold": if the pen stays still for a moment, snap the stroke to a clean shape.
    private func scheduleHoldSnap() {
        holdTask?.cancel()
        let count = current?.points.count ?? 0
        holdTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(550))
            guard !Task.isCancelled, case .drawing? = drag, !snappedThisStroke,
                  let s = current, s.points.count == count,
                  let r = ShapeRecognizer.recognize(s.points) else { return }
            let shape = UserShape.from(r, color: s.color, width: s.width)
            layer.shapes.append(shape)
            current = nil
            snappedThisStroke = true
            selectedID = shape.id
            save()
        }
    }

    // MARK: drawing the student's layer

    private func uiColor(_ hex: String) -> Color { hex == "primary" ? .primary : (Color(hex: hex) ?? .primary) }

    private func hexString(_ c: Color) -> String {
        let r = c.resolve(in: environment)
        func h(_ v: Float) -> String { String(format: "%02X", Int((max(0, min(1, v)) * 255).rounded())) }
        return "#" + h(r.red) + h(r.green) + h(r.blue)
    }

    private func drawInk(_ s: InkStroke, in ctx: inout GraphicsContext, cam: Camera, size: CGSize) {
        guard let first = s.points.first else { return }
        var path = Path()
        path.move(to: toScreen(first, cam, size))
        for p in s.points.dropFirst() { path.addLine(to: toScreen(p, cam, size)) }
        ctx.stroke(path, with: .color(uiColor(s.color)),
                   style: StrokeStyle(lineWidth: max(s.width * cam.zoom, 1), lineCap: .round, lineJoin: .round))
    }

    private func drawShape(_ sh: UserShape, in ctx: inout GraphicsContext, cam: Camera, size: CGSize) {
        let pts = sh.points.map { toScreen($0, cam, size) }
        guard pts.count >= 2 else { return }
        let col = uiColor(sh.color)
        let style = StrokeStyle(lineWidth: max(sh.width * cam.zoom, 1), lineCap: .round, lineJoin: .round)
        var path = Path()
        switch sh.kind {
        case .rectangle, .ellipse:
            let r = CGRect(x: min(pts[0].x, pts[1].x), y: min(pts[0].y, pts[1].y),
                           width: abs(pts[1].x - pts[0].x), height: abs(pts[1].y - pts[0].y))
            path = sh.kind == .rectangle ? Path(r) : Path(ellipseIn: r)
        case .line, .arrow:
            path.move(to: pts[0]); path.addLine(to: pts[1])
            if sh.kind == .arrow {
                let a = atan2(pts[1].y - pts[0].y, pts[1].x - pts[0].x)
                let len = max(10, sh.width * cam.zoom * 4)
                for d in [-0.45, 0.45] {
                    path.move(to: pts[1])
                    path.addLine(to: CGPoint(x: pts[1].x - len * cos(a + d), y: pts[1].y - len * sin(a + d)))
                }
            }
        case .triangle, .polygon:
            path.addLines(pts); path.closeSubpath()
        }
        if sh.filled, sh.kind != .line, sh.kind != .arrow { ctx.fill(path, with: .color(col.opacity(0.2))) }
        ctx.stroke(path, with: .color(col), style: style)
    }

    /// Dashed box plus the green resize dot at the bottom-right corner.
    private func drawSelection(_ sh: UserShape, in ctx: inout GraphicsContext, cam: Camera, size: CGSize) {
        let r = toScreen(sh.bounds, cam, size).insetBy(dx: -6, dy: -6)
        ctx.stroke(Path(r), with: .color(.accentColor), style: StrokeStyle(lineWidth: 1, dash: [5, 4]))
        let c = CGPoint(x: r.maxX - 6, y: r.maxY - 6)
        let dot = Path(ellipseIn: CGRect(x: c.x - 7, y: c.y - 7, width: 14, height: 14))
        ctx.fill(dot, with: .color(.green))
        ctx.stroke(dot, with: .color(.white), lineWidth: 2)
    }

    // MARK: drawing the AI's layer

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

}

extension Color {
    /// "#RRGGBB" → Color.
    init?(hex: String) {
        var s = hex.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("#") { s.removeFirst() }
        guard s.count == 6, let v = UInt32(s, radix: 16) else { return nil }
        self.init(red: Double((v >> 16) & 0xFF) / 255, green: Double((v >> 8) & 0xFF) / 255, blue: Double(v & 0xFF) / 255)
    }
}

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
