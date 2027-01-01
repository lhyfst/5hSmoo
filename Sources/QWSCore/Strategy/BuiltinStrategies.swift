import Foundation

// MARK: - Natural (control group)

/// Never sends anything. The user's own first request starts each window.
public struct NaturalStrategy: SchedulingStrategy {
    public let id = "natural"

    public static let descriptor = StrategyDescriptor(
        id: "natural", name: "自然使用（不干预）",
        summary: "从不发请求；窗口由你自己的第一条请求开启。对照组。",
        parameters: [], make: { _ in NaturalStrategy() })

    public func decide(_ ctx: StrategyContext) -> Decision {
        .hold(Reason("natural.never_anchor", tr("不干预：等待你自己的请求开窗", "Not intervening: waiting for your own request to open the window")), recheckAt: nil)
    }
}

// MARK: - Earliest ("wake first")

/// Starts a window as soon as one is free and the new window would cover at least `minCoverMinutes`
/// of focus time. Maximises how many windows touch the day; ignores where the refresh lands.
public struct EarliestStrategy: SchedulingStrategy {
    public let id = "earliest"
    public var minCoverMinutes: Double

    public static let descriptor = StrategyDescriptor(
        id: "earliest", name: "醒来即开窗",
        summary: "只要窗口空闲且新窗能覆盖一定专注时间就立刻开窗；不关心刷新落点。",
        parameters: [ParameterSpec(key: "minCoverMinutes", defaultValue: 30, range: 1...240,
                                   summary: "新窗口至少覆盖多少分钟专注时间才开")],
        make: { p in EarliestStrategy(minCoverMinutes: p["minCoverMinutes"] ?? 30) })

    public func decide(_ ctx: StrategyContext) -> Decision {
        let need = minCoverMinutes * 60
        for block in ctx.blocks where block.end > ctx.now {
            let candidate = max(ctx.now, block.start.addingTimeInterval(need - ctx.windowLength))
            if ctx.focusSeconds(from: candidate, to: candidate.addingTimeInterval(ctx.windowLength)) + 0.5 >= need {
                let refresh = candidate.addingTimeInterval(ctx.windowLength)
                if candidate.timeIntervalSince(ctx.now) <= 30 {
                    return .anchorNow(Reason("earliest.anchor_now",
                                             "窗口空闲且新窗能覆盖专注时间，现在开窗（约 \(hhmm(refresh, ctx.calendar)) 刷新）"))
                }
                return .anchorLater(candidate, Reason("earliest.anchor_when_useful",
                                                      "\(hhmm(candidate, ctx.calendar)) 起新窗才覆盖专注时间，届时开窗"))
            }
        }
        return .hold(Reason("earliest.no_focus_ahead", tr("近期没有专注段，不开窗", "No focus block ahead; not opening")), recheckAt: nil)
    }
}

// MARK: - Target refresh times (flexible / strict)

/// Aims each refresh at a target time (explicit, else block midpoint): anchor at `target − window`.
/// Flexible mode accepts a late anchor while the refresh still lands well inside the target's block;
/// strict mode (similar to existing single-ready-time tools) only fires within ±`toleranceMinutes`.
public struct TargetTimesStrategy: SchedulingStrategy {
    public enum Mode: Sendable { case flexible(edgeFraction: Double, looseMinutes: Double), strict(toleranceMinutes: Double) }

    /// Allow time for the executor's confirming reads at a planned opening.
    public static let onTimeGrace: TimeInterval = 180
    public let id: String
    public var mode: Mode
    /// Explicit delay uses the plan's deadline, never an extra opening chosen by wake simulation.
    var boundedDelay = false

