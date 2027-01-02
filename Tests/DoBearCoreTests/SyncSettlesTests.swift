import XCTest
@testable import DoBearCore

/// Random edits on both sides of the Reminders and Notes syncs. After the edits stop, a sync must soon have nothing
/// left to write (each write wakes the next sync), and both sides must agree.
final class SyncSettlesTests: XCTestCase {
    private struct Seeded: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    /// The steps of `EventKitRemindersService.merge` over an in-memory list. Reminders keeps whole seconds.
    private final class List {
        var rows: [(task: TaskItem, owner: UUID?)] = []
        var history = ReminderDeletionHistory()
        var review = SyncDeletionReview()
        var writes = 0, held = false
        private var made = 0

        func add(_ title: String, now: Date, owner: UUID? = nil) -> Int {
            made += 1
            rows.append((TaskItem(title: title, reminderId: "r\(made)", now: now), owner))
            return rows.count - 1
        }

        func sync(_ tasks: [TaskItem], now: Date) throws -> [TaskItem] {
            let remote = rows.map { ReminderMerge.Remote(task: $0.task, owner: $0.owner) }
            let local = history.unlinkDeleted(tasks, list: "l")
            let parts = PartReminderSync(tasks: local, remote: remote)
            writes = 0
            if parts.suspendsSync(remote: remote) { return tasks }
            var plan = try ReminderMerge.plan(local: parts.outbound, now: now, review: review) { remote }
            parts.reconcile(&plan, remote: remote, now: now, writable: true)
            writes = plan.writes.count + plan.deletes.count
            rows.removeAll { plan.deletes.contains($0.task.reminderId!) }
            for i in plan.writes {
                let task = plan.tasks[i]
                let at = rows.firstIndex { $0.task.reminderId == task.reminderId } ?? add(task.title, now: now, owner: task.id)
                rows[at].task.title = task.title
                rows[at].task.notes = task.notes
                rows[at].task.dueDate = task.dueDate.map { Date(timeIntervalSince1970: $0.timeIntervalSince1970.rounded(.down)) }
                rows[at].task.completedAt = task.completedAt.map { Date(timeIntervalSince1970: $0.timeIntervalSince1970.rounded(.down)) }
                rows[at].task.updatedAt = now
                plan.tasks[i].reminderId = rows[at].task.reminderId
                plan.tasks[i].reminderSyncBase = ReminderSyncBase(local: plan.tasks[i], remote: rows[at].task)
            }
            history.committed(plan.deletes, outbound: parts.outbound, remote: remote, list: "l")
            review = plan.review
            held = !review.pending.isEmpty
            if held { review.resolve(allow: true) }
            return history.unlinkDeleted(parts.collapse(plan.tasks, now: now), list: "l")
        }
    }

