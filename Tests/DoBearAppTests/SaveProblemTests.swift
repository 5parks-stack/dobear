import AppKit
import DoBearCore
import XCTest

@testable import DoBear

/// A save that fails is shown until one works, and quitting asks first.
@MainActor final class SaveProblemTests: XCTestCase {
  private var folder: URL!
  override func setUp() async throws {
    folder = FileManager.default.temporaryDirectory.appendingPathComponent("dobear-save-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  }
  override func tearDown() async throws {
    lock(false)
    try? FileManager.default.removeItem(at: folder)
  }
  /// A folder that can't be written to stands in for a full disk.
  private func lock(_ on: Bool) {
    try? FileManager.default.setAttributes([.posixPermissions: on ? 0o500 : 0o700], ofItemAtPath: folder.path)
  }
  private func saved() -> [String] { DataStore(fileURL: folder.appendingPathComponent("store.json"), buildTag: nil).tasks.map(\.title) }

  func testAFailedSaveIsShownUntilOneWorks() async throws {
    let store = DataStore(fileURL: folder.appendingPathComponent("store.json"), buildTag: nil)
    store.mutate { $0.tasks = [TaskItem(title: "Before")] }
    store.saveNow()
    XCTAssertNil(store.saveProblem)
    lock(true)
    store.mutate { $0.tasks.append(TaskItem(title: "After")) }
    try await Task.sleep(for: .seconds(1))
    XCTAssertEqual(store.saveProblem, "DoBear can’t save your changes", "the ordinary background save reports it")
    XCTAssertEqual(saved(), ["Before"], "the last good file is untouched")
    lock(false)
    store.saveNow()
    XCTAssertNil(store.saveProblem)
    XCTAssertEqual(saved(), ["Before", "After"])
  }

  func testQuittingAsksOnlyWhenTheSaveFails() {
    let store = DataStore(fileURL: folder.appendingPathComponent("store.json"), buildTag: nil)
    store.mutate { $0.tasks = [TaskItem(title: "Essay")] }
    var asked = 0
    func quit(_ answer: NSApplication.ModalResponse, copied: Bool = false) -> Bool {
      SaveProblem.mayQuit(store, ask: { _ in asked += 1; return asked > 5 ? .alertFirstButtonReturn : answer }, copy: { _ in copied })
    }
    XCTAssertTrue(quit(.alertFirstButtonReturn)); XCTAssertEqual(asked, 0)
    lock(true)
    XCTAssertFalse(quit(.alertFirstButtonReturn), "Keep DoBear open")
    XCTAssertTrue(quit(.alertSecondButtonReturn, copied: true), "a copy was saved")
    XCTAssertTrue(quit(.alertThirdButtonReturn), "quit anyway")
    asked = 0
    XCTAssertFalse(quit(.alertSecondButtonReturn, copied: false), "a cancelled copy asks again")
    XCTAssertGreaterThan(asked, 1)
  }
}