    public static let descriptor = StrategyDescriptor(
        id: "targets", name: "柔性刷新时刻",
        summary: "以目标刷新点（未设置则取专注段中点）倒推开窗；迟到时只要刷新仍落在该专注段内部就照开。",
        parameters: [
            ParameterSpec(key: "edgeFraction", defaultValue: 0.15, range: 0...0.45,
                          summary: "刷新点距专注段首尾至少保留的比例（两侧都要有使用机会）"),
            ParameterSpec(key: "looseMinutes", defaultValue: 60, range: 0...240,
                          summary: "目标不在任何专注段内时，允许的前后偏差（分钟）"),
        ],
        make: { p in TargetTimesStrategy(id: "targets", mode: .flexible(edgeFraction: p["edgeFraction"] ?? 0.15,
                                                                         looseMinutes: p["looseMinutes"] ?? 60)) })

    public static let strictDescriptor = StrategyDescriptor(
        id: "targets-strict", name: "严格定时刷新",
        summary: "只在「目标 − 5 小时」附近开窗，错过即跳过（对照：同类工具的单点就绪语义）。",
        parameters: [ParameterSpec(key: "toleranceMinutes", defaultValue: 10, range: 1...60,
                                   summary: "允许的开窗时刻偏差（分钟）")],
        make: { p in TargetTimesStrategy(id: "targets-strict", mode: .strict(toleranceMinutes: p["toleranceMinutes"] ?? 10)) })

    func acceptance(for target: TargetOccurrence) -> (lo: Date, hi: Date) {
        switch mode {
        case .strict(let tol):
            return (target.time.addingTimeInterval(-tol * 60), target.time.addingTimeInterval(tol * 60))
        case .flexible(let edge, let loose):
            if let block = target.block {
                let margin = block.duration * edge
                let lo = min(block.start.addingTimeInterval(margin), target.time)
                let hi = max(block.end.addingTimeInterval(-margin), target.time)
                return (lo, hi)
            }
            return (target.time.addingTimeInterval(-loose * 60), target.time.addingTimeInterval(loose * 60))
        }
    }

    /// Each target is served at most once: a target that is already due (its time has passed) or that the app
    /// already acted on is skipped, so a long block never turns one target into several late anchors
    /// (review 12-26: 09–24 with only 10:00 used to open at ~05:00, 10:01 and 15:01).
    public func decide(_ ctx: StrategyContext) -> Decision {
        let cal = ctx.calendar
        for target in ctx.targets {
            guard target.time > ctx.now, !ctx.isHandled(target.time) else { continue }
            let (lo, hi) = acceptance(for: target)
            let ideal = target.time.addingTimeInterval(-ctx.windowLength)
            let latestAnchor = hi.addingTimeInterval(-ctx.windowLength)
            if boundedDelay {
                let deadline = max(latestAnchor, ideal.addingTimeInterval(Self.onTimeGrace))
                guard ctx.now <= deadline else { continue }
            } else if latestAnchor < ctx.now.addingTimeInterval(-30) { continue }
            let label = hhmm(target.time, cal)
            if ideal.timeIntervalSince(ctx.now) > (boundedDelay ? 0 : 30) {
                return .anchorLater(ideal, Reason("targets.anchor_for_target",
                                                  tr("为 \(label) 刷新，在 \(hhmm(ideal, cal)) 开窗", "Opens at \(hhmm(ideal, cal)) for the \(label) refresh"), target: target.time))
            }
            let refresh = ctx.now.addingTimeInterval(ctx.windowLength)
            if refresh < lo {
                // Only reachable when lo > target (cannot happen by construction); keep for safety.
                continue
            }
            // The executor's two confirming reads take ~30 s, so "on time" allows a few minutes.
            if abs(ideal.timeIntervalSince(ctx.now)) <= Self.onTimeGrace {
                return .anchorNow(Reason("targets.anchor_on_time", tr("按计划开窗，约 \(label) 刷新", "Opening as planned, refreshes around \(label)"), target: target.time))
            }
            return .anchorNow(Reason("targets.anchor_late_within_block",
                                     tr("已过理想开窗时刻；现在开窗约 \(hhmm(refresh, cal)) 刷新，仍在可接受范围（目标 \(label)）", "Past the ideal time; opening now refreshes around \(hhmm(refresh, cal)), still acceptable (target \(label))"),
                                     target: target.time))
        }
        return .hold(Reason("targets.none_reachable", tr("近期没有还能命中的刷新点", "No reachable refresh target ahead")), recheckAt: nil)
    }
}

