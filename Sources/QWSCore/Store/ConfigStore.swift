import Foundation

public struct StrategySelection: Codable, Equatable, Sendable {
    public var id: String
    public var parameters: [String: Double]

    public init(id: String, parameters: [String: Double] = [:]) {
        self.id = id
        self.parameters = parameters
    }
}

/// Separate, explicit grants. All off until the user turns them on.
public struct AutomationConsent: Codable, Equatable, Sendable {
    /// The current rule: automatic opening follows this Mac's plan and uses the *currently signed-in*, eligible
    /// personal Codex login. There is no long-term account binding (launch scope 12-26): switching to another eligible
    /// account keeps the rule. Identity is still checked inside every single run.
    public static let currentRuleVersion = 2

    /// May the app send window-starting requests on its own?
    public var backgroundRequests: Bool = false
    public var launchAtLogin: Bool = false
    public var notifications: Bool = false
    /// Kept only to read older configs; never a condition for sending any more.
    public var authorizedAccountTag: String? = nil
    /// Which consent wording the user accepted. Older versions (< 2) promised "only for account A": an upgrade must
    /// not silently widen that, so they are asked once ("use the machine rule / view only").
    public var ruleVersion: Int = 0
    /// Resume interrupted conversations after the 5-hour quota comes back (separate switch, off by default).
    public var autoContinue: Bool = false
    /// Look-back window for interrupted conversations, 1…72 hours.
    public var autoContinueHours: Int = 24
    /// When the user first turned auto-continue on (shown in the history; not a filter).
    public var autoContinueSince: Date? = nil
    /// An imported schedule or an old platform's flags do not grant permission on this Windows installation.
    public var windowsOpeningInstallation: String? = nil
    public var windowsContinuationInstallation: String? = nil

    public init(backgroundRequests: Bool = false, launchAtLogin: Bool = false, notifications: Bool = false,
                authorizedAccountTag: String? = nil, ruleVersion: Int = 0) {
        self.backgroundRequests = backgroundRequests
        self.launchAtLogin = launchAtLogin
        self.notifications = notifications
        self.authorizedAccountTag = authorizedAccountTag
        self.ruleVersion = ruleVersion
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        backgroundRequests = (try? c.decodeIfPresent(Bool.self, forKey: .backgroundRequests)) ?? false
        launchAtLogin = (try? c.decodeIfPresent(Bool.self, forKey: .launchAtLogin)) ?? false
        notifications = (try? c.decodeIfPresent(Bool.self, forKey: .notifications)) ?? false
        authorizedAccountTag = try? c.decodeIfPresent(String.self, forKey: .authorizedAccountTag)
        ruleVersion = (try? c.decodeIfPresent(Int.self, forKey: .ruleVersion)) ?? 0
        autoContinue = (try? c.decodeIfPresent(Bool.self, forKey: .autoContinue)) ?? false
        autoContinueHours = min(72, max(1, (try? c.decodeIfPresent(Int.self, forKey: .autoContinueHours)) ?? 24))
        autoContinueSince = try? c.decodeIfPresent(Date.self, forKey: .autoContinueSince)
        windowsOpeningInstallation = try? c.decodeIfPresent(String.self, forKey: .windowsOpeningInstallation)
        windowsContinuationInstallation = try? c.decodeIfPresent(String.self, forKey: .windowsContinuationInstallation)
    }

    /// Automatic opening is on under a rule the user has actually accepted.
    public var openingAccepted: Bool { backgroundRequests && ruleVersion >= Self.currentRuleVersion }
    /// On from an older version that promised a single account: ask once before sending again.
    public var needsRuleConfirmation: Bool { backgroundRequests && ruleVersion < Self.currentRuleVersion }
}

/// "Pause for today": until the next local midnight of the plan's time zone. Separate from the indefinite pause,
/// which wins. Only stops new triggers; never re-sends anything that was skipped meanwhile.
public struct TemporaryPause: Codable, Equatable, Sendable {
    public var until: Date
    public init(until: Date) { self.until = until }
    public func isActive(at now: Date) -> Bool { now < until }
}

/// The one configuration file shared by the app and the CLI.
public struct AppConfig: Codable, Equatable, Sendable {
    public static let currentSchema = 2

