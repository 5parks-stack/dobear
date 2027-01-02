import XCTest

@testable import DoBearCore

final class OpenAtStartPlanTests: XCTestCase {
  typealias P = OpenAtStartPlan
  let t0 = Date(timeIntervalSince1970: 1_800_000_000)
  func at(_ minutes: Double) -> Date { t0.addingTimeInterval(minutes * 60) }
  let link = LaunchItem(name: "course", url: "https://course.org")
  let file = LaunchItem(name: "ch4.pdf", url: "file:///tmp/ch4.pdf", bookmark: Data([1]))

  func block(_ from: Double, _ to: Double, task: TaskItem? = nil, items: [LaunchItem]? = nil) -> Block {
    var b = Block(title: "B", taskId: task?.id, start: at(from), end: at(to))
    b.openAtStart = items
    return b
  }
  func task(items: [LaunchItem]? = nil) -> TaskItem {
    var t = TaskItem(title: "T")
    t.openAtStart = items
    return t
  }
  func due(_ blocks: [Block], tasks: [TaskItem] = [], ledger: P.Ledger = [:], ongoing: P.Ongoing? = nil, now: Date) -> [P.Launch] {
    P.due(blocks: blocks, task: { id in tasks.first { $0.id == id } }, ledger: ledger, ongoing: ongoing, now: now)
  }

  func testLaunchesOnTimeNotBeforeAndStartsFocus() {
    let t = task(items: [file])
    let b = block(0, 60, task: t, items: [link])
    XCTAssertTrue(due([b], tasks: [t], now: at(-0.01)).isEmpty)
    let l = due([b], tasks: [t], now: at(0))
    XCTAssertEqual(l, [P.Launch(blockId: b.id, items: [link, file], startFocus: true)])
  }

  func testOptInOnly() {
    XCTAssertTrue(due([block(0, 60)], now: at(1)).isEmpty)
    XCTAssertTrue(due([block(0, 60, items: [])], now: at(1)).isEmpty)
  }

  func testOncePerOccurrence() {
    let b = block(0, 60, items: [link])
    var ledger: P.Ledger = [:]
    XCTAssertEqual(due([b], ledger: ledger, now: at(0)).count, 1)
    P.record(b, in: &ledger)
    XCTAssertTrue(due([b], ledger: ledger, now: at(0.5)).isEmpty)
    XCTAssertTrue(due([b], ledger: ledger, now: at(30)).isEmpty)
    // Nudged later a little, or earlier: still the same occurrence.
    var moved = b
    moved.start = at(20); moved.end = at(80)
    XCTAssertTrue(due([moved], ledger: ledger, now: at(21)).isEmpty)
    moved.start = at(-30); moved.end = at(40)
    XCTAssertTrue(due([moved], ledger: ledger, now: at(1)).isEmpty)
    // Rescheduled to tomorrow: a new occurrence.
    moved.start = at(24 * 60); moved.end = at(25 * 60)
    XCTAssertEqual(due([moved], ledger: ledger, now: at(24 * 60)).count, 1)
  }

  func testWakeLateStillOpensWhileTimeLeftButNotStale() {
    let b = block(0, 60, items: [link])
    XCTAssertEqual(due([b], now: at(40)).count, 1)  // Woke mid-block.
    XCTAssertEqual(due([b], now: at(55)).count, 1)  // Exactly 5 min left.
    XCTAssertTrue(due([b], now: at(57)).isEmpty)  // Almost over.
    XCTAssertTrue(due([b], now: at(60)).isEmpty)  // Ended.
    XCTAssertTrue(due([b], now: at(240)).isEmpty)  // Woke hours later.
    // Short block: half its length is enough.
    let short = block(0, 4, items: [link])
    XCTAssertEqual(due([short], now: at(1)).count, 1)
    XCTAssertTrue(due([short], now: at(2.5)).isEmpty)
  }

  func testDeletedCompletedOrDoneTaskNeverLaunches() {
    var b = block(0, 60, items: [link])
    b.deletedAt = at(-1)
    XCTAssertTrue(due([b], now: at(1)).isEmpty)
    b.deletedAt = nil; b.completedAt = at(-1)
    XCTAssertTrue(due([b], now: at(1)).isEmpty)

    for mutate: (inout TaskItem) -> Void in [
      { $0.deletedAt = self.at(-5) }, { $0.completedAt = self.at(-5) }, { $0.status = .done }, { $0.skippedFor = UUID() },
    ] {
      var t = task(items: [file])
      mutate(&t)
      let tb = block(0, 60, task: t, items: [link])
      XCTAssertTrue(due([tb], tasks: [t], now: at(1)).isEmpty)
      XCTAssertNil(P.nextStart(blocks: [block(10, 60, task: t, items: [link])], task: { _ in t }, ledger: [:], now: at(1)))
    }
  }