// MARK: - Lookahead (model-predictive)

/// Simulates the next hours under the assumption "every focus block may be a heavy day", for each
/// candidate anchor time (or none), and picks the one with the fewest predicted interrupted minutes.
/// `scope = next block` gives the "protect the next focus block" variant.
public struct LookaheadStrategy: SchedulingStrategy {
    public enum Scope: Sendable { case horizon, nextBlock }

    public let id: String
    public var heavyHours: Double
    public var stepMinutes: Double
    public var horizonHours: Double
    public var requestPenaltyMinutes: Double
    public var scope: Scope

    static func params(horizonDefault: Double) -> [ParameterSpec] {
        [
            ParameterSpec(key: "heavyHours", defaultValue: 3, range: 0.5...5,
                          summary: "高强度连续使用时，一个满窗大约能用几小时（模型假设，可由实测校准）"),
            ParameterSpec(key: "stepMinutes", defaultValue: 5, range: 1...30, summary: "候选开窗时刻的步长"),
            ParameterSpec(key: "horizonHours", defaultValue: horizonDefault, range: 6...48, summary: "前瞻时长"),
            ParameterSpec(key: "requestPenaltyMinutes", defaultValue: 1, range: 0...60,
                          summary: "一次额外请求折算成多少分钟中断（越大越不愿主动开窗）"),
        ]
    }

    static func make(_ id: String, _ scope: Scope, _ p: [String: Double]) -> LookaheadStrategy {
        LookaheadStrategy(id: id, heavyHours: p["heavyHours"] ?? 3, stepMinutes: p["stepMinutes"] ?? 5,
                          horizonHours: p["horizonHours"] ?? 24, requestPenaltyMinutes: p["requestPenaltyMinutes"] ?? 1,
                          scope: scope)
    }

    public static let descriptor = StrategyDescriptor(
        id: "lookahead", name: "多时段前瞻",
        summary: "把未来一天的专注段都当作可能的高强度日来推演，选预计中断最少的开窗时刻；无收益则不开。",
        parameters: params(horizonDefault: 24),
        make: { p in make("lookahead", .horizon, p) })

    public static let protectNextDescriptor = StrategyDescriptor(
        id: "protect-next", name: "保护下一个专注段",
        summary: "只为最近的一个专注段推演，选让它中断最少的开窗时刻。",
        parameters: params(horizonDefault: 24),
        make: { p in make("protect-next", .nextBlock, p) })