    public var schemaVersion: Int = 1
    public var opening = OpeningSettings()
    /// Incremented on every write; writers may require an expected revision to avoid silent overwrites.
    public var revision: Int = 0
    public var plan: Plan = Plan()
    /// nil = observe only. No default strategy is chosen on the user's behalf.
    public var strategy: StrategySelection? = nil
    public var paused: Bool = false
    /// "Pause for today" (nil = none). The indefinite `paused` wins.
    public var pausedUntil: TemporaryPause? = nil
    public var automation: AutomationConsent = AutomationConsent()
    public var safety: SafetyPolicy = SafetyPolicy()
    /// Explicit Codex executable; nil = auto-discover.
    public var codexPath: String? = nil
    /// Model for the minimal open-window request; nil = Codex's built-in default.
    public var anchorModel: String? = nil
    /// When the first-run setup was completed (nil = never shown / existing CLI setup).
    public var onboardedAt: Date? = nil
    /// Named daily refresh plans; `plan` above is derived from the active one.
    public var profiles: [RefreshProfile] = []
    public var activeProfileID: String? = nil
    /// Distinguishes the original (end-based) built-in template from subsequent, intentional local edits.
    private var standardDayVersion: Int = 2
    /// Interface language (nil = default, Simplified Chinese). Changing it never touches plans or schedules.
    public var language: Lang? = nil
    /// Local AC power preference, not a grant to open windows or continue a conversation.
    public var keepAwakeOnAC = false

    /// A saved blank profile is an intentional schedule with no targets, not a new installation.
    public var needsOnboarding: Bool { !opening.configured && onboardedAt == nil && profiles.isEmpty && plan.isEmpty }

    /// Paused indefinitely, or paused for today and still before the end of the pause.
    public func isPaused(at now: Date) -> Bool { paused || (pausedUntil?.isActive(at: now) ?? false) }

    /// Everything that affects what may be sent. A change during the pre-send checks cancels the run; changes to
    /// display and power preferences do not.
    public var dispatchSignature: String {
        var c = self
        c.language = nil
        c.keepAwakeOnAC = false
        for i in c.profiles.indices { c.profiles[i].recommendationSource = nil }
        c.revision = 0
        c.updatedAt = nil
        c.updatedBy = nil
        let data = (try? JSONEncoder.sorted.encode(c)) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }
    public var updatedAt: Date? = nil
    public var updatedBy: String? = nil

    public init() {}

    /// Lenient: fields added in later versions fall back to their defaults when missing.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = AppConfig()
        schemaVersion = try c.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? d.schemaVersion
        if schemaVersion == Self.currentSchema {
            opening = try c.decode(OpeningSettings.self, forKey: .opening)
        } else {
            opening = try c.decodeIfPresent(OpeningSettings.self, forKey: .opening) ?? d.opening
        }
        revision = try c.decodeIfPresent(Int.self, forKey: .revision) ?? d.revision
        plan = try c.decodeIfPresent(Plan.self, forKey: .plan) ?? d.plan
        strategy = try c.decodeIfPresent(StrategySelection.self, forKey: .strategy)
        paused = try c.decodeIfPresent(Bool.self, forKey: .paused) ?? d.paused
        pausedUntil = try? c.decodeIfPresent(TemporaryPause.self, forKey: .pausedUntil)
        automation = try c.decodeIfPresent(AutomationConsent.self, forKey: .automation) ?? d.automation
        safety = try c.decodeIfPresent(SafetyPolicy.self, forKey: .safety) ?? d.safety
        codexPath = try c.decodeIfPresent(String.self, forKey: .codexPath)
        anchorModel = try c.decodeIfPresent(String.self, forKey: .anchorModel)
        onboardedAt = try c.decodeIfPresent(Date.self, forKey: .onboardedAt)
        profiles = try c.decodeIfPresent([RefreshProfile].self, forKey: .profiles) ?? []
        activeProfileID = try c.decodeIfPresent(String.self, forKey: .activeProfileID)
        language = try? c.decodeIfPresent(Lang.self, forKey: .language)
        keepAwakeOnAC = (try? c.decode(Bool.self, forKey: .keepAwakeOnAC)) ?? false
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt)
        updatedBy = try c.decodeIfPresent(String.self, forKey: .updatedBy)
        standardDayVersion = try c.decodeIfPresent(Int.self, forKey: .standardDayVersion) ?? 1
        if standardDayVersion < d.standardDayVersion {
            upgradeOriginalStandardDayIfNeeded()
            standardDayVersion = d.standardDayVersion
        }
    }
}

