import Foundation

/// Nested task lists (`TaskList.parentId`). Pure functions over the list array; the app persists the result.
/// A parent that is missing or tombstoned is treated as top level, so old or partially synced data still shows.
public enum TaskListTree {
    /// Live lists keyed by id.
    static func live(_ lists: [TaskList]) -> [UUID: TaskList] {
        Dictionary(lists.filter { !$0.isDeleted }.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
    }

    /// The effective parent: nil when the stored parent is missing, deleted, itself, or part of a cycle.
    public static func parent(of id: UUID, in lists: [TaskList]) -> UUID? {
        parent(of: id, byId: live(lists))
    }

    private static func parent(of id: UUID, byId: [UUID: TaskList]) -> UUID? {
        guard let p = byId[id]?.parentId, p != id, byId[p] != nil else { return nil }
        // Walk up; if we come back to `id` the stored data has a cycle, so treat the list as top level.
        var seen: Set<UUID> = [id]
        var cur: UUID? = p
        while let c = cur {
            if !seen.insert(c).inserted { return nil }
            cur = byId[c]?.parentId.flatMap { byId[$0] != nil ? $0 : nil }
        }
        return p
    }

    /// Live children of `parent` (nil = top level), in display order.
    public static func children(of parent: UUID?, in lists: [TaskList]) -> [TaskList] {
        let byId = live(lists)
        return lists.filter { !$0.isDeleted && Self.parent(of: $0.id, byId: byId) == parent }
            .sorted { ($0.order, $0.createdAt) < ($1.order, $1.createdAt) }
    }

    /// Resolve each parent once per traversal, including the fallback for damaged chains.
    private static func childIndex(_ lists: [TaskList]) -> [UUID?: [TaskList]] {
        let byId = live(lists)
        return Dictionary(grouping: lists.filter { !$0.isDeleted }, by: { parent(of: $0.id, byId: byId) })
    }

    /// Every live list under `id` (children, grandchildren, …), not including `id`.
    public static func descendants(of id: UUID, in lists: [TaskList]) -> Set<UUID> {
        var out = Set<UUID>()
        let index = childIndex(lists)
        var queue = [id]
        while let next = queue.popLast() {
            for c in index[next] ?? [] where out.insert(c.id).inserted { queue.append(c.id) }
        }
        return out
    }

    /// Whether `child` may move under `parent` (nil = top level). Never into itself or one of its own descendants.
    public static func canNest(_ child: UUID, under parent: UUID?, in lists: [TaskList]) -> Bool {
        let byId = live(lists)
        guard byId[child] != nil else { return false }
        guard let parent else { return true }
        guard parent != child, byId[parent] != nil else { return false }
        return !descendants(of: child, in: lists).contains(parent)
    }

    /// Moves `child` under `parent` (appended last among its new siblings). nil when the move would make a cycle.
    public static func nest(_ child: UUID, under parent: UUID?, in lists: [TaskList], now: Date = Date()) -> [TaskList]? {
        guard canNest(child, under: parent, in: lists) else { return nil }
        let siblings = children(of: parent, in: lists).filter { $0.id != child }
        var out = lists
        guard let i = out.firstIndex(where: { $0.id == child }) else { return nil }
        out[i].parentId = parent
        out[i].order = (siblings.map(\.order).max() ?? -1) + 1
        out[i].updatedAt = now
        return out
    }

    /// Moves a list up or down among its siblings.
    public static func move(_ id: UUID, by delta: Int, in lists: [TaskList], now: Date = Date()) -> [TaskList] {
        var siblings = children(of: parent(of: id, in: lists), in: lists)
        guard let i = siblings.firstIndex(where: { $0.id == id }) else { return lists }
        let j = min(max(0, i + delta), siblings.count - 1)
        guard i != j else { return lists }
        siblings.swapAt(i, j)
        var out = lists
        for (n, l) in siblings.enumerated() {
            if let k = out.firstIndex(where: { $0.id == l.id }), out[k].order != n { out[k].order = n; out[k].updatedAt = now }
        }
        return out
    }

    /// Tombstones a list. Its sub-lists move up to the deleted list's parent (keeping their order after its siblings),
    /// and its tasks move to that parent too (nil = Inbox).
    public static func delete(_ id: UUID, lists: [TaskList], tasks: [TaskItem], now: Date = Date()) -> (lists: [TaskList], tasks: [TaskItem]) {
        guard lists.contains(where: { $0.id == id && !$0.isDeleted }) else { return (lists, tasks) }
        let newParent = parent(of: id, in: lists)
        let kids = children(of: id, in: lists)
        var base = (children(of: newParent, in: lists).map(\.order).max() ?? -1) + 1
        var out = lists
        for k in kids {
            if let i = out.firstIndex(where: { $0.id == k.id }) {
                out[i].parentId = newParent; out[i].order = base; out[i].updatedAt = now
                base += 1
            }
        }
        if let i = out.firstIndex(where: { $0.id == id }) { out[i].deletedAt = now; out[i].updatedAt = now }
        var ts = tasks
        for i in ts.indices where ts[i].listId == id { ts[i].listId = newParent; ts[i].updatedAt = now }
        return (out, ts)
    }

    /// Depth-first display order with depth, skipping the children of collapsed lists.
    public static func flattened(_ lists: [TaskList], collapsed: Set<UUID> = []) -> [(list: TaskList, depth: Int, hasChildren: Bool)] {
        var out: [(TaskList, Int, Bool)] = []
        let index = childIndex(lists).mapValues { siblings in
            siblings.sorted { ($0.order, $0.createdAt) < ($1.order, $1.createdAt) }
        }
        var stack = (index[nil] ?? []).reversed().map { ($0, 0) }
        while let (list, depth) = stack.popLast() {
            let kids = index[list.id] ?? []
            out.append((list, depth, !kids.isEmpty))
            if !collapsed.contains(list.id) {
                for child in kids.reversed() { stack.append((child, depth + 1)) }
            }
        }
        return out
    }

    /// "Uni › Maths" path for menus.
    public static func path(_ id: UUID, in lists: [TaskList]) -> String {
        let byId = live(lists)
        var names: [String] = []
        var cur: UUID? = id
        var seen = Set<UUID>()
        while let c = cur, let l = byId[c], seen.insert(c).inserted {
            names.insert(l.name, at: 0)
            cur = parent(of: c, in: lists)
        }
        return names.joined(separator: " › ")
    }
}