    public func decide(_ ctx: StrategyContext) -> Decision {
        let cal = ctx.calendar
        let horizonEnd = ctx.now.addingTimeInterval(horizonHours * 3600)
        let objective: [BlockOccurrence]
        switch scope {
        case .horizon:
            objective = ctx.blocks.filter { $0.end > ctx.now && $0.start < horizonEnd }
        case .nextBlock:
            objective = ctx.blocks.first { $0.end > ctx.now }.map { [$0] } ?? []
        }
        guard !objective.isEmpty else {
            return .hold(Reason("\(id).no_focus_ahead", "前瞻范围内没有专注段"), recheckAt: nil)
        }
        let model = FluidQuotaModel(blocks: ctx.blocks.filter { $0.end > ctx.now }, objective: objective,
                                    windowLength: ctx.windowLength, heavyHours: heavyHours,
                                    step: stepMinutes * 60, end: horizonEnd)
        let baseline = model.run(start: ctx.now, appAnchor: nil)
        var best: (anchor: Date?, score: Double, result: FluidQuotaModel.Result) = (nil, baseline.interruptedMinutes, baseline)
        let anchorTargets = ctx.targets.map(\.time)
        // Candidates: now, a wall-clock-aligned grid up to one window ahead, and each target's ideal anchor.
        let step = stepMinutes * 60
        let latest = min(horizonEnd, ctx.now.addingTimeInterval(ctx.windowLength))
        var candidates: [Date] = [ctx.now]
        var g = Date(timeIntervalSince1970: (ctx.now.timeIntervalSince1970 / step).rounded(.up) * step)
        while g <= latest {
            if g > ctx.now { candidates.append(g) }
            g = g.addingTimeInterval(step)
        }
        candidates += anchorTargets.map { $0.addingTimeInterval(-ctx.windowLength) }.filter { $0 > ctx.now && $0 <= latest }
        for a in Array(Set(candidates)).sorted() {
            let r = model.run(start: ctx.now, appAnchor: a)
            guard r.appAnchored else { continue }
            let refresh = a.addingTimeInterval(ctx.windowLength)
            let distance = anchorTargets.map { abs($0.timeIntervalSince(refresh)) / 60 }.min() ?? 0
            let score = r.interruptedMinutes + requestPenaltyMinutes + 0.001 * min(distance, 600)
            if score < best.score - 1e-9 { best = (a, score, r) }
        }
        let saved = baseline.interruptedMinutes - best.result.interruptedMinutes
        guard let anchor = best.anchor else {
            return .hold(Reason("\(id).no_gain", "推演显示现在或稍后主动开窗都不会减少中断"), recheckAt: nil)
        }
        let refresh = anchor.addingTimeInterval(ctx.windowLength)
        let detail = "预计少中断约 \(Int(saved.rounded())) 分钟（假设高强度时一窗约用 \(String(format: "%g", heavyHours)) 小时），约 \(hhmm(refresh, cal)) 刷新"
        if anchor.timeIntervalSince(ctx.now) <= 30 {
            return .anchorNow(Reason("\(id).anchor_now", "现在开窗：" + detail))
        }
        return .anchorLater(anchor, Reason("\(id).anchor_later", "\(hhmm(anchor, cal)) 开窗：" + detail))
    }
}

/// Coarse fluid model used by lookahead strategies: demand = heavy burn during focus blocks,
/// the user's own demand starts a window if none is running.
struct FluidQuotaModel {
    struct Result {
        var interruptedMinutes: Double
        var appAnchored: Bool
    }

    let blocks: [BlockOccurrence]
    let objective: [BlockOccurrence]
    let windowLength: TimeInterval
    let heavyHours: Double
    let step: TimeInterval
    let end: Date

    func run(start: Date, appAnchor: Date?) -> Result {
        let capacity = 100.0
        let ratePerSecond = capacity / (heavyHours * 3600)
        var anchoredAt: Date? = nil
        var used = 0.0
        var appFired = false
        var interrupted = 0.0
        var t = start
        while t < end {
            if let a = anchoredAt, t >= a.addingTimeInterval(windowLength) {
                anchoredAt = nil
                used = 0
            }
            if let a = appAnchor, !appFired, t >= a {
                appFired = true
                if anchoredAt == nil {
                    anchoredAt = t
                    used = 0.5
                } else {
                    return Result(interruptedMinutes: .infinity, appAnchored: false)
                }
            }
            let stepEnd = t.addingTimeInterval(step)
            var focus = 0.0
            var objectiveFocus = 0.0
            for b in blocks where b.end > t && b.start < stepEnd {
                let overlap = min(b.end, stepEnd).timeIntervalSince(max(b.start, t))
                focus += overlap
                if objective.contains(b) { objectiveFocus += overlap }
            }
            if focus > 0 {
                if anchoredAt == nil {
                    anchoredAt = t
                    used = 0
                }
                let demand = focus * ratePerSecond
                let served = min(demand, max(0, capacity - used))
                used += served
                let unservedFraction = demand > 0 ? (demand - served) / demand : 0
                interrupted += unservedFraction * objectiveFocus / 60
            }
            t = stepEnd
        }
        return Result(interruptedMinutes: interrupted, appAnchored: appAnchor == nil ? false : appFired)
    }
}