/// A period when the Mac was asleep: the app cannot act during it.
public struct SleepWindow: Codable, Equatable, Sendable {
    public var start: Date
    /// nil while still asleep (or if the wake event was never seen).
    public var end: Date?

    public init(start: Date, end: Date? = nil) {
        self.start = start
        self.end = end
    }

    public var isOpen: Bool { end == nil }
    public func duration(until now: Date) -> TimeInterval { (end ?? now).timeIntervalSince(start) }
}

/// A planned open-window action that could not be taken, with a machine-readable reason.
public struct MissedAnchor: Codable, Equatable, Sendable {
    public var plannedAt: Date
    public var detectedAt: Date
    /// `sleep` = the Mac was asleep and woke up afterwards.
    public var reason: String

    public init(plannedAt: Date, detectedAt: Date, reason: String) {
        self.plannedAt = plannedAt
        self.detectedAt = detectedAt
        self.reason = reason
    }
}

/// Small runtime state (not configuration): recent sanitized readings, sleep history, and a local salt.
/// Optional history fields decode leniently; an existing installation must retain its nonempty identity salt.
public struct RuntimeState: Codable, Equatable, Sendable {
    public var recentReadings: [QuotaReading] = []
    public var installSalt: String = UUID().uuidString
    /// Most recent last: [{start, end?}] — sleep windows, trimmed to the last 8.
    public var sleepWindows: [SleepWindow] = []
    /// The next open-window time the strategy intends, as of the last evaluation.
    public var plannedAnchor: Date?
    /// Recent actions that were not taken because of sleep, newest last (max 5).
    public var missedAnchors: [MissedAnchor] = []
    /// Notification de-duplication and the "ran out → came back" tracker.
    public var notices: NoticeMemory = NoticeMemory()

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        recentReadings = (try? c.decodeIfPresent([QuotaReading].self, forKey: .recentReadings)) ?? []
        installSalt = try c.decode(String.self, forKey: .installSalt)
        guard !installSalt.isEmpty else {
            throw DecodingError.dataCorruptedError(forKey: .installSalt, in: c, debugDescription: "Empty installation salt")
        }
        sleepWindows = (try? c.decodeIfPresent([SleepWindow].self, forKey: .sleepWindows)) ?? []
        plannedAnchor = try? c.decodeIfPresent(Date.self, forKey: .plannedAnchor)
        missedAnchors = (try? c.decodeIfPresent([MissedAnchor].self, forKey: .missedAnchors)) ?? []
        notices = (try? c.decodeIfPresent(NoticeMemory.self, forKey: .notices)) ?? NoticeMemory()
    }

    public mutating func record(_ reading: QuotaReading, keep: Int = 4) {
        recentReadings.append(reading)
        if recentReadings.count > keep { recentReadings.removeFirst(recentReadings.count - keep) }
    }

    /// The most recent complete sleep window, if any.
    public var lastClosedSleep: SleepWindow? { sleepWindows.last { !$0.isOpen } }

    /// Woke from a recorded sleep within the last `within` seconds.
    public func justWoke(at now: Date, within: TimeInterval = 30 * 60) -> Bool {
        guard let end = lastClosedSleep?.end else { return false }
        return now >= end && now.timeIntervalSince(end) <= within
    }

    public mutating func beginSleep(at date: Date) {
        if let last = sleepWindows.last, last.isOpen { return }
        sleepWindows.append(SleepWindow(start: date))
        if sleepWindows.count > 8 { sleepWindows.removeFirst(sleepWindows.count - 8) }
    }

    public mutating func endSleep(at date: Date) {
        guard let i = sleepWindows.lastIndex(where: \.isOpen) else { return }
        sleepWindows[i].end = max(date, sleepWindows[i].start)
    }

    /// Remembers the intended anchor; returns true when it changed materially (so callers can avoid disk churn).
    @discardableResult
    public mutating func notePlannedAnchor(_ date: Date?) -> Bool {
        if let a = plannedAnchor, let b = date, abs(a.timeIntervalSince(b)) < 60 { return false }
        if plannedAnchor == nil && date == nil { return false }
        plannedAnchor = date
        return true
    }

    /// If the intended anchor fell inside a sleep window that has ended, record why it was not taken
    /// and clear it. Returns the miss, if any. Deliberately never reschedules a late anchor.
    @discardableResult
    public mutating func reconcileMissedAnchor(now: Date) -> MissedAnchor? {
        guard let planned = plannedAnchor else { return nil }
        let covering = sleepWindows.first { w in
            guard w.start <= planned else { return false }
            guard let end = w.end else { return false }
            return planned <= end && end <= now
        }
        guard let w = covering else {
            if now.timeIntervalSince(planned) > 3600 { plannedAnchor = nil }
            return nil
        }
        plannedAnchor = nil
        let miss = MissedAnchor(plannedAt: planned, detectedAt: w.end ?? now, reason: "sleep")
        missedAnchors.append(miss)
        if missedAnchors.count > 5 { missedAnchors.removeFirst(missedAnchors.count - 5) }
        return miss
    }
}

