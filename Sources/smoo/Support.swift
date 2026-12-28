import Foundation
import QWSCore

let smooVersion = QWSVersion.display

/// Stable exit codes for scripting and for Codex.
enum ExitCode: Int32 {
    case ok = 0
    case failure = 1
    case usage = 2
    case conflict = 3
    case codexUnavailable = 4
}

struct CLIError: Error {
    var exit: ExitCode
    var code: String
    var message: String
    /// Individual problems, included in the single `--json` error object.
    var issues: [String] = []
}

/// Tiny argument cursor: flags and options may appear anywhere after the subcommand.
struct Args {
    private(set) var items: [String]

    init(_ items: [String]) { self.items = items }

    mutating func flag(_ names: String...) -> Bool {
        var hit = false
        items.removeAll { item in
            if names.contains(item) { hit = true; return true }
            return false
        }
        return hit
    }

    mutating func option(_ name: String) throws -> String? {
        guard let i = items.firstIndex(of: name) else { return nil }
        guard i + 1 < items.count else { throw CLIError(exit: .usage, code: "usage.missing_value", message: tr("\(name) 需要一个值", "\(name) needs a value")) }
        let value = items[i + 1]
        items.removeSubrange(i...(i + 1))
        return value
    }

    mutating func options(_ name: String) throws -> [String] {
        var values: [String] = []
        while let v = try option(name) { values.append(v) }
        return values
    }

    mutating func takeAll() -> [String] {
        defer { items.removeAll() }
        return items
    }

    mutating func positional() -> String? {
        guard let i = items.firstIndex(where: { !$0.hasPrefix("--") }) else { return nil }
        return items.remove(at: i)
    }

    func ensureEmpty() throws {
        if let extra = items.first {
            throw CLIError(exit: .usage, code: "usage.unexpected_argument", message: tr("无法识别的参数：\(extra)（见 smoo help）", "Unrecognized argument: \(extra) (see smoo help)"))
        }
    }
}

enum Output {
    static func json(_ object: Any) {
        let normalized = normalize(object)
        let data = (try? JSONSerialization.data(withJSONObject: normalized, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])) ?? Data()
        print(String(decoding: data, as: UTF8.self))
    }

    static func normalize(_ value: Any) -> Any {
        switch value {
        case let d as Date: return iso(d)
        case let dict as [String: Any]: return dict.mapValues { normalize($0) }
        case let arr as [Any]: return arr.map { normalize($0) }
        case let opt as OptionalProtocol: return opt.unwrapped.map(normalize) ?? NSNull()
        default: return value
        }
    }

    static func iso(_ d: Date) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        f.timeZone = .current
        return f.string(from: d)
    }

    static func encodable<T: Encodable>(_ value: T) -> Any {
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .custom { date, encoder in
            var c = encoder.singleValueContainer()
            try c.encode(iso(date))
        }
        guard let data = try? enc.encode(value), let obj = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) else {
            return NSNull()
        }
        return obj
    }
}

protocol OptionalProtocol { var unwrapped: Any? { get } }
extension Optional: OptionalProtocol {
    var unwrapped: Any? {
        switch self {
        case .some(let v): return v
        case .none: return nil
        }
    }
}

enum Fmt {
    static func time(_ d: Date, calendar: Calendar = .current, now: Date = Date()) -> String {
        let f = DateFormatter()
        f.timeZone = calendar.timeZone
        f.locale = L10n.locale
        f.dateFormat = calendar.isDate(d, inSameDayAs: now) ? "HH:mm" : "MM-dd HH:mm"
        return f.string(from: d)
    }

    static func pct(_ v: Double?) -> String {
        guard let v else { return "—" }
        return v == v.rounded() ? "\(Int(v))%" : String(format: "%.1f%%", v)
    }

    static func num(_ v: Double, _ digits: Int = 1) -> String { String(format: "%.\(digits)f", v) }

    /// A value that can be pasted into zsh/bash unchanged: plain tokens stay as they are, anything else is wrapped in
    /// single quotes with embedded single quotes escaped (review 12-26 v3: `--name Work Day` broke on copy).
    static func shellQuote(_ s: String) -> String {
        let safe = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_./:,=+@")
        if !s.isEmpty, s.unicodeScalars.allSatisfy({ safe.contains($0) }) { return s }
        return "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// Pads using display width (CJK = 2 columns).
    static func pad(_ s: String, _ width: Int) -> String {
        let w = s.unicodeScalars.reduce(0) { $0 + ($1.value > 0x2E80 ? 2 : 1) }
        return s + String(repeating: " ", count: max(0, width - w))
    }
}

func phaseText(_ v: ShortWindowView, calendar: Calendar) -> String {
    switch v.phase {
    case .active:
        let r = v.resetsAt.map { Fmt.time($0, calendar: calendar) } ?? "?"
        return tr("进行中 · 已用 \(Fmt.pct(v.usedPercent)) · 约 \(r) 刷新", "running · \(Fmt.pct(v.usedPercent)) used · refreshes around \(r)") + (v.confirmed ? tr("（已确认）", " (confirmed)") : "")
    case .unanchored:
        return v.confirmed ? tr("空闲（未开窗，已确认）", "idle (no window, confirmed)") : tr("可能空闲（未开窗；需要第二次读数确认）", "probably idle (needs a second read to confirm)")
    case .notApplicable:
        return tr("当前账号没有短周期窗口", "this account has no short window")
    case .unknown:
        return tr("未知（\(v.evidence)）", "unknown (\(v.evidence))")
    }
}
