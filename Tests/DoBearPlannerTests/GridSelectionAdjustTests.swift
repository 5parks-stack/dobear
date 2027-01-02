import XCTest
@testable import DoBearPlanner

/// Dragging a double-click selection before making it a task snaps exactly like a task block:
/// edges change by 5-minute steps (1 with ⌘/⌥), moves put the start on the block grid.
final class GridSelectionAdjustTests: XCTestCase {
    func adjust(_ s: Int, _ e: Int, _ edge: GridSelectionSnap.Edge, _ d: Double, free: Bool = false, precise: Bool = false) -> [Int] {
        let r = GridSelectionSnap.adjust(start: s, end: e, edge: edge, by: d, totalMinutes: 1440, free: free, precise: precise)
        return [r.start, r.end]
    }
    func testEdgesMatchTaskResize() {
        XCTAssertEqual(adjust(540, 570, .bottom, 61), [540, 630])     // 09:00–09:30 → 10:30
        XCTAssertEqual(adjust(540, 570, .top, -32), [510, 570])       // → 08:30
        XCTAssertEqual(adjust(540, 570, .top, 100), [565, 570])       // never shorter than 5 min
        XCTAssertEqual(adjust(540, 570, .bottom, 7, precise: true), [540, 577])
    }
    func testMoveMatchesTaskMove() {
        XCTAssertEqual(adjust(540, 570, .move, 63), [605, 635])        // under an hour: 5-minute grid
        XCTAssertEqual(adjust(540, 630, .move, 50), [585, 675])        // an hour or more: 15-minute grid
        XCTAssertEqual(adjust(540, 570, .move, 7, free: true), [547, 577])
        XCTAssertEqual(adjust(1400, 1430, .move, 120), [1410, 1440])   // stays on the grid
    }
}