    @MainActor func testReminders() throws {
        for seed in UInt64(1)...300 {
            var rng = Seeded(state: seed)
            var clock = Date(timeIntervalSince1970: 1_800_000_000.25)
            let list = List()
            let store = DataStore(fileURL: FileManager.default.temporaryDirectory.appendingPathComponent("ss-\(seed).json"), buildTag: nil)
            var tasks = [TaskItem(title: "Anchor", now: clock)]
            func through(_ sent: [TaskItem], _ got: [TaskItem]) -> [TaskItem] {
                let was = Dictionary(uniqueKeysWithValues: sent.map { ($0.id, $0) }), by = Dictionary(uniqueKeysWithValues: got.map { ($0.id, $0) })
                let now = store.data.tasks
                var next = now.map { t in was[t.id].flatMap { o in by[t.id].map { ReminderMerge.applying($0, to: t, since: o) } } ?? t }
                next += got.filter { was[$0.id] == nil }
                if next != now { store.mutate(undoable: false) { $0.tasks = next } }
                return store.data.tasks
            }
            func put(_ t: [TaskItem]) -> [TaskItem] { if t != store.data.tasks { store.mutate { $0.tasks = t } }; return store.data.tasks }
            var log: [String] = []
            for step in 0..<40 {
                clock += Double(Int.random(in: 1...900, using: &rng)) + 0.37
                let live = tasks.indices.filter { !tasks[$0].isDeleted }
                let word = "w\(step)"
                func say(_ s: String) { log.append("\(step) \(s)") }
                switch Int.random(in: 0..<16, using: &rng) {
                case 0: tasks.append(TaskItem(title: "New \(word)", now: clock)); say("add")
                case 1: if let i = live.randomElement(using: &rng) { tasks[i].title = "L \(word)"; tasks[i].updatedAt = clock; say("title \(i)") }
                case 2: if let i = live.randomElement(using: &rng) { tasks[i].notes = "Note \(word)\n\nmore"; tasks[i].updatedAt = clock; say("notes \(i)") }
                case 3: if let i = live.randomElement(using: &rng) { tasks[i].dueDate = Bool.random(using: &rng) ? clock + 86400.5 : nil; tasks[i].updatedAt = clock; say("due \(i)") }
                case 4: if let i = live.randomElement(using: &rng) {
                    let done = tasks[i].isDone
                    tasks[i].completedAt = done ? nil : clock
                    for p in tasks[i].subtasks.indices where !done { TaskParts.setDone(&tasks[i].subtasks[p], true, now: clock) }
                    tasks[i].updatedAt = clock; say("tick \(i) \(!done)")
                }
                case 5: if let i = live.dropFirst().randomElement(using: &rng) { tasks[i].deletedAt = clock; tasks[i].updatedAt = clock; say("delete \(i)") }
                case 6: if let i = live.randomElement(using: &rng), !tasks[i].isDone { tasks[i].subtasks.append(Subtask(title: "Part \(word)")); tasks[i].updatedAt = clock; say("part \(i)") }
                case 7: if let i = live.randomElement(using: &rng), let p = tasks[i].subtasks.indices.randomElement(using: &rng) {
                    TaskParts.setDone(&tasks[i].subtasks[p], !tasks[i].subtasks[p].isDone, now: clock)
                    TaskParts.updateParent(&tasks[i], now: clock); tasks[i].updatedAt = clock; say("part tick \(i)")
                }
                case 8: _ = list.add("Remote \(word)", now: clock); say("r add")
                case 9: if let r = list.rows.indices.randomElement(using: &rng) { list.rows[r].task.title = "R \(word)"; list.rows[r].task.updatedAt = clock; say("r title \(r)") }
                case 10: if let r = list.rows.indices.randomElement(using: &rng) {
                    list.rows[r].task.completedAt = list.rows[r].task.isDone ? nil : clock; list.rows[r].task.updatedAt = clock; say("r tick \(r)")
                }
                case 11: if list.rows.count > 1, let r = list.rows.indices.randomElement(using: &rng) { list.rows.remove(at: r); say("r delete \(r)") }
                case 12: if let i = live.randomElement(using: &rng), let p = tasks[i].subtasks.indices.randomElement(using: &rng) {
                    let before = tasks[i]
                    tasks[i].subtasks.remove(at: p)
                    TaskParts.reconcile(&tasks[i], before: before, now: clock); tasks[i].updatedAt = clock; say("part removed \(i)")
                }
                default: tasks = put(tasks); tasks = through(tasks, try list.sync(tasks, now: clock)); say("sync")
                }
            }
            var passes = 0
            for _ in 0..<12 {
                clock += 5
                tasks = put(tasks); let before = tasks
                tasks = put(tasks); tasks = through(tasks, try list.sync(tasks, now: clock))
                passes += 1
                if list.writes == 0, !list.held, before == tasks { break }
            }
            XCTAssertLessThan(passes, 8, "seed \(seed) still writing after \(passes) syncs: \(log)")
            // An empty list with linked tasks is taken as a failed read: nothing is changed.
            if list.rows.isEmpty { continue }
            let rows = Dictionary(list.rows.map { ($0.task.reminderId!, $0.task) }, uniquingKeysWith: { a, _ in a })
            for task in tasks where !task.isDeleted {
                guard let row = task.reminderId.flatMap({ rows[$0] }) else { XCTFail("seed \(seed) no reminder for \(task.title): \(log)"); continue }
                XCTAssertEqual(row.title, task.title, "seed \(seed)")
                XCTAssertEqual(row.isDone, task.isDone, "seed \(seed) \(task.title): \(log)")
            }
            XCTAssertEqual(Set(tasks.map(\.id)).count, tasks.count, "seed \(seed) a task twice")
            let links = tasks.filter { !$0.isDeleted }.compactMap(\.reminderId)
            XCTAssertEqual(Set(links).count, links.count, "seed \(seed) two tasks share a reminder")
        }
    }

