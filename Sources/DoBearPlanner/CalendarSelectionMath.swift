import CoreGraphics
import Foundation
import DoBearCore

/// Pure logic behind calendar multi-select (marquee, group move, nudge, next free slot) and row swipe actions.
public enum CalendarSelectionMath {
    /// Ids whose tile frame shares any area (or edge) with `rect`. Both are in the same coordinate space.
    /// `containOnly` ids (protected windows, drawn behind everything) count only when the rect fully encloses them.
    public static func hits(rect: CGRect, frames: [String: CGRect], containOnly: Set<String> = []) -> Set<String> {
        let r = rect.standardized
        guard r.width > 0 || r.height > 0 else { return [] }
        var out = Set<String>()
        for (id, frame) in frames {
            let f = frame.standardized
            if containOnly.contains(id) {
                if r.contains(f) { out.insert(id) }
            } else if f.minX <= r.maxX && r.minX <= f.maxX && f.minY <= r.maxY && r.minY <= f.maxY {
                out.insert(id)
            }
        }
        return out
    }

    /// The rectangle spanned by a drag from `a` to `b` (any direction).
    public static func rect(from a: CGPoint, to b: CGPoint) -> CGRect {
        CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
    }

    /// The group-move delta implied by dragging one item from `from` to `to`: whole calendar days plus minutes
    /// of the day, so every member keeps its own clock time shift across days (and DST).
    public static func delta(from: Date, to: Date, calendar: Calendar) -> (days: Int, minutes: Int) {
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: from), to: calendar.startOfDay(for: to)).day ?? 0
        func minuteOfDay(_ d: Date) -> Int {
            let c = calendar.dateComponents([.hour, .minute], from: d)
            return (c.hour ?? 0) * 60 + (c.minute ?? 0)
        }
        return (days, minuteOfDay(to) - minuteOfDay(from))
    }

    /// Shifts one interval by whole days then minutes; the duration never changes.
    public static func shifted(start: Date, end: Date, days: Int, minutes: Int, calendar: Calendar) -> (start: Date, end: Date) {
        let length = end.timeIntervalSince(start)
        let byDay = days == 0 ? start : (calendar.date(byAdding: .day, value: days, to: start) ?? start.addingTimeInterval(Double(days) * 86_400))
        let s = CalendarRange.gridDate(minutes, from: byDay, calendar: calendar)
        return (s, s.addingTimeInterval(length))
    }

    /// Moves every block by the same delta (durations kept). Returns the moved copies, in input order.
    public static func moved(_ blocks: [Block], days: Int, minutes: Int, calendar: Calendar) -> [Block] {
        blocks.map { b in
            var c = b
            let r = shifted(start: b.start, end: b.end, days: days, minutes: minutes, calendar: calendar)
            c.start = r.start
            c.end = r.end
            return c
        }
    }

    public enum Nudge: Sendable { case up, down, left, right }
    /// Arrow-key nudge: up/down ±`step` minutes, left/right ±1 day.
    public static func nudge(_ n: Nudge, step: Int = 5) -> (days: Int, minutes: Int) {
        switch n {
        case .up: return (0, -step)
        case .down: return (0, step)
        case .left: return (-1, 0)
        case .right: return (1, 0)
        }
    }

    /// Snaps a start to `step` minutes (round to nearest), keeping seconds at zero.
    public static func snap(_ date: Date, step: Int, calendar: Calendar) -> Date {
        guard step > 1 else {
            let t = date.timeIntervalSinceReferenceDate
            return Date(timeIntervalSinceReferenceDate: (t / 60).rounded() * 60)
        }
        let day = calendar.startOfDay(for: date)
        let minutes = date.timeIntervalSince(day) / 60
        let snapped = (minutes / Double(step)).rounded() * Double(step)
        return day.addingTimeInterval(snapped * 60)
    }

    // MARK: Group drag membership and tile clicks

    /// The ids a drag of `anchor` carries: the whole selection when the anchor is part of a multi-selection,
    /// otherwise nil (a single-tile drag). Snapshotted when the drag begins, so nothing that touches the live
    /// selection mid-drag (e.g. the tile's tap recognizer firing on the drag's mouse events) can shrink the move.
    public static func groupDragIds(anchor: String, selection: Set<String>) -> Set<String>? {
        selection.count > 1 && selection.contains(anchor) ? selection : nil
    }

    /// What a click on a tile does to the selection.
    public enum TileClick: Equatable, Sendable {
        /// ⌘-click: toggle this tile.
        case toggle
        /// ⇧-click: add this tile.
        case add
        /// The tap belongs to a tile drag (its start or its mouse-up): leave the selection alone.
        case ignore
        /// A plain click: clear the selection and open the tile.
        case clearAndOpen
    }

    /// `dragging`: a tile drag is live, just began or just ended. Checked first: a group drag starts with a
    /// mouse-down on a selected tile, and ⌘ during a drag means "place freely", not "toggle".
    public static func tileClick(command: Bool, shift: Bool, selectable: Bool, dragging: Bool) -> TileClick {
        if dragging { return .ignore }
        if selectable && command { return .toggle }
        if selectable && shift { return .add }
        return .clearAndOpen
    }

    // MARK: Off-screen indicators

    /// What of one day column lies outside the scrolled-into-view band of the grid.
    public struct Offscreen: Equatable, Sendable {
        public var earlier = 0
        public var later = 0
        /// Indices (into the spans passed in) of the hidden items closest to the view on each side.
        public var nearestEarlier: Int?
        public var nearestLater: Int?
        public init(earlier: Int = 0, later: Int = 0, nearestEarlier: Int? = nil, nearestLater: Int? = nil) {
            self.earlier = earlier
            self.later = later
            self.nearestEarlier = nearestEarlier
            self.nearestLater = nearestLater
        }
    }

    /// Counts the item spans (column-local `top`–`bottom`) entirely above `visibleTop` or entirely below
    /// `visibleBottom`. An item that pokes into view at all counts as visible.
    public static func offscreen(spans: [(top: Double, bottom: Double)], visibleTop: Double, visibleBottom: Double, strip: Double = 0) -> Offscreen {
        if strip > 0 {
            // A pill's band hides that much of its edge, so whatever sits wholly behind the band counts too.
            let bare = offscreen(spans: spans, visibleTop: visibleTop, visibleBottom: visibleBottom)
            return offscreen(spans: spans, visibleTop: visibleTop + (bare.earlier > 0 ? strip : 0),
                             visibleBottom: visibleBottom - (bare.later > 0 ? strip : 0))
        }
        var out = Offscreen()
        for (i, s) in spans.enumerated() {
            if s.bottom <= visibleTop {
                out.earlier += 1
                if out.nearestEarlier.map({ s.bottom > spans[$0].bottom }) ?? true { out.nearestEarlier = i }
            } else if s.top >= visibleBottom {
                out.later += 1
                if out.nearestLater.map({ s.top < spans[$0].top }) ?? true { out.nearestLater = i }
            }
        }
        return out
    }

    /// The scroll offset (content y of the viewport's top) that brings `span` (content coordinates) into view with
    /// `margin` to spare: an item above lands near the top, one below near the bottom (its top kept in view when
    /// it's taller than the viewport). Clamped to `minOffset`...`maxOffset`.
    public static func revealOffset(
        span: (top: Double, bottom: Double), above: Bool, viewportHeight: Double, margin: Double = 24,
        minOffset: Double, maxOffset: Double
    ) -> Double {
        let target = above ? span.top - margin : min(span.top - margin, span.bottom + margin - viewportHeight)
        return max(minOffset, min(max(minOffset, maxOffset), target))
    }

    // MARK: Group drag preview

    /// Where the dragged tile of a group lands for a hover/drop at column-local `y`: 5-minute snap (`free`: to the
    /// minute), clamped to the column. The preview and the drop both use this, so they always agree.
    public static func groupDropStart(y: Double, hourHeight: Double, intervalStart: Date, gridMinutes: Int, free: Bool, calendar: Calendar = AppCalendar.current) -> Date {
        guard hourHeight > 0 else { return intervalStart }
        let minutes = DayLayout.snap(minutes: y / hourHeight * 60, step: free ? 1 : 5)
        return CalendarRange.gridDate(min(gridMinutes - 5, max(0, minutes)), from: intervalStart, calendar: calendar)
    }

    /// One visible day column of the time grid: its visible span and its origin in grid (content) coordinates.
    public struct GridColumn: Equatable, Sendable {
        public var interval: DateInterval
        public var origin: CGPoint
        public init(interval: DateInterval, origin: CGPoint) {
            self.interval = interval
            self.origin = origin
        }
    }

    /// The grid-coordinate frame of a tile spanning `start`–`end`, drawn at column-local `x`/`width` in whichever
    /// visible column holds `start`; nil when no shown column does. `inset` matches the tile layout (1 pt for
    /// tiles, 0 for protected bands).
    public static func previewFrame(
        start: Date, end: Date, x: CGFloat, width: CGFloat, columns: [GridColumn], hourHeight: CGFloat, inset: CGFloat = 1, calendar: Calendar = AppCalendar.current
    ) -> CGRect? {
        guard let col = columns.first(where: { start >= $0.interval.start && start < $0.interval.end }) else { return nil }
        let hours = CalendarRange.gridMinutes(from: col.interval.start, to: col.interval.end, calendar: calendar) / 60
        func offset(_ t: Date) -> CGFloat { CGFloat(max(0, min(hours, CalendarRange.gridMinutes(from: col.interval.start, to: t, calendar: calendar) / 60))) * hourHeight }
        let top = offset(start), bottom = offset(end)
        return CGRect(
            x: col.origin.x + x, y: col.origin.y + top + inset, width: width, height: max(12, bottom - top - 2 * inset))
    }

    // MARK: Edge auto-scroll and zoom

    /// Signed auto-scroll speed (points per second) for a pointer at `pointerY` in a viewport of `viewportHeight`.
    /// Zero outside the edge bands. The band reaches far enough in that nobody has to touch the screen's edge (where
    /// the Dock appears): the speed starts at `minSpeed`, rises with the square of the depth and is at `maxSpeed`
    /// `full` points short of the edge. A short viewport shrinks the bands so the middle still rests. Negative
    /// scrolls up.
    public static func autoScrollVelocity(
        pointerY: Double, viewportHeight: Double, band: Double = 96, full: Double = 24, maxSpeed: Double = 640,
        minSpeed: Double = 40
    ) -> Double {
        guard viewportHeight > 0, band > 0 else { return 0 }
        let b = min(band, viewportHeight / 4)
        let top = pointerY < viewportHeight / 2
        let distance = top ? pointerY : viewportHeight - pointerY
        guard distance < b else { return 0 }
        let depth = min(1, (b - distance) / (b - min(full, b / 3)))
        let speed = minSpeed + (maxSpeed - minSpeed) * depth * depth
        return top ? -speed : speed
    }

    /// Whether the pointer of one drag is asking for an edge scroll. Being inside a band is not enough: a drag that
    /// starts there waits until the pointer moves towards that edge, and moving back away stops it at once. Keep one
    /// per drag and give it every pointer position.
    public struct EdgeScrollIntent: Equatable, Sendable {
        private var seen = false
        private var engaged = false
        /// -1 in the top band, 1 in the bottom one, 0 between them.
        private var side = 0.0
        /// The furthest point towards the edge while scrolling; the furthest back while waiting.
        private var reference = 0.0
        public init() {}

        /// The speed for the pointer now at `pointerY`; `slack` is how far a movement must be to count.
        public mutating func velocity(pointerY: Double, viewportHeight: Double, slack: Double = 3) -> Double {
            let speed = CalendarSelectionMath.autoScrollVelocity(pointerY: pointerY, viewportHeight: viewportHeight)
            let now = speed < 0 ? -1.0 : speed > 0 ? 1.0 : 0
            defer { seen = true }
            guard now != 0 else {
                side = 0
                engaged = false
                return 0
            }
            if now != side {
                // Coming in from elsewhere in the grid is a move towards the edge; starting here is not.
                side = now
                engaged = seen
                reference = pointerY
            } else {
                let towards = (pointerY - reference) * side
                if engaged {
                    if towards <= -slack { engaged = false }
                    if towards > 0 || !engaged { reference = pointerY }
                } else {
                    if towards >= slack { engaged = true }
                    if towards < 0 || engaged { reference = pointerY }
                }
            }
            return engaged ? speed : 0
        }
    }

    /// The scroll offset after `dt` seconds at `velocity`, clamped to the scrollable range.
    public static func scrolled(offset: Double, velocity: Double, dt: Double, minOffset: Double, maxOffset: Double) -> Double {
        min(max(minOffset, maxOffset), max(minOffset, offset + velocity * dt))
    }

    /// A viewport point (relative to the visible top) in content coordinates for a scroll `offset`.
    public static func contentPoint(viewport p: CGPoint, offset: Double) -> CGPoint { CGPoint(x: p.x, y: p.y + CGFloat(offset)) }

    /// The marquee rect from a content-space `anchor` to the pointer at `viewport` with the grid scrolled to
    /// `offset`: it keeps growing as the grid scrolls under a still pointer.
    public static func marqueeRect(anchor: CGPoint, pointerViewport: CGPoint, offset: Double) -> CGRect {
        rect(from: anchor, to: contentPoint(viewport: pointerViewport, offset: offset))
    }

    /// The scroll offset that keeps the time under the pointer fixed when the hour height changes from `oldHeight`
    /// to `newHeight`. `gridTop` is the content y of the first visible hour; `pointerY` is in the viewport.
    public static func zoomedOffset(offset: Double, pointerY: Double, gridTop: Double, oldHeight: Double, newHeight: Double) -> Double {
        guard oldHeight > 0 else { return offset }
        let hours = (pointerY + offset - gridTop) / oldHeight
        return gridTop + hours * newHeight - pointerY
    }

    /// "Move to next free slot": each block (in start order) lands whole in the earliest free gap at or after
    /// `input.now`, using the planner's free time (work hours, events, other blocks, buffer). Durations are
    /// unchanged; blocks placed earlier in the batch count as busy for the next. Unplaceable blocks are omitted, and the
    /// time they keep is busy for the rest.
    public static func nextFreeSlots(for blocks: [Block], input: PlanningInput, searchDays: Int = 14) -> [UUID: Date] {
        var moving = blocks.filter { !$0.kind.isReservation && $0.duration > 0 }
        while true {
            let slots = slots(for: moving, input: input, searchDays: searchDays)
            if slots.count == moving.count { return slots }
            moving.removeAll { slots[$0.id] == nil }
        }
    }

    private static func slots(for blocks: [Block], input original: PlanningInput, searchDays: Int) -> [UUID: Date] {
        let moving = Set(blocks.map(\.id))
        var input = original
        input.blocks = original.blocks.filter { !moving.contains($0.id) && !$0.isDeleted }
        input.interval = DateInterval(
            start: original.now,
            end: original.calendar.date(byAdding: .day, value: max(1, searchDays), to: original.now) ?? original.now.addingTimeInterval(86_400 * 14))
        func roundUp(_ d: Date) -> Date {
            let t = d.timeIntervalSinceReferenceDate
            return Date(timeIntervalSinceReferenceDate: (t / 300).rounded(.up) * 300)
        }
        var out: [UUID: Date] = [:]
        for block in blocks.sorted(by: { ($0.start, $0.id.uuidString) < ($1.start, $1.id.uuidString) }) {
            let need = block.duration
            let slot = ProtectedWindows.openings(for: block, input: input).lazy.compactMap { g -> Date? in
                let s = roundUp(g.start)
                if s.addingTimeInterval(need) <= g.end { return s }
                return g.start.addingTimeInterval(need) <= g.end ? g.start : nil
            }.first
            guard let start = slot else { continue }
            out[block.id] = start
            var placed = block
            placed.start = start
            placed.end = start.addingTimeInterval(need)
            input.blocks.append(placed)
        }
        return out
    }
}

