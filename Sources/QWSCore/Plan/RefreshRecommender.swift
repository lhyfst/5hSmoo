import Foundation

public struct RefreshRecommendation: Equatable, Sendable {
    /// Empty = "no early opening needed": doing nothing is expected to work as well (natural use baseline).
    public var refreshTimes: [LocalTime]
    /// Work blocks the recommendation was computed for (given, or inferred from habits).
    public var workBlocks: [FocusBlock]
    /// Blocks that get a refresh in their middle half.
    public var blocksRefreshedMidway: Int
    /// −(expected interrupted minutes per day, robust mix of scenarios).
    public var score: Double
    /// Expected interrupted minutes per day without any early opening (same scenario mix), for explanations.
    public var naturalInterrupted: Double = 0
    /// App requests per day in the main scenario.
    public var requestsPerDay: Int = 0

    public var anchorTimes: [LocalTime] { RefreshProfile(name: "x", refreshTimes: refreshTimes).anchorTimes }
}

/// Picks refresh times for the given work blocks.
///
/// Candidates: every set of 1–4 refresh times on the 30-minute grid whose gaps are all at least 5 hours, the gap
/// across midnight included (not only contiguous 5-hour chains: review 12-26 found cross-midnight and wider-gap
/// sets that interrupt less), plus "do nothing" as the baseline.
///
/// Each candidate is scored by a small day model that lets the user's own first use start a window (so an
/// unreachable refresh scores nothing), lets the app open at `refresh − 5 h` like the `targets` strategy and serves
/// each target at most once (same rule as the executor). The score mixes scenarios so a set that only works on the
/// ideal day does not win: heavy use (a window lasts 3 h of work, weight 2), heavier (2 h) and lighter (4 h) use,
/// and skipping each block in turn (together weight 1).
///
/// Ranking: fewest interrupted minutes (the scenario-mix average, rounded to 5), then fewest refreshes outside work
/// time, then the refreshes that actually happen closest to block midpoints, then target-vs-actual agreement
/// (minutes between a target and the nearest real refresh, in 15-minute steps), then fewest app requests.
/// "Do nothing" wins ties, so a day that needs no help gets none.
///
/// Speed: all candidates are scored on a 30-minute grid with the same scenario mix; the best 60 are re-scored on a
/// 5-minute grid with every scenario.
public enum RefreshRecommender {
    public static let step = 30
    /// Assumed heavy use: a full window lasts this many hours of continuous work.
    public static let heavyHours = 3.0
    static let maxRefreshes = 4
    static let finalists = 60

    /// Value of refreshing at `minute` for one block: 1 at the midpoint, falling to 0 at the edges.
    static func value(_ minute: Int, in block: FocusBlock) -> Double {
        let a = block.start.minuteOfDay, b = block.end.minuteOfDay
        guard minute > a, minute < b else { return 0 }
        let half = Double(b - a) / 2
        return max(0, 1 - abs(Double(minute) - Double(a + b) / 2) / half)
    }

    /// All valid refresh sets (sorted minutes), 1…`maxRefreshes` points, gaps ≥ 5 h including across midnight.
    static func candidates() -> [[Int]] {
        let w = RefreshProfile.windowMinutes
        var out: [[Int]] = []
        func extend(_ current: [Int]) {
            if !current.isEmpty, current.count == 1 || current[0] + 1440 - current[current.count - 1] >= w { out.append(current) }
            guard current.count < maxRefreshes else { return }
            let from = current.last.map { $0 + w } ?? 0
            for t in stride(from: from, to: 1440, by: step) { extend(current + [t]) }
        }
        extend([])
        return out
    }

