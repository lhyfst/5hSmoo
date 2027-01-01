import Foundation

public struct Reason: Codable, Equatable, Sendable {
    /// Stable machine-readable code, e.g. `targets.anchor_for_target`.
    public var code: String
    /// Short human explanation (zh-CN for now).
    public var message: String
    /// The refresh target this decision serves, when there is one (used to process each target at most once).
    public var target: Date?

    public init(_ code: String, _ message: String, target: Date? = nil) {
        self.code = code
        self.message = message
        self.target = target
    }
}

/// What a strategy wants while the short window is unanchored.
public enum Decision: Equatable, Sendable {
    /// Start a window now.
    case anchorNow(Reason)
    /// Intend to start a window at the given time; the caller re-checks state then and asks again.
    case anchorLater(Date, Reason)
    /// Do nothing; optionally ask again at `recheckAt`.
    case hold(Reason, recheckAt: Date?)

    public var reason: Reason {
        switch self {
        case .anchorNow(let r), .anchorLater(_, let r), .hold(let r, _): return r
        }
    }

    public var plannedAnchor: Date? {
        if case .anchorLater(let d, _) = self { return d }
        return nil
    }
}

/// Everything a strategy may look at. Strategies are pure: same context, same decision.
public struct StrategyContext: Sendable {
    public let now: Date
    public let calendar: Calendar
    public let windowLength: TimeInterval
    /// Focus blocks overlapping roughly [now - 1 day, now + 2 days].
    public let blocks: [BlockOccurrence]
    /// Refresh wishes in the same horizon (explicit targets, else block midpoints).
    public let targets: [TargetOccurrence]
    public let weeklyUsedPercent: Double?
    /// Targets the app already acted on (sent, or outcome unknown). Never served again.
    public let handledTargets: [Date]
    public let requiredTarget: Date?

    public init(now: Date, plan: Plan, calendar: Calendar? = nil, windowMinutes: Int = 300, weeklyUsedPercent: Double? = nil,
                handledTargets: [Date] = [], requiredTarget: Date? = nil) {
        let cal = calendar ?? plan.calendar()
        self.now = now
        self.calendar = cal
        self.windowLength = TimeInterval(windowMinutes * 60)
        let from = now.addingTimeInterval(-86_400)
        let to = now.addingTimeInterval(2 * 86_400)
        self.blocks = plan.blocks(from: from, to: to, calendar: cal)
        let targets = plan.targets(from: from, to: to, calendar: cal)
        self.targets = requiredTarget.map { due in targets.filter { $0.time == due && $0.explicit } } ?? targets
        self.weeklyUsedPercent = weeklyUsedPercent
        self.handledTargets = handledTargets
        self.requiredTarget = requiredTarget
    }

    public func isHandled(_ target: Date) -> Bool {
        handledTargets.contains { abs($0.timeIntervalSince(target)) < 60 }
    }

    /// Focus seconds inside [from, to).
    public func focusSeconds(from: Date, to: Date) -> TimeInterval {
        blocks.reduce(0) { acc, b in
            let s = max(b.start, from), e = min(b.end, to)
            return e > s ? acc + e.timeIntervalSince(s) : acc
        }
    }

    public func block(containing date: Date) -> BlockOccurrence? {
        blocks.first { $0.contains(date) }
    }

    public func nextBlock(startingAfter date: Date) -> BlockOccurrence? {
        blocks.first { $0.start > date }
    }
}

public protocol SchedulingStrategy: Sendable {
    var id: String { get }
    func decide(_ ctx: StrategyContext) -> Decision
}

public struct ParameterSpec: Codable, Equatable, Sendable {
    public var key: String
    public var defaultValue: Double
    public var range: ClosedRange<Double>
    public var summary: String
}

/// Metadata + factory. Parameter defaults are simulation defaults, not product decisions.
public struct StrategyDescriptor: Sendable {
    public var id: String
    public var name: String
    public var summary: String
    public var parameters: [ParameterSpec]
    public var make: @Sendable ([String: Double]) -> SchedulingStrategy

    public func instantiate(_ overrides: [String: Double] = [:]) throws -> SchedulingStrategy {
        var values: [String: Double] = [:]
        for spec in parameters { values[spec.key] = spec.defaultValue }
        for (key, value) in overrides {
            guard let spec = parameters.first(where: { $0.key == key }) else {
                throw StrategyError.unknownParameter(strategy: id, key: key)
            }
            guard spec.range.contains(value) else {
                throw StrategyError.parameterOutOfRange(strategy: id, key: key, range: spec.range)
            }
            values[key] = value
        }
        return make(values)
    }
}

public enum StrategyError: Error, CustomStringConvertible, Equatable {
    case unknownStrategy(String)
    case unknownParameter(strategy: String, key: String)
    case parameterOutOfRange(strategy: String, key: String, range: ClosedRange<Double>)

    public var description: String {
        switch self {
        case .unknownStrategy(let id): return "未知策略 \(id)"
        case .unknownParameter(let s, let k): return "策略 \(s) 没有参数 \(k)"
        case .parameterOutOfRange(let s, let k, let r): return "策略 \(s) 参数 \(k) 应在 \(r.lowerBound)…\(r.upperBound)"
        }
    }
}

public enum StrategyRegistry {
    /// Strategies the background scheduler may send with. They serve explicit refresh targets and record which
    /// target each attempt served, so every target is processed at most once. The others are for simulation,
    /// manual anchoring and observation only (review 12-26 v2).
    public static let backgroundIDs: Set<String> = ["targets", "targets-strict"]

    public static let all: [StrategyDescriptor] = [
        NaturalStrategy.descriptor,
        EarliestStrategy.descriptor,
        TargetTimesStrategy.descriptor,
        TargetTimesStrategy.strictDescriptor,
        LookaheadStrategy.protectNextDescriptor,
        LookaheadStrategy.descriptor,
    ]

    public static func descriptor(_ id: String) throws -> StrategyDescriptor {
        guard let d = all.first(where: { $0.id == id }) else { throw StrategyError.unknownStrategy(id) }
        return d
    }

    public static func make(_ id: String, _ params: [String: Double] = [:]) throws -> SchedulingStrategy {
        try descriptor(id).instantiate(params)
    }
}

func hhmm(_ date: Date, _ calendar: Calendar) -> String {
    let c = calendar.dateComponents([.hour, .minute], from: date)
    return String(format: "%02d:%02d", c.hour ?? 0, c.minute ?? 0)
}

/// Localized display names (the registry's `name` is the Chinese reference).
public enum StrategyNames {
    public static func name(_ id: String) -> String {
        switch id {
        case "natural": return tr("自然使用（不干预）", "Natural use (no intervention)")
        case "earliest": return tr("醒来即开窗", "Open on wake")
        case "targets": return tr("柔性刷新时刻", "Flexible refresh times")
        case "targets-strict": return tr("严格定时刷新", "Strict refresh times")
        case "protect-next": return tr("保护下一个专注段", "Protect the next block")
        case "lookahead": return tr("多时段前瞻", "Look-ahead")
        default: return id
        }
    }
}
