import AIMECore
import XCTest
@testable import AIMEShuffler

/// Runs against the bank bundled in Resources/Bank (copy dist/problems.sqlite there first).
final class ProblemStoreTests: XCTestCase {
    func testRandomRespectsBandFilter() throws {
        let store = try ProblemStore.open()
        var f = ProblemFilter()
        f.bands = [.a3]
        for _ in 0..<20 {
            let p = try XCTUnwrap(store.randomProblem(f))
            XCTAssertEqual(p.band, .a3)
        }
    }

    func testSearchFindsDodecagon() throws {
        let store = try ProblemStore.open()
        XCTAssertFalse(try store.search("dodecagon").isEmpty)
    }
}
