import Foundation

/// 2-D point in board coordinates (y grows downward, like the screen).
public struct BPoint: Codable, Equatable, Sendable {
    public var x: Double
    public var y: Double
    public init(_ x: Double, _ y: Double) { self.x = x; self.y = y }
}

public struct BRect: Codable, Equatable, Sendable {
    public var x: Double, y: Double, width: Double, height: Double
    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x; self.y = y; self.width = width; self.height = height
    }
    public var center: BPoint { BPoint(x + width / 2, y + height / 2) }
}

/// Which coordinate system an AI op uses.
public enum CoordSpace: String, Codable, Sendable, CaseIterable {
    case asy  // Asymptote coordinates of the problem figure (y up)
    case image01 = "image01"  // fractions of the figure image, origin top-left
    case board  // raw board units
}

/// Where the problem figure sits on the board and how asy coordinates map onto it.
public struct FigurePlacement: Codable, Equatable, Sendable {
    public var frame: BRect  // figure image rectangle in board units
    /// asy -> image pixel transform recorded by the pipeline: px = sx*x + tx, py = -sy*y + ty (y flipped)
    public var asyScale: Double?
    public var asyOffset: BPoint?
    public var imagePixelSize: BPoint?

    public init(frame: BRect, asyScale: Double? = nil, asyOffset: BPoint? = nil, imagePixelSize: BPoint? = nil) {
        self.frame = frame; self.asyScale = asyScale; self.asyOffset = asyOffset; self.imagePixelSize = imagePixelSize
    }

    public func toBoard(_ p: BPoint, space: CoordSpace) -> BPoint? {
        switch space {
        case .board:
            return p
        case .image01:
            return BPoint(frame.x + p.x * frame.width, frame.y + p.y * frame.height)
        case .asy:
            guard let s = asyScale, let o = asyOffset, let px = imagePixelSize, px.x > 0, px.y > 0 else { return nil }
            let ix = s * p.x + o.x
            let iy = -s * p.y + o.y
            return BPoint(frame.x + ix / px.x * frame.width, frame.y + iy / px.y * frame.height)
        }
    }

    /// Board units per one asy unit (for radii).
    public func scaleLength(_ r: Double, space: CoordSpace) -> Double? {
        switch space {
        case .board: return r
        case .image01: return r * frame.width
        case .asy:
            guard let s = asyScale, let px = imagePixelSize, px.x > 0 else { return nil }
            return r * s / px.x * frame.width
        }
    }
}

public enum OpKind: String, Codable, Sendable, CaseIterable {
    case point, segment, line, ray, circle, arc, polygon
    case angleMark = "angle_mark", equalTicks = "equal_ticks", rightAngle = "right_angle"
    case label, arrow, highlightRegion = "highlight_region", textBox = "text_box"

    /// Minimum number of points the op needs.
    var minPoints: Int {
        switch self {
        case .point, .label, .textBox, .circle: 1
        case .segment, .line, .ray, .arrow, .equalTicks: 2
        case .arc, .angleMark, .rightAngle: 3
        case .polygon, .highlightRegion: 3
        }
    }
}

public enum BoardColor: String, Codable, Sendable, CaseIterable {
    case red, blue, green, orange, purple, gray, black
}

public struct OpStyle: Codable, Equatable, Sendable {
    public var color: BoardColor
    public var width: Double
    public var dashed: Bool
    public var fill: Bool

    public init(color: BoardColor = .red, width: Double = 2, dashed: Bool = false, fill: Bool = false) {
        self.color = color; self.width = width; self.dashed = dashed; self.fill = fill
    }
}

/// One AI drawing instruction, exactly as the `board_draw` tool receives it.
public struct DrawOp: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var kind: OpKind
    public var coords: CoordSpace
    public var points: [[Double]]
    public var radius: Double?
    public var text: String?  // LaTeX allowed for label / text_box
    public var style: OpStyle

    public init(id: String, kind: OpKind, coords: CoordSpace, points: [[Double]], radius: Double? = nil, text: String? = nil, style: OpStyle = OpStyle()) {
        self.id = id; self.kind = kind; self.coords = coords; self.points = points
        self.radius = radius; self.text = text; self.style = style
    }
}

/// A drawable item resolved into board coordinates.
public struct BoardItem: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var kind: OpKind
    public var points: [BPoint]
    public var radius: Double?
    public var text: String?
    public var style: OpStyle
}

public struct BoardFrame: Codable, Equatable, Sendable, Identifiable {
    public var name: String
    public var rect: BRect
    public var id: String { name }
}