    public static func recommend(blocks rawBlocks: [FocusBlock]) -> RefreshRecommendation? {
        let blocks = FocusBlock.mergeOverlapping(rawBlocks).filter { $0.lengthMinutes >= step }
        guard !blocks.isEmpty else { return nil }
        let scenarios = Scenarios(blocks: blocks)

        // Screening: the same scenario mix on a coarse grid (screening on the main scenario alone let single-point
        // sets that tie there crowd out relay chains that are better on other days).
        struct Ranked { var times: [Int]; var robust: Double; var requests: Int; var outside: Int; var closeness: Double; var drift: Int }
        func rank(_ times: [Int], with s: Scenarios) -> Ranked {
            let (robust, requests) = s.score(times)
            let outside = times.filter { t in !blocks.contains { t >= $0.start.minuteOfDay && t <= $0.end.minuteOfDay } }.count
            // Closeness of the refreshes that actually happen in the main scenario, not of the nominal targets
            // (a target whose anchor the user's own use pre-empts refreshes at a different time).
            let real = s.main.run(targets: times).refreshes
            let closeness = blocks.map { b in (real.map { value($0, in: b) }.max() ?? 0) * Double(b.lengthMinutes) / 60 }.reduce(0, +)
            // What the plan shows should be what happens: minutes between each target and the nearest real refresh.
            let drift = times.map { t in real.map { min(abs($0 - t), 1440 - abs($0 - t)) }.min() ?? 300 }.reduce(0, +)
            return Ranked(times: times, robust: robust, requests: requests, outside: outside, closeness: closeness, drift: drift)
        }
        func rounded(_ r: Ranked) -> Double { (r.robust / 5).rounded() * 5 }
        func key(_ r: Ranked) -> (Double, Int, Double, Int, Int) {
            (rounded(r), r.outside, -(r.closeness * 10).rounded() / 10, r.drift / 15, r.requests)
        }

        let coarse = Scenarios(blocks: blocks, stepMinutes: step)
        let finalists = candidates().map { rank($0, with: coarse) }
            .sorted { key($0) < key($1) }
            .prefix(Self.finalists).map(\.times)
        func rank(_ times: [Int]) -> Ranked { rank(times, with: scenarios) }

        let natural = rank([])
        var best: Ranked?
        for times in finalists {
            let r = rank(times)
            if best == nil || key(r) < key(best!) { best = r }
        }
        // Doing nothing wins whenever early opening is not expected to help.
        if best == nil || rounded(natural) <= rounded(best!) { best = natural }
        let chosen = best!
        let midway = blocks.filter { b in chosen.times.contains { b.inMiddleHalfMinute($0) } }.count
        return RefreshRecommendation(refreshTimes: chosen.times.map { LocalTime(minuteOfDay: $0) }, workBlocks: blocks,
                                     blocksRefreshedMidway: midway, score: -chosen.robust,
                                     naturalInterrupted: natural.robust, requestsPerDay: chosen.requests)
    }

    /// Interrupted minutes per day for a candidate, and for doing nothing — main scenario only (heavy use, every
    /// block worked), for explanations and tests.
    public static func evaluate(blocks: [FocusBlock], refreshTimes: [LocalTime]) -> (interrupted: Double, natural: Double) {
        let model = DayModel(planBlocks: blocks, demandBlocks: blocks, heavyHours: heavyHours)
        return (model.evaluate(targets: refreshTimes.map(\.minuteOfDay)).interrupted, model.evaluate(targets: []).interrupted)
    }

    /// The scenario mix used for ranking.
    struct Scenarios {
        let main: DayModel
        let variants: [DayModel]
        let skips: [DayModel]

        init(blocks: [FocusBlock], stepMinutes: Int = 5) {
            let heavy = RefreshRecommender.heavyHours
            main = DayModel(planBlocks: blocks, demandBlocks: blocks, heavyHours: heavy, stepMinutes: stepMinutes)
            variants = [2.0, 4.0].map { DayModel(planBlocks: blocks, demandBlocks: blocks, heavyHours: $0, stepMinutes: stepMinutes) }
            skips = blocks.count < 2 ? [] : blocks.indices.map { i in
                var rest = blocks
                rest.remove(at: i)
                return DayModel(planBlocks: blocks, demandBlocks: rest, heavyHours: heavy, stepMinutes: stepMinutes)
            }
        }

        /// (weighted interrupted minutes per day, app requests per day in the main scenario).
        func score(_ targets: [Int]) -> (Double, Int) {
            let m = main.evaluate(targets: targets)
            var total = 2 * m.interrupted, weight = 2.0
            for v in variants { total += v.evaluate(targets: targets).interrupted; weight += 1 }
            if !skips.isEmpty {
                total += skips.map { $0.evaluate(targets: targets).interrupted }.reduce(0, +) / Double(skips.count)
                weight += 1
            }
            return (total / weight, m.appAnchors)
        }
    }
}

/// Minimal day model: two identical days on a fixed grid, the second one measured (the first one warms up the state
/// that carries over midnight). Mirrors `TargetTimesStrategy` (flexible) and the executor:
/// - the app opens at `target − 5 h`; if late, it still opens while the refresh would land before
///   `block end − 15 %` (targets outside blocks: within 60 minutes);
/// - it always works on the earliest target that is still reachable, and serves each target at most once;
/// - the user's first use in a work block opens an idle window.
/// `planBlocks` decide the strategy's acceptance; `demandBlocks` are when the user actually works (a scenario may
/// skip a planned block).
struct DayModel {
    let planBlocks: [(Int, Int)]
    let busy: [Bool]
    let stepMinutes: Int
    let demandPerStep: Double