  func testDuplicateItemsOpenOnce() {
    let t = task(items: [file, LaunchItem(name: "course again", url: "https://course.org")])
    let b = block(0, 60, task: t, items: [link, link])
    XCTAssertEqual(P.items(for: b, task: t).map(\.url), ["https://course.org", "file:///tmp/ch4.pdf"])
  }

  func testDedupeKeepsDistinctURLsAndDropsExactDuplicates() {
    func item(_ url: String) -> LaunchItem { LaunchItem(name: url, url: url) }
    let distinct = [
      "https://example.com/Docs/Page", "https://example.com/docs/page",
      "https://example.com/p?token=AbC", "https://example.com/p?token=abc",
      "https://example.com/p#Section", "https://example.com/p#section",
      "file:///tmp/demo/Notes.pdf", "file:///tmp/demo/notes.pdf",
      "https://example.com:8080/p", "https://User@example.com/p",
    ]
    XCTAssertEqual(P.dedupe(distinct.map(item)).map(\.url), distinct)

    // Exact repeats, surrounding spaces, and scheme/host case are the same place.
    let same = ["https://example.com/A?q=B#C", "https://example.com/A?q=B#C", " https://example.com/A?q=B#C ",
                "HTTPS://Example.COM/A?q=B#C"]
    XCTAssertEqual(P.dedupe(same.map(item)).map(\.url), ["https://example.com/A?q=B#C"])
    XCTAssertEqual(P.dedupe([item("file:///tmp/A.pdf"), item("file:///tmp/A.pdf")]).count, 1)
    // The same item listed twice is kept once; empty URLs are not merged with each other.
    let one = item("https://x.org")
    XCTAssertEqual(P.dedupe([one, one]).count, 1)
    XCTAssertEqual(P.dedupe([item(""), item("")]).count, 2)
  }

  func testOngoingFocusIsPreserved() {
    let other = P.Ongoing(blockId: UUID(), taskId: UUID())
    let b = block(0, 60, items: [link])
    // Another task's session: held back and not consumed.
    XCTAssertTrue(due([b], ongoing: other, now: at(1)).isEmpty)
    // Once it ends, the block launches if still fresh.
    XCTAssertEqual(due([b], ongoing: nil, now: at(30)).first?.startFocus, true)
    // Session already for this block (started by hand): open files, no second session.
    XCTAssertEqual(due([b], ongoing: .init(blockId: b.id, taskId: nil), now: at(1)), [P.Launch(blockId: b.id, items: [link], startFocus: false)])
    // Same task continuing into its next block: only the block's own items, no new session.
    let t = task(items: [file])
    let next = block(0, 60, task: t, items: [link])
    XCTAssertEqual(
      due([next], tasks: [t], ongoing: .init(blockId: UUID(), taskId: t.id), now: at(0)),
      [P.Launch(blockId: next.id, items: [link], startFocus: false)])
  }

  func testOverlappingBlocksStartOneSession() {
    let a = block(0, 60, items: [link])
    let b = block(0, 30, items: [file])
    let l = due([b, a], now: at(0))
    XCTAssertEqual(l.count, 1)
    XCTAssertTrue(l[0].startFocus)
    // Same task overlapping: the second opens its items without a session.
    let t = task()
    let c = block(0, 60, task: t, items: [link]), d = block(1, 30, task: t, items: [file])
    let l2 = due([d, c], tasks: [t], now: at(2))
    XCTAssertEqual(l2.map(\.blockId), [c.id, d.id])
    XCTAssertEqual(l2.map(\.startFocus), [true, false])
  }

  func testNextStartForOnTimeTimer() {
    let a = block(10, 60, items: [link]), b = block(5, 6), c = block(30, 60, items: [link])
    XCTAssertEqual(P.nextStart(blocks: [c, b, a], task: { _ in nil }, ledger: [:], now: at(0)), at(10))
    var ledger: P.Ledger = [:]
    P.record(a, in: &ledger)
    XCTAssertEqual(P.nextStart(blocks: [c, b, a], task: { _ in nil }, ledger: ledger, now: at(0)), at(30))
    XCTAssertNil(P.nextStart(blocks: [c, a], task: { _ in nil }, ledger: ledger, now: at(30)))
  }

  func testLedgerPruneAndLegacyMigration() {
    let id = UUID()
    let legacy = ["\(id.uuidString)@\(Int(t0.timeIntervalSince1970))": 1.0, "junk": 2.0]
    let ledger = P.migrateLegacy(legacy)
    XCTAssertEqual(ledger, [id: t0])
    let b = Block(id: id, title: "B", start: t0, end: at(60))
    XCTAssertTrue(P.hasFired(b, ledger: ledger))
    XCTAssertEqual(P.prune(ledger, now: at(60)), ledger)
    XCTAssertTrue(P.prune(ledger, now: at(3 * 24 * 60)).isEmpty)
  }
}