public enum StoreError: Error, CustomStringConvertible, Equatable {
    case revisionConflict(expected: Int, actual: Int)
    case invalidPlan([PlanIssue])
    case unsupportedSchema(Int)
    case io(String)
    /// A data file exists but cannot be decoded; it is left untouched.
    case corrupt(String)

    public var description: String {
        switch self {
        case .revisionConflict(let e, let a):
            return "配置已被修改（期望修订号 \(e)，当前 \(a)）；请重新预览后再应用"
        case .invalidPlan(let issues):
            return "计划无效：" + issues.map { "[\($0.scope)] \($0.message)" }.joined(separator: "；")
        case .unsupportedSchema(let v):
            return "配置文件版本 \(v) 比本程序新，请升级"
        case .io(let m):
            return "读写配置失败：\(m)"
        case .corrupt("anchors.json"):
            return tr("anchors.json 已损坏，自动开窗已暂停。原文件已保留；可运行 smoo repair ledger 将它移到一旁后恢复。",
                      "anchors.json is damaged; automatic opening is paused. The original is intact. Run smoo repair ledger to set it aside and resume.")
        case .corrupt("state.json"):
            return tr("state.json 已损坏或缺少安装标识，无法安全更新状态。原文件已保留；请从备份恢复该文件。",
                      "state.json is damaged or missing the installation ID. State cannot be updated safely. The original is intact; restore it from a backup.")
        case .corrupt(let file):
            return tr("无法读取 \(file)。原文件已保留；请从备份恢复该文件。",
                      "Cannot read \(file). The original is intact; restore it from a backup.")
        }
    }
}

public final class ConfigStore: @unchecked Sendable {
    public let directory: URL

    #if os(Windows)
    public init(directory: URL) { self.directory = directory }
    public convenience init() throws { try self.init(directory: Self.defaultDirectory()) }

    /// Never fall back to the working directory (it can be System32 for background tasks).
    public static func defaultDirectory() throws -> URL {
        try windowsDirectory(environment: ProcessInfo.processInfo.environment)
    }

    static func windowsDirectory(environment: [String: String]) throws -> URL {
        // Windows environment names are case-insensitive. Require a drive-qualified path with a
        // directory, not a drive-relative, device, or network share path with different lock/ACL semantics.
        func value(_ name: String) -> String? {
            environment.first { $0.key.caseInsensitiveCompare(name) == .orderedSame }?.value
        }
        let override = value("QWS_HOME").flatMap { $0.isEmpty ? nil : $0 }
        let source = override ?? value("LOCALAPPDATA") ?? ""
        let path = source.replacingOccurrences(of: "\\", with: "/")
        let parts = path.split(separator: "/")
        guard let drive = parts.first, drive.count == 2, let letter = drive.first, letter.isASCII, letter.isLetter,
              drive.last == ":", path.hasPrefix("\(drive)/"), parts.count > 1,
              !parts.contains("."), !parts.contains(".."), !path.utf8.contains(0) else {
            throw StoreError.io("请将 QWS_HOME 或 LOCALAPPDATA 设为当前用户专用的绝对本地目录 (a private absolute Windows data directory is required)")
        }
        let base = URL(fileURLWithPath: path, isDirectory: true)
        return override == nil ? base.appendingPathComponent("5hSmoo", isDirectory: true) : base
    }
    #else
    public init(directory: URL = ConfigStore.defaultDirectory()) {
        self.directory = directory
    }