    init(planBlocks: [FocusBlock], demandBlocks: [FocusBlock], heavyHours: Double, stepMinutes: Int = 5) {
        self.planBlocks = planBlocks.map { ($0.start.minuteOfDay, $0.end.minuteOfDay) }
        self.stepMinutes = stepMinutes
        self.demandPerStep = 100 / (heavyHours * 60) * Double(stepMinutes)
        let spans = demandBlocks.map { ($0.start.minuteOfDay, $0.end.minuteOfDay) }
        self.busy = stride(from: 0, to: 1440, by: stepMinutes).map { m in spans.contains { m >= $0.0 && m < $0.1 } }
    }

    func latestAnchor(forTarget t: Int) -> Int {
        let w = RefreshProfile.windowMinutes
        if let b = planBlocks.first(where: { t > $0.0 && t < $0.1 }) {
            let hi = max(Double(t), Double(b.1) - 0.15 * Double(b.1 - b.0))
            return Int(hi) - w
        }
        return t + 60 - w
    }

    func evaluate(targets: [Int]) -> (interrupted: Double, appAnchors: Int) {
        let r = run(targets: targets)
        return (r.interrupted, r.appAnchors)
    }

    /// Full outcome, including the minutes of day at which windows actually refreshed on the measured day.
    func run(targets: [Int]) -> (interrupted: Double, appAnchors: Int, refreshes: [Int]) {
        let w = RefreshProfile.windowMinutes
        let horizon = 2 * 1440
        // Absolute targets over the horizon plus the next day (evening anchors serve next-morning targets).
        var slots: [(target: Int, ideal: Int, latest: Int)] = []
        for d in 0..<3 { for t in targets.sorted() { slots.append((d * 1440 + t, d * 1440 + t - w, d * 1440 + latestAnchor(forTarget: t))) } }
        var handled = [Bool](repeating: false, count: slots.count)
        var firstLive = 0
        var anchoredAt: Int? = nil
        var used = 0.0
        var interrupted = 0.0
        var appAnchors = 0
        var refreshes: [Int] = []
        let perDay = 1440 / stepMinutes
        var i = 0
        var m = 0
        while m < horizon {
            if let a = anchoredAt, m >= a + w {
                if m >= 1440 { refreshes.append(m - 1440) }
                anchoredAt = nil
                used = 0
            }
            if anchoredAt == nil {
                // Earliest target that is still pending and reachable; dead ones (served, due, too late) stay dead.
                while firstLive < slots.count && (handled[firstLive] || slots[firstLive].target <= m || slots[firstLive].latest < m) {
                    firstLive += 1
                }
                var k = firstLive
                while k < slots.count && (handled[k] || slots[k].target <= m || slots[k].latest < m) { k += 1 }
                if k < slots.count && slots[k].ideal <= m {
                    handled[k] = true
                    anchoredAt = m
                    used = 0
                    if m >= 1440 { appAnchors += 1 }
                }
            }
            if busy[i % perDay] {
                if anchoredAt == nil { anchoredAt = m; used = 0 }
                let served = min(demandPerStep, max(0, 100 - used))
                used += served
                if m >= 1440 { interrupted += (demandPerStep - served) / demandPerStep * Double(stepMinutes) }
            }
            m += stepMinutes
            i += 1
        }
        return (interrupted, appAnchors, refreshes)
    }
}

extension FocusBlock {
    func inMiddleHalfMinute(_ minute: Int) -> Bool {
        let q = lengthMinutes / 4
        return minute >= start.minuteOfDay + q && minute <= end.minuteOfDay - q
    }
}

// MARK: - Habits

/// Which local times supply habit evidence (not a restriction on when a window may open).
public enum HabitScope: String, CaseIterable, Codable, Sendable {
    case allDay = "all"
    case workHours = "work"
}

/// When the user actually works with Codex, as average active minutes per half-hour slot of the day.
public struct UsageHabit: Equatable, Sendable {
    /// 48 slots (00:00, 00:30, …), average active minutes per day in each slot.
    public var slotMinutes: [Double]
    public var activeDays: Int
    public var sampleCount: Int

    /// nil = all day; an empty array = no eligible work time.
    private var workScope: [FocusBlock]?

