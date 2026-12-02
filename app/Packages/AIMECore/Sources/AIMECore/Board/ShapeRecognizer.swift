import Foundation

/// A clean shape recognized from a hand-drawn stroke.
public enum RecognizedShape: Equatable, Sendable {
    case line(BPoint, BPoint)
    case ellipse(BRect)
    case rectangle(BRect)
    case triangle([BPoint])
    case polygon([BPoint])
}

/// Turns a rough stroke into a line, circle/ellipse, rectangle, triangle or polygon,
/// the way "draw and hold" snaps shapes in Notes and Freeform. Returns nil for
/// strokes that aren't clearly a shape (handwriting, scribbles).
public enum ShapeRecognizer {
    public static func recognize(_ raw: [BPoint]) -> RecognizedShape? {
        let pts = dedupe(raw)
        guard pts.count >= 4 else { return nil }
        let length = pathLength(pts)
        let box = bounds(pts)
        let diag = (box.width * box.width + box.height * box.height).squareRoot()
        guard length > 12, diag > 8 else { return nil }
        let first = pts.first!, last = pts.last!
        let gap = dist(first, last)

        // Open stroke: only straight lines are recognized.
        if gap > 0.2 * length {
            let chord = dist(first, last)
            guard chord / length > 0.92 else { return nil }
            let maxDev = pts.map { distToSegment($0, first, last) }.max() ?? 0
            return maxDev <= max(0.06 * chord, 3) ? .line(first, last) : nil
        }

        // Closed stroke: count corners, then compare against an ellipse fit.
        let corners = cornerPoints(pts, epsilon: 0.06 * diag, mergeWithin: 0.15 * diag)
        let ellipseError = ellipseFitError(pts, box: box)

        if corners.count == 3, ellipseError > 0.08 { return .triangle(corners) }
        if corners.count == 4, ellipseError > 0.08 {
            return axisAligned(corners) ? .rectangle(box) : .polygon(corners)
        }
        if ellipseError < 0.13 { return .ellipse(box) }
        if (5...8).contains(corners.count) { return .polygon(corners) }
        return nil
    }

    // MARK: geometry helpers

    static func dist(_ a: BPoint, _ b: BPoint) -> Double { ((a.x - b.x) * (a.x - b.x) + (a.y - b.y) * (a.y - b.y)).squareRoot() }

    static func dedupe(_ p: [BPoint]) -> [BPoint] {
        var out: [BPoint] = []
        for q in p where out.last.map({ dist($0, q) > 0.5 }) ?? true { out.append(q) }
        return out
    }

    static func pathLength(_ p: [BPoint]) -> Double { zip(p, p.dropFirst()).reduce(0) { $0 + dist($1.0, $1.1) } }

    static func bounds(_ p: [BPoint]) -> BRect {
        let xs = p.map(\.x), ys = p.map(\.y)
        return BRect(x: xs.min()!, y: ys.min()!, width: xs.max()! - xs.min()!, height: ys.max()! - ys.min()!)
    }

    static func distToSegment(_ p: BPoint, _ a: BPoint, _ b: BPoint) -> Double {
        let dx = b.x - a.x, dy = b.y - a.y
        let len2 = dx * dx + dy * dy
        guard len2 > 0 else { return dist(p, a) }
        let t = max(0, min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / len2))
        return dist(p, BPoint(a.x + t * dx, a.y + t * dy))
    }

    /// Ramer–Douglas–Peucker simplification.
    static func rdp(_ p: [BPoint], _ eps: Double) -> [BPoint] {
        guard p.count > 2 else { return p }
        var maxD = 0.0, idx = 0
        for i in 1..<(p.count - 1) {
            let d = distToSegment(p[i], p[0], p[p.count - 1])
            if d > maxD { maxD = d; idx = i }
        }
        if maxD <= eps { return [p[0], p[p.count - 1]] }
        let left = rdp(Array(p[...idx]), eps), right = rdp(Array(p[idx...]), eps)
        return Array(left.dropLast()) + right
    }

    /// Corners of a closed stroke. The stroke is rotated to start at the point farthest from
    /// its centroid, which is always a real corner, so the start/end join doesn't add a fake one.
    static func cornerPoints(_ p: [BPoint], epsilon: Double, mergeWithin: Double) -> [BPoint] {
        let cx = p.map(\.x).reduce(0, +) / Double(p.count), cy = p.map(\.y).reduce(0, +) / Double(p.count)
        let c = BPoint(cx, cy)
        let start = p.indices.max { dist(p[$0], c) < dist(p[$1], c) }!
        var ring = Array(p[start...] + p[..<start])
        ring.append(ring[0])
        var v = rdp(ring, epsilon)
        v.removeLast()  // closing point duplicates the first
        // Merge corners that sit very close together (wobbly strokes).
        var merged: [BPoint] = []
        for q in v where merged.last.map({ dist($0, q) > mergeWithin }) ?? true { merged.append(q) }
        if merged.count > 2, let f = merged.first, let l = merged.last, dist(f, l) <= mergeWithin { merged.removeLast() }
        return merged
    }

    /// Mean |r - 1| where r is each point's normalized radius in the bounding-box ellipse.
    static func ellipseFitError(_ p: [BPoint], box: BRect) -> Double {
        let a = max(box.width / 2, 1e-6), b = max(box.height / 2, 1e-6)
        let c = box.center
        let errs = p.map { q -> Double in
            let u = (q.x - c.x) / a, w = (q.y - c.y) / b
            return abs((u * u + w * w).squareRoot() - 1)
        }
        return errs.reduce(0, +) / Double(errs.count)
    }

    static func axisAligned(_ v: [BPoint]) -> Bool {
        for i in v.indices {
            let a = v[i], b = v[(i + 1) % v.count]
            let ang = abs(atan2(b.y - a.y, b.x - a.x)) * 180 / .pi  // 0...180
            let offAxis = min(ang, abs(ang - 90), abs(180 - ang))
            if offAxis > 15 { return false }
        }
        return true
    }
}
