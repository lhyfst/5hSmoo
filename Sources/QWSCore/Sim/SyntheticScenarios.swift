import Foundation

/// Deterministic PRNG so every scenario replays identically.
public struct SplitMix64: RandomNumberGenerator, Sendable {
    private var state: UInt64
    public init(seed: UInt64) { state = seed }
    public mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

/// Synthetic event streams for comparing strategies. These are hypotheses about usage, not measurements.
public enum SyntheticScenarios {
    public struct Options: Sendable {
        /// How many hours a full short window lasts under heavy continuous use (true value in the scenario).
        public var heavyHours: Double
        public var days: Int
        public var seed: UInt64

        public init(heavyHours: Double = 3, days: Int = 28, seed: UInt64 = 20_261_215) {
            self.heavyHours = heavyHours
            self.days = days
            self.seed = seed
        }
    }

    public static let ids = [
        "heavy-alwayson", "heavy-wake0755", "heavy-wake0600", "mixed-alwayson", "mixed-wake0730",
        "morning-heavy-alwayson", "late-start-0840", "wake-1005", "phone-0630", "weekly-tight", "offline-dawn",
        "irregular-alwayson",
    ]

    public static func all(_ options: Options = Options()) -> [Scenario] {
        ids.compactMap { make($0, options) }
    }

    static var shanghai: Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        return cal
    }

    /// Monday 2027-01-04 00:00 Asia/Shanghai.
    static var epoch: Date { shanghai.date(from: DateComponents(year: 2027, month: 1, day: 4))! }

    enum Load { case heavy, medium, light }