    private final class Folder: AppleNotesService, @unchecked Sendable {
        var notes: [AppleNote] = []
        var clock = Date.distantPast
        var writes = 0
        private var made = 0
        func automationAccess(ask: Bool) -> AccessState { .granted }
        func fetchNotes() throws -> [AppleNote] { notes }
        /// Notes keeps its own HTML, and its own modification time.
        private func kept(_ text: String) -> String { NotesText.markdown(fromHTML: NotesText.html(fromMarkdown: text)) }
        func createNote(text: String) throws -> AppleNote {
            made += 1; writes += 1
            notes.append(AppleNote(id: "n\(made)", text: kept(text), modifiedAt: clock + 2))
            return notes[notes.count - 1]
        }
        func updateNote(id: String, text: String) throws -> AppleNote {
            writes += 1
            guard let i = notes.firstIndex(where: { $0.id == id }) else { throw CocoaError(.fileNoSuchFile) }
            notes[i].text = kept(text); notes[i].modifiedAt = clock + 2
            return notes[i]
        }
        func deleteNote(id: String) throws { writes += 1; notes.removeAll { $0.id == id } }
    }

    func testNotes() throws {
        let texts = ["# Title\n\nBody", "**Bold** and *thin* <b>&amp;", "List\n- a\n- b\n\n\n\nGap", "Plain", "### Small\n1 < 2 && 3 > 2", "- [ ] box\n- [x] done", "😀 emoji\n\u{00A0}space  ", "#tag first\n`code`"]
        for seed in UInt64(1)...300 {
            var rng = Seeded(state: seed)
            let folder = Folder()
            var clock = Date(timeIntervalSince1970: 1_800_000_000)
            var notes: [Note] = [], review = SyncDeletionReview(), held = false, log: [String] = []
            func sync() throws {
                folder.clock = clock; folder.writes = 0
                let result = try NotesMerge.run(service: folder, local: notes, now: clock, review: review)
                notes = result.notes; review = result.review
                held = !review.pending.isEmpty
                if held { review.resolve(allow: true) }
            }
            for step in 0..<40 {
                clock += Double(Int.random(in: 5...900, using: &rng))
                let text = texts.randomElement(using: &rng)! + " \(step)"
                let live = notes.indices.filter { !notes[$0].isDeleted }
                switch Int.random(in: 0..<9, using: &rng) {
                case 0: notes.append(Note(text: text, now: clock)); log.append("add")
                case 1, 2: if let i = live.randomElement(using: &rng) { notes[i].text = text; notes[i].updatedAt = clock; log.append("edit \(i)") }
                case 3: if let i = live.randomElement(using: &rng) { notes[i].deletedAt = clock; notes[i].updatedAt = clock; log.append("delete \(i)") }
                case 4: if let i = folder.notes.indices.randomElement(using: &rng) { folder.notes[i].text = text; folder.notes[i].modifiedAt = clock; log.append("n edit \(i)") }
                case 5: if folder.notes.count > 1 { folder.notes.remove(at: Int.random(in: 0..<folder.notes.count, using: &rng)); log.append("n delete") }
                case 6: folder.clock = clock; _ = try folder.createNote(text: text); log.append("n add")
                default: try sync(); log.append("sync")
                }
            }
            var passes = 0
            for _ in 0..<12 {
                clock += 5
                let before = notes
                try sync(); passes += 1
                if folder.writes == 0, !held, before == notes { break }
            }
            XCTAssertLessThan(passes, 8, "seed \(seed) \(log)")
            let kept = Dictionary(folder.notes.map { ($0.id, $0.text) }, uniquingKeysWith: { a, _ in a })
            for note in notes where !note.isDeleted {
                guard let text = note.appleNoteId.flatMap({ kept[$0] }) else {
                    if !folder.notes.isEmpty { XCTFail("seed \(seed) not in Notes: \(note.text) \(log)") }
                    continue
                }
                XCTAssertEqual(NotesMerge.normalized(text), NotesMerge.normalized(note.text), "seed \(seed) \(log)")
            }
        }
    }
}