    /// `$QWS_HOME` if set (development/tests), else `~/Library/Application Support/<name>`, where `<name>` is
    /// `QuotaWindowScheduler`, or the `QWSDataDirectoryName` declared by the enclosing app bundle. Development
    /// bundles declare `QuotaWindowScheduler-Dev`, so a test build never reads or writes the daily configuration
    /// (review 12-26 v2). The CLI inside a bundle (`…/Contents/Resources/bin/smoo`) follows its bundle.
    public static func defaultDirectory() -> URL {
        if let override = ProcessInfo.processInfo.environment["QWS_HOME"], !override.isEmpty {
            return URL(fileURLWithPath: (override as NSString).expandingTildeInPath, isDirectory: true)
        }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent(dataDirectoryName(), isDirectory: true)
    }

    static func dataDirectoryName() -> String {
        let fallback = "QuotaWindowScheduler"
        // The main bundle (the app itself), else the app bundle that contains this executable (the bundled CLI).
        if let name = Bundle.main.object(forInfoDictionaryKey: "QWSDataDirectoryName") as? String, isSafeName(name) { return name }
        var url = URL(fileURLWithPath: CommandLine.arguments.first ?? "").resolvingSymlinksInPath()
        for _ in 0..<5 {
            url.deleteLastPathComponent()
            if url.pathExtension == "app" {
                if let name = Bundle(url: url)?.object(forInfoDictionaryKey: "QWSDataDirectoryName") as? String, isSafeName(name) {
                    return name
                }
                break
            }
        }
        return fallback
    }

    private static func isSafeName(_ s: String) -> Bool {
        !s.isEmpty && !s.contains("/") && !s.hasPrefix(".") && s.count <= 64
    }

    #endif

    public var configURL: URL { directory.appendingPathComponent("config.json") }
    public var stateURL: URL { directory.appendingPathComponent("state.json") }
    public var historyURL: URL { directory.appendingPathComponent("history.jsonl") }
    var lockURL: URL { directory.appendingPathComponent(".lock") }

