import Foundation

/// A freehand pen stroke on the student's layer, in board coordinates.
public struct InkStroke: Codable, Equatable, Sendable {
    public var points: [BPoint]
    public var color: String  // "#RRGGBB" or "primary" (black in light mode, white in dark)
    public var width: Double

    public init(points: [BPoint], color: String, width: Double) {
        self.points = points; self.color = color; self.width = width
    }
}

public enum UserShapeKind: String, Codable, CaseIterable, Sendable {
    case rectangle, ellipse, line, arrow, triangle, polygon

    public var label: String {
        switch self {
        case .rectangle: "Rectangle"
        case .ellipse: "Circle / ellipse"
        case .line: "Line"
        case .arrow: "Arrow"
        case .triangle: "Triangle"
        case .polygon: "Polygon"
        }
    }

    public var symbol: String {
        switch self {
        case .rectangle: "rectangle"
        case .ellipse: "circle"
        case .line: "line.diagonal"
        case .arrow: "arrow.up.right"
        case .triangle: "triangle"
        case .polygon: "pentagon"
        }
    }
}

/// A shape the student placed or that "draw and hold" snapped from a stroke.
/// Points: rectangle/ellipse = [top-left, bottom-right]; line/arrow = [start, end];
/// triangle/polygon = vertices.
public struct UserShape: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var kind: UserShapeKind
    public var points: [BPoint]
    public var color: String
    public var width: Double
    public var filled: Bool

    public init(id: String = UUID().uuidString, kind: UserShapeKind, points: [BPoint], color: String,
                width: Double, filled: Bool = false) {
        self.id = id; self.kind = kind; self.points = points; self.color = color; self.width = width; self.filled = filled
    }

    public var bounds: BRect {
        let xs = points.map(\.x), ys = points.map(\.y)
        guard let x0 = xs.min(), let x1 = xs.max(), let y0 = ys.min(), let y1 = ys.max() else { return BRect(x: 0, y: 0, width: 0, height: 0) }
        return BRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
    }

    public func moved(dx: Double, dy: Double) -> UserShape {
        var s = self
        s.points = points.map { BPoint($0.x + dx, $0.y + dy) }
        return s
    }

    /// Scales every point from the current bounds into `target` (the green-dot resize).
    public func resized(to target: BRect) -> UserShape {
        let b = bounds
        var s = self
        s.points = points.map { p in
            let u = b.width > 0 ? (p.x - b.x) / b.width : 0
            let v = b.height > 0 ? (p.y - b.y) / b.height : 0
            return BPoint(target.x + u * target.width, target.y + v * target.height)
        }
        return s
    }

    /// Hit test with a tolerance in board units.
    public func contains(_ p: BPoint, tolerance: Double) -> Bool {
        let b = bounds
        return p.x >= b.x - tolerance && p.x <= b.x + b.width + tolerance
            && p.y >= b.y - tolerance && p.y <= b.y + b.height + tolerance
    }

    /// A shape dragged out with the shape tool, from where the drag began to where it is now.
    public static func make(_ kind: UserShapeKind, from a: BPoint, to b: BPoint, color: String, width: Double) -> UserShape {
        let x0 = min(a.x, b.x), x1 = max(a.x, b.x), y0 = min(a.y, b.y), y1 = max(a.y, b.y)
        let pts: [BPoint]
        switch kind {
        case .rectangle, .ellipse: pts = [BPoint(x0, y0), BPoint(x1, y1)]
        case .line, .arrow: pts = [a, b]
        case .triangle: pts = [BPoint((x0 + x1) / 2, y0), BPoint(x1, y1), BPoint(x0, y1)]
        case .polygon:  // regular pentagon in the box
            let c = BPoint((x0 + x1) / 2, (y0 + y1) / 2), rx = (x1 - x0) / 2, ry = (y1 - y0) / 2
            pts = (0..<5).map { k in
                let t = -Double.pi / 2 + Double(k) * 2 * .pi / 5
                return BPoint(c.x + rx * cos(t), c.y + ry * sin(t))
            }
        }
        return UserShape(kind: kind, points: pts, color: color, width: width)
    }

    /// The clean version of a snapped stroke.
    public static func from(_ r: RecognizedShape, color: String, width: Double) -> UserShape {
        switch r {
        case .line(let a, let b): UserShape(kind: .line, points: [a, b], color: color, width: width)
        case .ellipse(let box): UserShape(kind: .ellipse, points: [BPoint(box.x, box.y), BPoint(box.x + box.width, box.y + box.height)], color: color, width: width)
        case .rectangle(let box): UserShape(kind: .rectangle, points: [BPoint(box.x, box.y), BPoint(box.x + box.width, box.y + box.height)], color: color, width: width)
        case .triangle(let v): UserShape(kind: .triangle, points: v, color: color, width: width)
        case .polygon(let v): UserShape(kind: .polygon, points: v, color: color, width: width)
        }
    }
}

/// Everything the student drew on one problem's board.
public struct UserLayer: Codable, Equatable, Sendable {
    public var strokes: [InkStroke] = []
    public var shapes: [UserShape] = []

    public init(strokes: [InkStroke] = [], shapes: [UserShape] = []) {
        self.strokes = strokes; self.shapes = shapes
    }

    /// Reads the current format, or the first version's plain list of strokes.
    public static func decode(_ data: Data?) -> UserLayer {
        guard let data, !data.isEmpty else { return UserLayer() }
        if let layer = try? JSONDecoder().decode(UserLayer.self, from: data) { return layer }
        struct Legacy: Decodable { var points: [[Double]]; var colorName: String }
        if let old = try? JSONDecoder().decode([Legacy].self, from: data) {
            let hex = ["red": "#FF3B30", "blue": "#007AFF", "green": "#34C759"]
            return UserLayer(strokes: old.map { s in
                InkStroke(points: s.points.compactMap { $0.count == 2 ? BPoint($0[0], $0[1]) : nil },
                          color: hex[s.colorName] ?? "primary", width: 2.5)
            })
        }
        return UserLayer()
    }

    public func encoded() -> Data { (try? JSONEncoder().encode(self)) ?? Data() }

    /// Topmost shape under `p` (last drawn wins).
    public func shape(at p: BPoint, tolerance: Double) -> UserShape? {
        shapes.last { $0.contains(p, tolerance: tolerance) }
    }

    /// Eraser: removes strokes passing within `radius` of `p`, and shapes under it.
    public mutating func erase(at p: BPoint, radius: Double) {
        strokes.removeAll { s in s.points.contains { ShapeRecognizer.dist($0, p) < radius } }
        shapes.removeAll { $0.contains(p, tolerance: radius / 2) }
    }
}