    public static func make(_ id: String, _ o: Options = Options()) -> Scenario? {
        guard let index = ids.firstIndex(of: id) else { return nil }
        let cal = shanghai
        let irregular = id.hasPrefix("irregular")
        let blocks = irregular ? [(9, 11), (13, 19), (21, 23)] : [(8, 12), (13, 17), (18, 22)]
        var plan = Plan.classicWeekdays()
        if irregular {
            let day = DayPlan(blocks: blocks.map { FocusBlock(start: LocalTime($0.0), end: LocalTime($0.1)) })
            for d in [Weekday.monday, .tuesday, .wednesday, .thursday, .friday] { plan.week[d.key] = day }
        }
        var rng = SplitMix64(seed: o.seed &+ UInt64(index) &* 7919)
        let heavyRate = 100 / o.heavyHours
        func rate(_ load: Load) -> Double {
            switch load {
            case .heavy: return heavyRate
            case .medium: return 100 / 5.5
            case .light: return 100 / 12
            }
        }
        func at(_ day: Int, _ h: Int, _ m: Int = 0) -> Date {
            let d = cal.date(byAdding: .day, value: day, to: epoch)!
            return cal.date(on: d, at: LocalTime(minuteOfDay: min(1440, max(0, h * 60 + m))))
        }
        func isWeekday(_ day: Int) -> Bool { day % 7 < 5 }

        func workday(_ day: Int, loads: [Load], startJitter: Int, firstStart: (Int, Int)? = nil, breaks: Bool) -> [DemandSession] {
            var out: [DemandSession] = []
            for (i, (bs, be)) in blocks.enumerated() {
                var s = at(day, bs, startJitter > 0 ? Int.random(in: 0...startJitter, using: &rng) : 0)
                if i == 0, let first = firstStart { s = max(s, at(day, first.0, first.1)) }
                let e = at(day, be, startJitter > 0 ? -Int.random(in: 0...startJitter / 2, using: &rng) : 0)
                guard s < e else { continue }
                let r = rate(loads[i])
                if breaks {
                    let pause = s.addingTimeInterval(Double(Int.random(in: 70...130, using: &rng)) * 60)
                    let resume = pause.addingTimeInterval(Double(Int.random(in: 10...20, using: &rng)) * 60)
                    if resume < e {
                        out.append(DemandSession(start: s, end: pause, percentPerHour: r))
                        out.append(DemandSession(start: resume, end: e, percentPerHour: r))
                        continue
                    }
                }
                out.append(DemandSession(start: s, end: e, percentPerHour: r))
            }
            return out
        }
        func mixedLoad() -> Load {
            let x = Double.random(in: 0..<1, using: &rng)
            return x < 0.25 ? .heavy : (x < 0.7 ? .medium : .light)
        }
        func awake(daily from: (Int, Int), to: (Int, Int)) -> [DateInterval] {
            (0..<o.days).map { DateInterval(start: at($0, from.0, from.1), end: at($0, to.0, to.1)) }
        }
        let always = [DateInterval(start: epoch.addingTimeInterval(-86_400), end: at(o.days + 1, 0))]

        var demand: [DemandSession] = []
        var awakeIntervals = always
        var offline: [DateInterval] = []
        var rules = QuotaRules()
        let title: String
        let summary: String

        switch id {
        case "heavy-alwayson", "heavy-wake0755", "heavy-wake0600":
            for d in 0..<o.days where isWeekday(d) {
                demand += workday(d, loads: [.heavy, .heavy, .heavy], startJitter: 5, breaks: false)
            }
            switch id {
            case "heavy-wake0755":
                awakeIntervals = awake(daily: (7, 55), to: (23, 30))
                title = "高强度日 · 07:55 醒"
                summary = "工作日三段都高强度；Mac 夜间睡眠，07:55 唤醒，08:00 开工"
            case "heavy-wake0600":
                awakeIntervals = awake(daily: (6, 0), to: (23, 30))
                title = "高强度日 · 06:00 醒"
                summary = "工作日三段都高强度；Mac 06:00 唤醒"
            default:
                title = "高强度日 · Mac 常醒"
                summary = "工作日三段都高强度；Mac 整夜不睡（息屏）"
            }
        case "mixed-alwayson", "mixed-wake0730":
            for d in 0..<o.days where isWeekday(d) {
                demand += workday(d, loads: [mixedLoad(), mixedLoad(), mixedLoad()], startJitter: 25, breaks: true)
            }
            if id == "mixed-wake0730" {
                awakeIntervals = awake(daily: (7, 30), to: (24, 0))
                title = "混合负载 · 07:30 醒"
                summary = "每段随机轻/中/重，开工时间抖动、段内小憩；Mac 07:30 唤醒"
            } else {
                title = "混合负载 · Mac 常醒"
                summary = "每段随机轻/中/重，开工时间抖动、段内小憩；Mac 常醒"
            }
        case "morning-heavy-alwayson":
            for d in 0..<o.days where isWeekday(d) {
                demand += workday(d, loads: [.heavy, .light, .light], startJitter: 10, breaks: false)
            }
            title = "只有上午高强度 · Mac 常醒"
            summary = "上午重构、下午晚上轻量；检验单段保护"
        case "late-start-0840":
            for d in 0..<o.days where isWeekday(d) {
                demand += workday(d, loads: [.heavy, .heavy, .heavy], startJitter: 0, firstStart: (8, 40), breaks: false)
            }
            awakeIntervals = awake(daily: (8, 30), to: (23, 30))
            title = "08:40 才开始用 · 08:30 醒"
            summary = "交接例：用户 08:40 自然开窗；Mac 08:30 唤醒"
        case "wake-1005":
            for d in 0..<o.days where isWeekday(d) {
                demand += workday(d, loads: [.heavy, .heavy, .heavy], startJitter: 0, firstStart: (10, 10), breaks: false)
            }
            awakeIntervals = awake(daily: (10, 5), to: (23, 30))
            title = "10:05 才醒"
            summary = "交接例：Mac 10:05 唤醒，10:10 开工"
        case "phone-0630":
            for d in 0..<o.days where isWeekday(d) {
                demand.append(DemandSession(start: at(d, 6, 30), end: at(d, 6, 32), percentPerHour: 30))
                demand += workday(d, loads: [.heavy, .heavy, .heavy], startJitter: 5, breaks: false)
            }
            awakeIntervals = awake(daily: (7, 55), to: (23, 30))
            title = "06:30 手机先用 · 07:55 醒"
            summary = "用户在另一设备 06:30 自然开窗，Mac 07:55 才醒；检验采纳实况"
        case "weekly-tight":
            for d in 0..<o.days {
                demand += isWeekday(d)
                    ? workday(d, loads: [.heavy, .heavy, .heavy], startJitter: 5, breaks: false)
                    : Array(workday(d, loads: [.light, .light, .light], startJitter: 30, breaks: true).prefix(1))
            }
            rules.weeklyCapacity = 1_300
            title = "周额度吃紧 · Mac 常醒"
            summary = "每周额度约等于 13 个满窗；多开窗会更早撞周上限"
        case "offline-dawn":
            for d in 0..<o.days where isWeekday(d) {
                demand += workday(d, loads: [.heavy, .heavy, .heavy], startJitter: 5, breaks: false)
                if d % 2 == 0 { offline.append(DateInterval(start: at(d, 4, 30), end: at(d, 6, 30))) }
            }
            title = "清晨断网 · Mac 常醒"
            summary = "隔天 04:30–06:30 网络不可用；检验错过不补发"
        case "irregular-alwayson":
            for d in 0..<o.days where isWeekday(d) {
                demand += workday(d, loads: [.heavy, .heavy, .heavy], startJitter: 5, breaks: false)
            }
            title = "不等距专注段 · Mac 常醒"
            summary = "09–11、13–19、21–23 都高强度；短段与长段混合，检验单段 vs 多段前瞻"
        default:
            return nil
        }
        return Scenario(id: id, title: title, summary: summary, calendar: cal, start: epoch, days: o.days, plan: plan,
                        demand: demand, awake: awakeIntervals, offline: offline, rules: rules)
    }
}
