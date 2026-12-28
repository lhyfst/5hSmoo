import Foundation

public struct SendResult: Equatable, Sendable {
    public enum Exit: String, Sendable {
        case ok
        case nonzero
        case timeout
        case launchFailed = "launch_failed"
    }

    public var exit: Exit
    public var exitCode: Int32?
    public var durationSeconds: Double
    /// Output mentioned a usage or rate limit. The raw text is never stored.
    public var usageLimitHint: Bool
    /// A `turn.failed` / `error` event was seen in the JSON event stream.
    public var turnFailed: Bool

    public init(exit: Exit, exitCode: Int32? = nil, durationSeconds: Double = 0, usageLimitHint: Bool = false, turnFailed: Bool = false) {
        self.exit = exit
        self.exitCode = exitCode
        self.durationSeconds = durationSeconds
        self.usageLimitHint = usageLimitHint
        self.turnFailed = turnFailed
    }
}

/// Sends the one request that starts a short window. Implementations must send at most once per call.
public protocol AnchorSender: Sendable {
    /// The exact command line, for dry runs and diagnostics.
    var commandLine: [String] { get }
    func send(timeout: TimeInterval) -> SendResult
}

/// Minimal official-CLI request: no user config (so the built-in `openai` provider and ChatGPT login are used),
/// no rules, no saved session, read-only sandbox in an empty directory.
public struct CodexExecSender: AnchorSender {
    public static let prompt = "Reply with OK."
    /// Variables that could reroute the request to pay-as-you-go API billing or another endpoint.
    public static let strippedEnvironment: Set<String> = [
        "OPENAI_API_KEY", "OPENAI_BASE_URL", "OPENAI_API_BASE", "OPENAI_ORG_ID", "OPENAI_ORGANIZATION",
        "OPENAI_PROJECT", "CODEX_API_KEY", "AZURE_OPENAI_API_KEY", "AZURE_OPENAI_ENDPOINT",
    ]

    public var executable: String
    public var workingDirectory: String
    public var model: String?
    public var baseEnvironment: [String: String]

    public init(executable: String, workingDirectory: String, model: String? = nil,
                baseEnvironment: [String: String] = ProcessInfo.processInfo.environment) {
        self.executable = executable
        self.workingDirectory = workingDirectory
        self.model = model
        self.baseEnvironment = baseEnvironment
    }

    public var arguments: [String] {
        var args = ["exec", "--ignore-user-config", "--ignore-rules", "--ephemeral", "--skip-git-repo-check",
                    "-s", "read-only", "--json", "--color", "never", "-C", workingDirectory]
        if let model, !model.isEmpty { args += ["-m", model] }
        args.append(CodexExecSender.prompt)
        return args
    }

    public var environment: [String: String] {
        var env = baseEnvironment.filter { !CodexExecSender.strippedEnvironment.contains($0.key) }
        let path = env["PATH"] ?? ""
        if !path.split(separator: ":").contains("/usr/bin") {
            env["PATH"] = path.isEmpty ? "/usr/bin:/bin:/usr/sbin:/sbin" : path + ":/usr/bin:/bin:/usr/sbin:/sbin"
        }
        return env
    }

    public var commandLine: [String] { [executable] + arguments }

    public func send(timeout: TimeInterval) -> SendResult {
        let started = Date()
        let output: BoundedProcess.Output
        do {
            output = try BoundedProcess.run(executable: executable, arguments: arguments, environment: environment,
                                            currentDirectory: workingDirectory, timeout: timeout)
        } catch {
            return SendResult(exit: .launchFailed, durationSeconds: Date().timeIntervalSince(started))
        }
        let duration = Date().timeIntervalSince(started)
        let (limitHint, failed) = CodexExecSender.classify(stdout: output.stdout, stderr: output.stderr)
        if output.timedOut {
            return SendResult(exit: .timeout, exitCode: nil, durationSeconds: duration, usageLimitHint: limitHint, turnFailed: failed)
        }
        return SendResult(exit: output.status == 0 ? .ok : .nonzero, exitCode: output.status, durationSeconds: duration,
                          usageLimitHint: limitHint, turnFailed: failed)
    }

    /// Looks for failure events and limit wording; never returns or stores the text itself.
    static func classify(stdout: String, stderr: String) -> (usageLimitHint: Bool, turnFailed: Bool) {
        var failed = false
        for line in stdout.split(separator: "\n") {
            guard let data = line.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let type = obj["type"] as? String else { continue }
            if type == "turn.failed" || type == "error" { failed = true }
        }
        let text = (stdout + "\n" + stderr).lowercased()
        let hints = ["usage limit", "usagelimitexceeded", "usage_limit", "rate limit", "ratelimitexceeded", "rate_limit_exceeded"]
        return (hints.contains { text.contains($0) }, failed)
    }
}

/// Process runner with a hard timeout and bounded output capture (no pipe-buffer deadlocks).
enum BoundedProcess {
    struct Output {
        var status: Int32
        var stdout: String
        var stderr: String
        var timedOut: Bool
    }

    static let maxCapture = 512 * 1024

    static func run(executable: String, arguments: [String], environment: [String: String]?, currentDirectory: String?,
                    timeout: TimeInterval) throws -> Output {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        if let environment { process.environment = environment }
        if let currentDirectory { process.currentDirectoryURL = URL(fileURLWithPath: currentDirectory) }
        process.standardInput = FileHandle.nullDevice
        let out = Pipe(), err = Pipe()
        process.standardOutput = out
        process.standardError = err

        let lock = NSLock()
        var outData = Data(), errData = Data()
        out.fileHandleForReading.readabilityHandler = { h in
            let d = h.availableData
            lock.lock(); if outData.count < maxCapture { outData.append(d.prefix(maxCapture - outData.count)) }; lock.unlock()
        }
        err.fileHandleForReading.readabilityHandler = { h in
            let d = h.availableData
            lock.lock(); if errData.count < maxCapture { errData.append(d.prefix(maxCapture - errData.count)) }; lock.unlock()
        }
        let done = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in done.signal() }
        try process.run()

        var timedOut = false
        if done.wait(timeout: .now() + timeout) == .timedOut {
            timedOut = true
            process.terminate()
            if done.wait(timeout: .now() + 3) == .timedOut {
                kill(process.processIdentifier, SIGKILL)
                _ = done.wait(timeout: .now() + 3)
            }
        }
        out.fileHandleForReading.readabilityHandler = nil
        err.fileHandleForReading.readabilityHandler = nil
        let restOut = (try? out.fileHandleForReading.readToEnd()) ?? nil
        let restErr = (try? err.fileHandleForReading.readToEnd()) ?? nil
        lock.lock()
        if let r = restOut, outData.count < maxCapture { outData.append(r.prefix(maxCapture - outData.count)) }
        if let r = restErr, errData.count < maxCapture { errData.append(r.prefix(maxCapture - errData.count)) }
        let o = String(decoding: outData, as: UTF8.self), e = String(decoding: errData, as: UTF8.self)
        lock.unlock()
        return Output(status: process.isRunning ? -1 : process.terminationStatus, stdout: o, stderr: e, timedOut: timedOut)
    }
}