public struct BoardState: Codable, Equatable, Sendable {
    public var figure: FigurePlacement?
    public var items: [BoardItem] = []
    public var frames: [BoardFrame] = []
    public var focused: String?  // frame name the camera should move to

    public init(figure: FigurePlacement? = nil) { self.figure = figure }

    /// Default placement: a figure 600 board units wide at the origin.
    public static func withFigure(pixelSize: BPoint, asyScale: Double? = nil, asyOffset: BPoint? = nil) -> BoardState {
        let w = 600.0
        let h = w * pixelSize.y / max(pixelSize.x, 1)
        return BoardState(figure: FigurePlacement(frame: BRect(x: 0, y: 0, width: w, height: h),
                                                  asyScale: asyScale, asyOffset: asyOffset, imagePixelSize: pixelSize))
    }
}

public enum BoardError: Error, Equatable, CustomStringConvertible {
    case badInput(String)
    case op(id: String, problem: String)

    public var description: String {
        switch self {
        case .badInput(let m): "Invalid tool input: \(m)"
        case .op(let id, let p): "Op \(id): \(p)"
        }
    }
}

public extension BoardState {
    /// Apply a validated op list. Ops with an existing id replace the old item.
    /// Returns a short summary for the tool_result.
    mutating func draw(_ ops: [DrawOp]) throws -> String {
        var resolved: [BoardItem] = []
        for op in ops {
            guard op.points.count >= op.kind.minPoints else {
                throw BoardError.op(id: op.id, problem: "\(op.kind.rawValue) needs at least \(op.kind.minPoints) points")
            }
            if op.kind == .circle, op.radius == nil {
                throw BoardError.op(id: op.id, problem: "circle needs radius")
            }
            if [.label, .textBox].contains(op.kind), (op.text ?? "").isEmpty {
                throw BoardError.op(id: op.id, problem: "\(op.kind.rawValue) needs text")
            }
            var pts: [BPoint] = []
            for p in op.points {
                guard p.count == 2, p.allSatisfy(\.isFinite) else {
                    throw BoardError.op(id: op.id, problem: "each point must be [x, y]")
                }
                let raw = BPoint(p[0], p[1])
                let mapped: BPoint?
                if op.coords == .board { mapped = raw }
                else if let f = figure { mapped = f.toBoard(raw, space: op.coords) }
                else { mapped = nil }
                guard let m = mapped else {
                    throw BoardError.op(id: op.id, problem: "coords '\(op.coords.rawValue)' unavailable for this problem; use 'board'")
                }
                pts.append(m)
            }
            var r = op.radius
            if let rr = r, op.coords != .board {
                r = figure?.scaleLength(rr, space: op.coords)
            }
            resolved.append(BoardItem(id: op.id, kind: op.kind, points: pts, radius: r, text: op.text, style: op.style))
        }
        for item in resolved {
            if let k = items.firstIndex(where: { $0.id == item.id }) { items[k] = item } else { items.append(item) }
        }
        return "Drew \(resolved.count) item(s): \(resolved.map(\.id).joined(separator: ", "))"
    }

    mutating func erase(_ ids: [String]) -> String {
        let before = items.count
        items.removeAll { ids.contains($0.id) }
        return "Erased \(before - items.count) item(s)"
    }

    mutating func clear() -> String {
        items.removeAll()
        return "Cleared the AI layer"
    }

    mutating func addFrame(_ f: BoardFrame) -> String {
        if let k = frames.firstIndex(where: { $0.name == f.name }) { frames[k] = f } else { frames.append(f) }
        return "Saved frame '\(f.name)'"
    }

    mutating func focus(_ name: String) throws -> String {
        guard frames.contains(where: { $0.name == name }) else {
            throw BoardError.badInput("no frame named '\(name)'; existing: \(frames.map(\.name).joined(separator: ", "))")
        }
        focused = name
        return "Camera moved to '\(name)'"
    }

    /// Bounding box of all content (figure + items), for "fit to content".
    var contentBounds: BRect? {
        var xs: [Double] = [], ys: [Double] = []
        if let f = figure?.frame { xs += [f.x, f.x + f.width]; ys += [f.y, f.y + f.height] }
        for it in items {
            for p in it.points {
                let r = it.radius ?? 0
                xs += [p.x - r, p.x + r]; ys += [p.y - r, p.y + r]
            }
        }
        guard let x0 = xs.min(), let x1 = xs.max(), let y0 = ys.min(), let y1 = ys.max() else { return nil }
        return BRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
    }
}
