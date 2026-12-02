import Foundation
import Testing
@testable import AIMECore

@Suite struct StatusTests {
    let t0 = Date(timeIntervalSince1970: 1_000_000)
    func rec(_ s: String, _ minutes: Double, _ ok: Bool) -> AttemptRecord {
        AttemptRecord(session: s, date: t0.addingTimeInterval(minutes * 60), correct: ok)
    }

    @Test func statuses() {
        #expect(ProblemStatus.compute([]) == .unattempted)
        #expect(ProblemStatus.compute([rec("a", 0, false), rec("a", 2, true)]) == .correct)  // fixed it in the same visit
        #expect(ProblemStatus.compute([rec("a", 0, false)]) == .incorrect)
        #expect(ProblemStatus.compute([rec("a", 0, false), rec("b", 60, true)]) == .reattempted)
        #expect(ProblemStatus.compute([rec("a", 0, false), rec("b", 60, false)]) == .hole)
        #expect(ProblemStatus.compute([rec("b", 60, false), rec("a", 0, true)]) == .hole)  // order by time, not input
    }

    @Test func isoTimestamps() {
        let d = Date(timeIntervalSince1970: 1_796_220_191)  // 2026-12-02T14:03:11Z
        #expect(ISOTime.string(d, timeZone: TimeZone(identifier: "UTC")!) == "2026-12-02T14:03:11Z")
        #expect(ISOTime.string(d, timeZone: TimeZone(identifier: "America/Los_Angeles")!) == "2026-12-02T06:03:11-08:00")
    }
}

@Suite struct ShapeTests {
    func circle(_ n: Int = 60, r: Double = 50, wobble: Double = 2) -> [BPoint] {
        (0...n).map { i in
            let a = Double(i) / Double(n) * 2 * .pi
            let rr = r + wobble * sin(Double(i) * 1.7)
            return BPoint(100 + rr * cos(a), 100 + rr * sin(a))
        }
    }

    func polyline(_ corners: [BPoint], closed: Bool = true, per: Int = 15) -> [BPoint] {
        let cs = closed ? corners + [corners[0]] : corners
        var out: [BPoint] = []
        for (a, b) in zip(cs, cs.dropFirst()) {
            for k in 0..<per {
                let t = Double(k) / Double(per)
                out.append(BPoint(a.x + (b.x - a.x) * t + Double(k % 3) * 0.6, a.y + (b.y - a.y) * t - Double(k % 2) * 0.6))
            }
        }
        out.append(cs.last!)
        return out
    }

    @Test func circleBecomesEllipse() {
        guard case .ellipse(let r)? = ShapeRecognizer.recognize(circle()) else { Issue.record("not ellipse"); return }
        #expect(abs(r.width - 100) < 8 && abs(r.height - 100) < 8)
    }

    @Test func boxBecomesRectangle() {
        let s = ShapeRecognizer.recognize(polyline([BPoint(0, 0), BPoint(120, 0), BPoint(120, 80), BPoint(0, 80)]))
        guard case .rectangle(let r)? = s else { Issue.record("got \(String(describing: s))"); return }
        #expect(abs(r.width - 120) < 5 && abs(r.height - 80) < 5)
    }

    @Test func triangleAndLine() {
        let tri = ShapeRecognizer.recognize(polyline([BPoint(0, 100), BPoint(60, 0), BPoint(120, 100)]))
        guard case .triangle(let v)? = tri else { Issue.record("got \(String(describing: tri))"); return }
        #expect(v.count == 3)
        let line = ShapeRecognizer.recognize(polyline([BPoint(0, 0), BPoint(200, 40)], closed: false))
        guard case .line? = line else { Issue.record("got \(String(describing: line))"); return }
    }

    @Test func scribbleIsNotAShape() {
        let zig = (0..<40).map { BPoint(Double($0) * 5, $0 % 2 == 0 ? 0 : 30) }
        #expect(ShapeRecognizer.recognize(zig) == nil)
    }
}

@Suite struct MockFormatTests {
    let t0 = Date(timeIntervalSince1970: 0)
    func at(_ minutes: Double) -> Date { t0.addingTimeInterval(minutes * 60) }