/// Pure math for a row's horizontal swipe (Reminders-style).
public enum SwipeMath {
    public enum Outcome: Equatable, Sendable { case close, openLeading, openTrailing, fullLeading, fullTrailing }

    /// Rubber band beyond `limit`: the overshoot is damped, so the row keeps moving but ever more slowly.
    public static func rubberBand(_ offset: Double, limit: Double, coefficient: Double = 0.55) -> Double {
        let mag = abs(offset)
        guard mag > limit, limit >= 0 else { return offset }
        let over = mag - limit
        let dim = max(1, limit)
        let damped = (1 - 1 / (over * coefficient / dim + 1)) * dim
        return (offset < 0 ? -1 : 1) * (limit + damped)
    }

    /// Where a released swipe settles. `leadingWidth`/`trailingWidth` are the revealed button widths (0 = none);
    /// `full` is the distance past which the edge action commits.
    public static func outcome(offset: Double, leadingWidth: Double, trailingWidth: Double, full: Double) -> Outcome {
        if offset > 0 && leadingWidth > 0 {
            if offset >= full { return .fullLeading }
            return offset >= leadingWidth * 0.5 ? .openLeading : .close
        }
        if offset < 0 && trailingWidth > 0 {
            if -offset >= full { return .fullTrailing }
            return -offset >= trailingWidth * 0.5 ? .openTrailing : .close
        }
        return .close
    }

    /// Axis lock at gesture start: horizontal only when |dx| clearly beats |dy|.
    public static func isHorizontal(dx: Double, dy: Double) -> Bool { abs(dx) > abs(dy) && abs(dx) >= 1 }
}