extension SyncSettlesTests {
    func testPartTickDoesNotErasePhoneNotes() throws {
        let list = List()
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        var tasks = try list.sync([TaskItem(title: "Flights", notes: "Trip", subtasks: [Subtask(title: "Book")], now: start)], now: start)
        let parent = try XCTUnwrap(list.rows.firstIndex { $0.owner == tasks[0].id })
        list.rows[parent].task.notes = "New address" + "\n\nParts\n○ Book"
        list.rows[parent].task.updatedAt = start + 10
        TaskParts.setDone(&tasks[0].subtasks[0], true, now: start + 20)
        TaskParts.updateParent(&tasks[0], now: start + 20)
        tasks[0].updatedAt = start + 20
        tasks = try list.sync(tasks, now: start + 30)
        XCTAssertEqual(tasks[0].notes, "New address")
        XCTAssertTrue(tasks[0].isDone)
        XCTAssertEqual(list.rows[parent].task.notes, "New address\n\nParts\n✓ Book")
        _ = try list.sync(tasks, now: start + 40)
        XCTAssertEqual(list.writes, 0)
    }
}

/// The other app did the work, but its answer never came: Notes took too long, or DoBear was quit during the sync.
extension SyncSettlesTests {
    private final class Slow: AppleNotesService, @unchecked Sendable {
        var notes: [AppleNote] = [], clock = Date.distantPast, made = 0
        var fails: () -> Int = { 0 }  // 1: nothing happened, 2: it happened and the answer was lost
        func automationAccess(ask: Bool) -> AccessState { .granted }
        func fetchNotes() throws -> [AppleNote] { if fails() == 1 { throw CocoaError(.fileReadUnknown) }; return notes }
        private func act<T>(_ work: () throws -> T) throws -> T {
            let how = fails()
            if how == 1 { throw CocoaError(.fileWriteUnknown) }
            let out = try work()
            if how == 2 { throw CocoaError(.fileWriteUnknown) }
            return out
        }
        func createNote(text: String) throws -> AppleNote { try act { made += 1; notes.append(AppleNote(id: "n\(made)", text: text, modifiedAt: clock)); return notes[notes.count - 1] } }
        func updateNote(id: String, text: String) throws -> AppleNote {
            try act {
                guard let i = notes.firstIndex(where: { $0.id == id }) else { throw CocoaError(.fileNoSuchFile) }
                notes[i].text = text; notes[i].modifiedAt = clock; return notes[i]
            }
        }
        func deleteNote(id: String) throws { try act { notes.removeAll { $0.id == id } } }
    }

    func testANoteMadeWithoutAnAnswerIsNotMadeTwice() throws {
        let service = Slow(), now = Date(timeIntervalSince1970: 1_800_000_000)
        service.clock = now
        var calls = 0
        service.fails = { calls += 1; return calls == 2 ? 2 : 0 }
        var notes = [Note(text: "Ideas for the trip", now: now - 60)]
        for _ in 0..<3 { notes = try NotesMerge.run(service: service, local: notes, now: now).0 }
        XCTAssertEqual(service.notes.map(\.text), ["Ideas for the trip"])
        XCTAssertEqual(notes.map(\.text), ["Ideas for the trip"])
        XCTAssertEqual(notes[0].appleNoteId, "n1")
    }