    @Test func splitSchedule() {
        let f = MockFormat.split
        #expect(f.problems(inPart: 0) == 0..<8 && f.problems(inPart: 1) == 8..<15)
        #expect(f.maxDuration == 190 * 60)
        func phase(_ m: Double, ended: [Date?] = [nil, nil], skipped: [Date?] = [nil]) -> MockPhase {
            f.phase(started: t0, partEndedEarly: ended, breakEndedEarly: skipped, now: at(m))
        }
        #expect(phase(10) == .part(index: 0, endsAt: at(90)))
        #expect(phase(95) == .breakTime(afterPart: 0, endsAt: at(100)))
        #expect(phase(150) == .part(index: 1, endsAt: at(190)))
        #expect(phase(191) == .finished)
        // Finished part 1 at minute 60, skipped the break at minute 62.
        #expect(phase(61, ended: [at(60), nil]) == .breakTime(afterPart: 0, endsAt: at(70)))
        #expect(phase(63, ended: [at(60), nil], skipped: [at(62)]) == .part(index: 1, endsAt: at(152)))
        #expect(phase(100, ended: [at(60), at(90)], skipped: [at(62)]) == .finished)
    }

    @Test func classicSchedule() {
        let f = MockFormat.classic()
        #expect(f.phase(started: t0, partEndedEarly: [nil], breakEndedEarly: [], now: at(179)) == .part(index: 0, endsAt: at(180)))
        #expect(f.phase(started: t0, partEndedEarly: [nil], breakEndedEarly: [], now: at(181)) == .finished)
    }
}

@Suite struct UserLayerTests {
    @Test func moveResizeHit() {
        let s = UserShape.make(.rectangle, from: BPoint(10, 10), to: BPoint(50, 30), color: "#FF0000", width: 2)
        #expect(s.bounds == BRect(x: 10, y: 10, width: 40, height: 20))
        let m = s.moved(dx: 5, dy: -5)
        #expect(m.bounds == BRect(x: 15, y: 5, width: 40, height: 20))
        let r = s.resized(to: BRect(x: 10, y: 10, width: 80, height: 60))
        #expect(r.points == [BPoint(10, 10), BPoint(90, 70)])
        let tri = UserShape.make(.triangle, from: BPoint(0, 0), to: BPoint(100, 50), color: "primary", width: 2)
        #expect(tri.resized(to: BRect(x: 0, y: 0, width: 200, height: 100)).points[0] == BPoint(100, 0))
        #expect(s.contains(BPoint(52, 31), tolerance: 3) && !s.contains(BPoint(60, 31), tolerance: 3))
    }

    @Test func layerEraseAndDecodeLegacy() throws {
        var layer = UserLayer(strokes: [InkStroke(points: [BPoint(0, 0), BPoint(5, 5)], color: "primary", width: 2)],
                              shapes: [UserShape.make(.ellipse, from: BPoint(100, 100), to: BPoint(140, 140), color: "#00FF00", width: 2)])
        #expect(UserLayer.decode(layer.encoded()) == layer)
        #expect(layer.shape(at: BPoint(120, 120), tolerance: 2)?.kind == .ellipse)
        layer.erase(at: BPoint(1, 1), radius: 4)
        #expect(layer.strokes.isEmpty && layer.shapes.count == 1)
        let legacy = Data(#"[{"points":[[1,2],[3,4]],"colorName":"red"}]"#.utf8)
        let old = UserLayer.decode(legacy)
        #expect(old.strokes.first?.points == [BPoint(1, 2), BPoint(3, 4)] && old.strokes.first?.color == "#FF3B30")
        #expect(UserLayer.decode(nil) == UserLayer())
    }

    @Test func snappedShapeKinds() {
        #expect(UserShape.from(.ellipse(BRect(x: 0, y: 0, width: 10, height: 20)), color: "primary", width: 2).kind == .ellipse)
        #expect(UserShape.from(.line(BPoint(0, 0), BPoint(1, 1)), color: "primary", width: 2).points.count == 2)
    }
}
