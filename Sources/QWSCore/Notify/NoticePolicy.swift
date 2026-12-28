import Foundation

/// A system notification the app may show. Only when something is wrong and the user can act on it
/// (user decision 2026-12-25: no "quota restored" or success notifications).
public struct AppNotice: Equatable, Sendable {
    public var key: String
    public var title: String
    public var body: String
}

/// What the policy remembers between evaluations (stored in `RuntimeState`).
public struct NoticeMemory: Codable, Equatable, Sendable {
    public var consecutiveReadFailures: Int = 0
    /// Issues already notified and not yet resolved — never notified twice.
    public var active: Set<String> = []

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        consecutiveReadFailures = (try? c.decodeIfPresent(Int.self, forKey: .consecutiveReadFailures)) ?? 0
        active = (try? c.decodeIfPresent(Set<String>.self, forKey: .active)) ?? []
    }
}

public struct NoticeInput: Sendable {
    public var now: Date
    public var notificationsEnabled: Bool
    public var automationOn: Bool
    /// Latest live reading; nil when this read failed.
    public var reading: QuotaReading?
    public var readFailed: Bool
    public var runtimeMissing: Bool
    public var accountType: String?
    public var attempts: [AnchorAttempt]
    /// The anchor ledger exists but cannot be read: dispatch is stopped until repaired.
    public var ledgerCorrupt: Bool = false

    public init(now: Date, notificationsEnabled: Bool, automationOn: Bool, reading: QuotaReading?, readFailed: Bool,
                runtimeMissing: Bool = false, accountType: String? = nil, attempts: [AnchorAttempt] = []) {
        self.now = now
        self.notificationsEnabled = notificationsEnabled
        self.automationOn = automationOn
        self.reading = reading
        self.readFailed = readFailed
        self.runtimeMissing = runtimeMissing
        self.accountType = accountType
        self.attempts = attempts
    }
}

public enum NoticePolicy {
    /// Consecutive failed live reads (~10 min apart) before telling the user: about two hours.
    public static let readFailureThreshold = 12

    /// Updates `memory` and returns notices to show now (empty when notifications are off).
    public static func evaluate(_ input: NoticeInput, memory: inout NoticeMemory) -> [AppNotice] {
        var out: [AppNotice] = []
        func raise(_ key: String, _ title: String, _ body: String) {
            guard !memory.active.contains(key) else { return }
            memory.active.insert(key)
            out.append(AppNotice(key: key, title: title, body: body))
        }
        func resolve(_ key: String) { memory.active.remove(key) }

        // 2. Reads keep failing.
        if input.readFailed {
            memory.consecutiveReadFailures += 1
        } else {
            memory.consecutiveReadFailures = 0
            resolve("read_failing")
        }
        if input.runtimeMissing {
            if input.automationOn { raise("runtime", tr("找不到 Codex", "Codex not found"), tr("请确认 ChatGPT（Codex）桌面版已安装。在此之前不会自动开窗。", "Make sure the ChatGPT (Codex) desktop app is installed. Nothing will be opened until then.")) }
        } else {
            resolve("runtime")
            if input.automationOn && memory.consecutiveReadFailures >= readFailureThreshold {
                raise("read_failing", tr("暂时读不到 Codex 额度", "Cannot read the Codex quota"), tr("已连续约 2 小时读取失败，期间不会自动开窗。请检查网络或 Codex 登录。", "Reading has failed for about 2 hours; nothing is opened meanwhile. Check the network or your Codex login."))
            }
        }

        // 3. Not a subscription login: the 5-hour window does not apply.
        if let type = input.accountType {
            if type != "chatgpt" {
                if input.automationOn { raise("account", tr("自动开窗不可用", "Automatic opening unavailable"), tr("当前 Codex 不是 ChatGPT 订阅登录，5 小时额度窗口不适用。", "Codex is not signed in with a ChatGPT subscription; the 5-hour window does not apply.")) }
            } else {
                resolve("account")
            }
        }

        if input.ledgerCorrupt {
            if input.automationOn { raise("ledger_corrupt", tr("自动开窗已暂停", "Automatic opening paused"), tr("开窗记录文件损坏，为避免重复发送已停止自动开窗。运行 smoo repair ledger 后恢复。", "The open-window record is damaged; automatic opening stopped to avoid duplicates. Run smoo repair ledger to resume.")) }
        } else {
            resolve("ledger_corrupt")
        }

        // 4. The automation sends but nothing takes effect.
        let finished = input.attempts.filter { $0.status != .sending }
        if let last = finished.last, last.status == .confirmed || last.status == .preempted {
            resolve("anchor_failing")
        } else if input.automationOn, finished.count >= 2,
                  finished.suffix(2).allSatisfy({ [.failed, .notCounted, .unverified, .abandoned].contains($0.status) }) {
            raise("anchor_failing", tr("自动开窗没有成功", "Automatic opening did not work"), tr("最近两次开窗都没有生效。请打开 Codex，确认已用 ChatGPT 账号登录。", "The last two attempts did not take effect. Open Codex and check you are signed in with ChatGPT."))
        }

        return input.notificationsEnabled ? out : []
    }
}