    func testNotesWithFailures() throws {
        for seed in UInt64(1)...300 {
            var rng = Seeded(state: seed), quiet = false
            let service = Slow()
            service.fails = { quiet ? 0 : max(0, Int.random(in: -6...2, using: &rng)) }
            var clock = Date(timeIntervalSince1970: 1_800_000_000), notes: [Note] = [], review = SyncDeletionReview(), log: [String] = []
            func sync() {
                service.clock = clock
                guard let r = try? NotesMerge.run(service: service, local: notes, now: clock, review: review) else { log.append("sync failed"); return }
                // Quit before the answer was saved.
                if !quiet && Int.random(in: 0..<6, using: &rng) == 0 { log.append("quit"); review = .init(); return }
                notes = r.notes; review = r.review
                if !review.pending.isEmpty { review.resolve(allow: true) }
                log.append("sync")
            }
            for step in 0..<40 {
                clock += Double(Int.random(in: 5...900, using: &rng))
                let live = notes.indices.filter { !notes[$0].isDeleted }
                switch Int.random(in: 0..<8, using: &rng) {
                case 0: notes.append(Note(text: "Here \(step)", now: clock)); log.append("add \(step)"); sync()
                case 1: if let i = live.randomElement(using: &rng), notes[i].appleNoteId != nil { notes[i].text = "Edit \(step)"; notes[i].updatedAt = clock; log.append("edit \(step)") }
                case 2: if let i = service.notes.indices.randomElement(using: &rng), notes.contains(where: { $0.appleNoteId == service.notes[i].id }) { service.notes[i].text = "There edit \(step)"; service.notes[i].modifiedAt = clock; log.append("n edit \(step)") }
                case 3: service.made += 1; service.notes.append(AppleNote(id: "n\(service.made)", text: "There \(step)", modifiedAt: clock)); log.append("n add \(step)")
                default: sync()
                }
            }
            quiet = true
            for _ in 0..<6 { clock += 5; sync() }
            let here = notes.filter { !$0.isDeleted }.map(\.text).sorted(), there = service.notes.map(\.text).sorted()
            XCTAssertEqual(here, there, "seed \(seed) \(log)")
            XCTAssertEqual(Set(here).count, here.count, "seed \(seed) a note twice: \(here) \(log)")
            if (testRun?.failureCount ?? 0) > 3 { return }
        }
    }

    @MainActor func testRemindersWithLostAnswers() throws {
        for seed in UInt64(1)...300 {
            var rng = Seeded(state: seed), log: [String] = []
            var clock = Date(timeIntervalSince1970: 1_800_000_000.25)
            let list = List()
            var tasks = [TaskItem(title: "Anchor", now: clock)]
            func sync(lose: Bool) throws {
                let got = try list.sync(tasks, now: clock)
                if lose { list.history = .init(); list.review = .init(); log.append("quit"); return }
                tasks = got; log.append("sync")
            }
            for step in 0..<40 {
                clock += Double(Int.random(in: 1...900, using: &rng)) + 0.37
                let live = tasks.indices.filter { !tasks[$0].isDeleted }
                switch Int.random(in: 0..<11, using: &rng) {
                case 0: tasks.append(TaskItem(title: "New \(step)", now: clock)); log.append("add \(step)")
                case 1: if let i = live.randomElement(using: &rng) { tasks[i].title = "L \(step)"; tasks[i].updatedAt = clock; log.append("title \(i) \(step)") }
                case 2: if let i = live.randomElement(using: &rng), !tasks[i].isDone { tasks[i].subtasks.append(Subtask(title: "Part \(step)")); tasks[i].updatedAt = clock; log.append("part \(i) \(step)") }
                case 3: if let i = live.dropFirst().randomElement(using: &rng) { tasks[i].deletedAt = clock; tasks[i].updatedAt = clock; log.append("delete \(i)") }
                case 4: _ = list.add("Remote \(step)", now: clock); log.append("r add \(step)")
                case 5: if let r = list.rows.indices.randomElement(using: &rng) { list.rows[r].task.title = "R \(step)"; list.rows[r].task.updatedAt = clock; log.append("r title \(r) \(step)") }
                case 6: if let r = list.rows.indices.randomElement(using: &rng) { list.rows[r].task.completedAt = list.rows[r].task.isDone ? nil : clock; list.rows[r].task.updatedAt = clock; log.append("r tick \(r)") }
                default: try sync(lose: Int.random(in: 0..<3, using: &rng) == 0)
                }
            }
            for _ in 0..<8 { clock += 5; try sync(lose: false) }
            if list.rows.isEmpty { continue }
            let here = tasks.filter { !$0.isDeleted }
            XCTAssertEqual(Set(here.map(\.title)).count, here.count, "seed \(seed) a task twice: \(here.map(\.title)) \(log)")
            XCTAssertEqual(Set(list.rows.map(\.task.title)).count, list.rows.count, "seed \(seed) a reminder twice: \(list.rows.map(\.task.title)) \(log)")
            let rows = Dictionary(list.rows.map { ($0.task.reminderId!, $0.task) }, uniquingKeysWith: { a, _ in a })
            for t in here where t.reminderId.flatMap({ rows[$0] })?.title != t.title { XCTFail("seed \(seed) \(t.title) is \(t.reminderId.flatMap { rows[$0] }?.title ?? "missing") in Reminders: \(log)") }
            if (testRun?.failureCount ?? 0) > 3 { return }
        }
    }
}