    /// Builds the profile from the part of each original turn inside the rolling observation window and the scope.
    public static func build(intervals: [DateInterval], now: Date, days: Int = 28, calendar: Calendar,
                             scope: HabitScope = .allDay, workBlocks: [FocusBlock] = []) -> UsageHabit {
        // Union the wall-clock mask without rounding or discarding short blocks.
        var blocks: [FocusBlock] = []
        if scope == .workHours {
            for b in workBlocks.sorted(by: { $0.start < $1.start }) where b.end > b.start {
                if let last = blocks.last, b.start <= last.end {
                    blocks[blocks.count - 1].end = max(last.end, b.end)
                } else { blocks.append(b) }
            }
        }
        var habit = UsageHabit(slotMinutes: Array(repeating: 0, count: 48), activeDays: 0, sampleCount: 0,
                               workScope: scope == .workHours ? blocks : nil)
        guard days > 0, scope == .allDay || !blocks.isEmpty else { return habit }
        let from = now.addingTimeInterval(-Double(days) * 86_400)
        var covered = [[DateInterval]](repeating: [], count: 48)
        var activeDays = Set<Date>()
        for turn in intervals where turn.start < now && turn.end > from {
            // In work mode only real overlap contributes: a short turn just before work is not evidence inside it.
            let paddedEnd = scope == .allDay ? max(turn.end, turn.start.addingTimeInterval(300)) : turn.end
            let end = min(now, paddedEnd)
            var t = max(turn.start, from), counted = false
            while t < end {
                // Use real instants, not a reconstructed local hour: a repeated DST hour must be visited twice.
                let c = calendar.dateComponents([.hour, .minute], from: t)
                guard let h = c.hour, let m = c.minute, let minuteStart = calendar.dateInterval(of: .minute, for: t)?.start else { break }
                let minute = h * 60 + m, slot = minute / 30, boundary = (slot + 1) * 30
                func instant(_ localMinute: Int) -> Date { minuteStart.addingTimeInterval(Double(localMinute - minute) * 60) }
                let next = min(end, instant(boundary))
                guard next > t else { break }
                func record(_ a: Date, _ z: Date) {
                    guard z > a else { return }
                    covered[slot].append(DateInterval(start: a, end: z))
                    // All-day padding can cross midnight but must not invent a second active day.
                    if a < turn.end || a == turn.start { activeDays.insert(calendar.startOfDay(for: a)) }
                    counted = true
                }
                if scope == .allDay {
                    record(t, next)
                } else {
                    for b in blocks where b.start.minuteOfDay < boundary && b.end.minuteOfDay > minute {
                        record(max(t, instant(b.start.minuteOfDay)), min(next, instant(b.end.minuteOfDay)))
                    }
                }
                t = next
            }
            // Count one original turn even when it spans several days, slots or work blocks.
            if counted { habit.sampleCount += 1 }
        }
        // Sum the union within each slot, not the sum of parallel threads' durations.
        habit.activeDays = activeDays.count
        for slot in covered.indices {
            var lastEnd = Date.distantPast
            for iv in covered[slot].sorted(by: { $0.start < $1.start }) where iv.end > lastEnd {
                habit.slotMinutes[slot] += iv.end.timeIntervalSince(max(lastEnd, iv.start)) / 60
                lastEnd = iv.end
            }
            habit.slotMinutes[slot] /= Double(max(1, habit.activeDays))
        }
        return habit
    }

    public var hasEnoughData: Bool { activeDays >= 3 && sampleCount >= 10 }

    /// Busy periods: slots at ≥ 25 % of the busiest slot, merged across one-slot gaps, at least 1 hour long.
    public func inferredBlocks() -> [FocusBlock] {
        guard let peak = slotMinutes.max(), peak > 0 else { return [] }
        let active = slotMinutes.map { $0 >= peak * 0.25 }
        var runs: [(Int, Int)] = []
        var i = 0
        while i < 48 {
            guard active[i] else { i += 1; continue }
            var j = i
            while j + 1 < 48 && (active[j + 1] || (j + 2 < 48 && active[j + 2])) { j += 1 }
            runs.append((i, j + 1))
            i = j + 1
        }
        let busy = runs.filter { $0.1 - $0.0 >= 2 }.map {
            FocusBlock(start: LocalTime(minuteOfDay: $0.0 * 30), end: LocalTime(minuteOfDay: $0.1 * 30))
        }
        guard let workScope else { return busy }
        // Slot rounding and the one-slot gap rule must not reintroduce lunch or off-hours into the demand model.
        return busy.flatMap { run in
            workScope.compactMap { block in
                let clipped = FocusBlock(start: max(run.start, block.start), end: min(run.end, block.end))
                return clipped.lengthMinutes >= 60 ? clipped : nil
            }
        }
    }

    public func recommendation() -> RefreshRecommendation? {
        guard hasEnoughData else { return nil }
        return RefreshRecommender.recommend(blocks: inferredBlocks())
    }
}