    static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        e.dateEncodingStrategy = .iso8601
        return e
    }()

    static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()

    public func load() throws -> AppConfig { try readConfig().config }

    private func readConfig() throws -> (config: AppConfig, data: Data?) {
        do {
            let data = try Data(contentsOf: configURL)
            let config = try ConfigStore.decoder.decode(AppConfig.self, from: data)
            if config.schemaVersion > AppConfig.currentSchema { throw StoreError.unsupportedSchema(config.schemaVersion) }
            var synced = config
            // The engine plan always follows the active profile, even if the stored copy is older.
            if !synced.profiles.isEmpty { synced.syncPlanFromActiveProfile() }
            return (synced, data)
        } catch let e as CocoaError where e.code == .fileReadNoSuchFile {
            return (AppConfig(), nil)
        } catch let e as StoreError {
            throw e
        } catch {
            throw StoreError.io("\(configURL.lastPathComponent): \(error.localizedDescription)")
        }
    }

    /// An invalid plan must never trap the user in automation. Build the only permitted changes from
    /// the locked original, so neither an unrelated edit nor a new field can ride along with a revocation.
    private func onlyRestrictsAutomation(_ config: AppConfig, from original: AppConfig, now: Date) -> Bool {
        var allowed = original
        if !config.automation.backgroundRequests {
            allowed.automation.backgroundRequests = false
            if config.automation.windowsOpeningInstallation == nil { allowed.automation.windowsOpeningInstallation = nil }
        }
        if !config.automation.autoContinue {
            allowed.automation.autoContinue = false
            if config.automation.autoContinueSince == nil { allowed.automation.autoContinueSince = nil }
            if config.automation.windowsContinuationInstallation == nil { allowed.automation.windowsContinuationInstallation = nil }
        }
        if config.paused { allowed.paused = true }
        if let pause = config.pausedUntil, pause.until > now, pause.until > (original.pausedUntil?.until ?? now) {
            allowed.pausedUntil = pause
        }
        return config != original && config == allowed
    }

    /// Decoding synchronizes the active plan and normalizes marks. A stop operation is not a repair:
    /// preserve the original, potentially malformed schedules and any unrecognized fields on disk.
    private func writeRestriction(_ config: AppConfig, from original: AppConfig, data: Data) throws {
        do {
            guard var raw = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let saved = try JSONSerialization.jsonObject(with: Self.encoder.encode(config)) as? [String: Any] else {
                throw StoreError.corrupt(configURL.lastPathComponent)
            }
            for key in ["revision", "updatedAt", "updatedBy"] { raw[key] = saved[key] }
            if config.paused != original.paused { raw["paused"] = saved["paused"] }
            if config.pausedUntil != original.pausedUntil { raw["pausedUntil"] = saved["pausedUntil"] }
            if config.automation != original.automation {
                var grants = raw["automation"] as? [String: Any] ?? [:]
                let before = original.automation, after = config.automation
                if before.backgroundRequests != after.backgroundRequests { grants["backgroundRequests"] = false }
                if before.autoContinue != after.autoContinue { grants["autoContinue"] = false }
                if before.autoContinueSince != after.autoContinueSince { grants["autoContinueSince"] = nil }
                if before.windowsOpeningInstallation != after.windowsOpeningInstallation { grants["windowsOpeningInstallation"] = nil }
                if before.windowsContinuationInstallation != after.windowsContinuationInstallation { grants["windowsContinuationInstallation"] = nil }
                raw["automation"] = grants
            }
            let output = try JSONSerialization.data(withJSONObject: raw, options: [.prettyPrinted, .sortedKeys])
            try StoreFiles.writeAtomically(output, to: configURL)
        } catch {
            throw StoreError.io("\(configURL.lastPathComponent): \(error.localizedDescription)")
        }
    }

    /// Read-modify-write under an exclusive cross-process lock. Validates the plan and bumps the revision.
    @discardableResult
    public func update(expectRevision: Int? = nil, by actor: String, now: Date = Date(),
                       _ mutate: (inout AppConfig) throws -> Void) throws -> AppConfig {
        try withLock {
            let (original, data) = try readConfig()
            if let expected = expectRevision, expected != original.revision {
                throw StoreError.revisionConflict(expected: expected, actual: original.revision)
            }
            guard original.revision < Int.max else { throw StoreError.corrupt(configURL.lastPathComponent) }
            var config = original
            try mutate(&config)
            let issues = config.plan.validate() + config.profileIssues + config.opening.issues
            if !issues.isEmpty && !onlyRestrictsAutomation(config, from: original, now: now) {
                throw StoreError.invalidPlan(issues)
            }
            config.revision = original.revision + 1
            config.updatedAt = Date(timeIntervalSince1970: now.timeIntervalSince1970.rounded(.down))
            config.updatedBy = actor
            if !issues.isEmpty, let data {
                try writeRestriction(config, from: original, data: data)
            } else {
                try write(config, to: configURL)
            }
            return config
        }
    }

    /// Only absence means a new installation; never replace an existing file on read or decode failure.
    private func readExistingState() throws -> RuntimeState? {
        let data: Data
        do { data = try Data(contentsOf: stateURL) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { return nil }
        catch { throw StoreError.io("\(stateURL.lastPathComponent): \(error.localizedDescription)") }
        do { return try ConfigStore.decoder.decode(RuntimeState.self, from: data) }
        catch { throw StoreError.corrupt(stateURL.lastPathComponent) }
    }

    /// Read-only fallback for display; writers use the checked read under the lock.
    public func loadState() -> RuntimeState { (try? readExistingState()) ?? RuntimeState() }

    /// Evaluate Windows grants without creating a data directory, salt or schedule. Never expose the token in CLI output.
    public func windowsGrants(for config: AppConfig) -> (opening: Bool, continuation: Bool) {
        let a = config.automation
        guard a.windowsOpeningInstallation != nil || a.windowsContinuationInstallation != nil,
              let state = try? readExistingState(), !state.installSalt.isEmpty else { return (false, false) }
        return (a.openingAccepted && a.windowsOpeningInstallation == state.installSalt,
                a.autoContinue && a.autoContinueSince != nil && a.windowsContinuationInstallation == state.installSalt)
    }

    /// The local salt used to turn the backend account id into an opaque tag. It must be the same for every read
    /// path and every process, from the very first read (review 12-26 v3: a temporary salt made the first and second
    /// reads of one account look like two accounts). Created once under the lock and saved before it is used;
    /// throws if it cannot be saved, so callers can stop instead of guessing.
    public func installSalt() throws -> String {
        try withLock {
            if let state = try readExistingState() { return state.installSalt }
            let state = RuntimeState()
            try write(state, to: stateURL)
            return state.installSalt
        }
    }

    public func updateState(_ mutate: (inout RuntimeState) -> Void) throws -> RuntimeState {
        try withLock {
            var state = try readExistingState() ?? RuntimeState()
            mutate(&state)
            try write(state, to: stateURL)
            return state
        }
    }

    // MARK: - Reading history (append-only JSONL, local only)

    static let historyEncoder: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys]
        e.dateEncodingStrategy = .iso8601
        return e
    }()

    /// Appends one sanitized reading. Older than `historyRetentionDays` samples are trimmed when the
    /// file grows past `historyCompactThreshold`.
    public func appendHistory(_ sample: HistorySample, now: Date = Date()) throws {
        try withLock {
            try ensureDirectory()
            let line = try ConfigStore.historyEncoder.encode(sample)
            try StoreFiles.appendLine(line, to: historyURL)
            let size = (try? FileManager.default.attributesOfItem(atPath: historyURL.path)[.size] as? NSNumber)?.intValue ?? 0
            if size > ConfigStore.historyCompactThreshold {
                try compactHistoryUnlocked(now: now)
            }
        }
    }

    /// All readable samples, oldest first. Malformed lines are skipped.
    public func loadHistory() -> [HistorySample] {
        (try? readHistoryChecked()) ?? []
    }

    private func readHistoryChecked() throws -> [HistorySample] {
        try StoreFiles.readLines(HistorySample.self, from: historyURL).sorted { $0.reading.readAt < $1.reading.readAt }
    }

    public static let historyRetentionDays = 120
    public static let historyCompactThreshold = 4_000_000

    /// Drops samples older than `keepDays` and rewrites atomically. Safe to call directly (tests/admin).
    public func compactHistory(now: Date = Date(), keepDays: Int = ConfigStore.historyRetentionDays) throws {
        try withLock { try compactHistoryUnlocked(now: now, keepDays: keepDays) }
    }

    private func compactHistoryUnlocked(now: Date, keepDays: Int = ConfigStore.historyRetentionDays) throws {
        let cutoff = now.addingTimeInterval(-Double(keepDays) * 86_400)
        let kept = try readHistoryChecked().filter { $0.reading.readAt >= cutoff }
        var data = Data()
        for sample in kept {
            data.append(try ConfigStore.historyEncoder.encode(sample))
            data.append(0x0A)
        }
        try StoreFiles.writeAtomically(data, to: historyURL)
    }

    private func ensureDirectory() throws {
        do {
            try StoreFiles.createDirectory(at: directory)
        } catch {
            throw StoreError.io("无法创建 \(directory.path)：\(error.localizedDescription)")
        }
    }

    func write<T: Encodable>(_ value: T, to url: URL) throws {
        do {
            let data = try ConfigStore.encoder.encode(value)
            try StoreFiles.writeAtomically(data, to: url)
        } catch {
            throw StoreError.io("\(url.lastPathComponent): \(error.localizedDescription)")
        }
    }

    func withLock<T>(_ body: () throws -> T) throws -> T {
        try ensureDirectory()
        return try ExclusiveFileLock.withLock(at: lockURL, body)
    }
}

extension JSONEncoder {
    /// Deterministic encoding for comparisons (sorted keys, ISO dates).
    static let sorted: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys]
        e.dateEncodingStrategy = .iso8601
        return e
    }()
}
