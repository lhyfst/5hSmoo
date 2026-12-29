import Foundation
#if os(Windows)
import WinSDK
#endif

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
        #if os(Windows)
        // Codex otherwise chooses api.openai.com when auth changes to an API key between the
        // last quota check and exec. Pin its native subscription endpoint; don't force a login
        // method (Codex can log the user out on a mismatch).
        args += ["-c", "model_provider=\"openai\"", "-c", "openai_base_url=\"https://chatgpt.com/backend-api/codex\""]
        #endif
        if let model, !model.isEmpty { args += ["-m", model] }
        args.append(CodexExecSender.prompt)
        return args
    }

    public var environment: [String: String] { Self.subscriptionEnvironment(baseEnvironment) }

    static func subscriptionEnvironment(_ base: [String: String]) -> [String: String] {
        #if os(Windows)
        // Default-deny credentials, endpoint overrides and alternate app-server selectors, including
        // future names. Keep Windows process/profile paths, the selected Codex home and test controls.
        let system: Set<String> = ["SYSTEMROOT", "WINDIR", "SYSTEMDRIVE", "PATH", "PATHEXT", "COMSPEC",
                                   "TEMP", "TMP", "USERPROFILE", "HOME", "HOMEDRIVE", "HOMEPATH", "APPDATA", "LOCALAPPDATA",
                                   "PROGRAMDATA", "PROGRAMFILES", "PROGRAMFILES(X86)", "COMMONPROGRAMFILES", "LANG", "TZ", "CODEX_HOME"]
        var env: [String: String] = [:]
        for (key, value) in base {
            let name = key.uppercased()
            if system.contains(name) || name.hasPrefix("QWS_") {
                // Foundation otherwise reinserts its own differently cased Path into the environment.
                env[name == "PATH" ? "Path" : name] = value
            }
        }
        return env
        #else
        var env = base.filter { !CodexExecSender.strippedEnvironment.contains($0.key) }
        let path = env["PATH"] ?? ""
        if !path.split(separator: ":").contains("/usr/bin") {
            env["PATH"] = path.isEmpty ? "/usr/bin:/bin:/usr/sbin:/sbin" : path + ":/usr/bin:/bin:/usr/sbin:/sbin"
        }
        return env
        #endif
    }

    public var commandLine: [String] { [executable] + arguments }

    public func send(timeout: TimeInterval) -> SendResult {
        let started = Date()
        #if os(Windows)
        // The store creates this directory, but another program could have populated or replaced it.
        // Do not clear it, follow a reparse point or launch anything from it in that case.
        let dir = workingDirectory.replacingOccurrences(of: "/", with: "\\")
        let flags = dir.withCString(encodedAs: UTF16.self) { GetFileAttributesW($0) }
        guard flags != DWORD.max, flags & DWORD(FILE_ATTRIBUTE_DIRECTORY) != 0,
              flags & DWORD(FILE_ATTRIBUTE_REPARSE_POINT) == 0,
              (try? FileManager.default.contentsOfDirectory(atPath: workingDirectory).isEmpty) == true,
              !executable.isEmpty, CodexRuntimeLocator.candidates(configured: executable, environment: [:]).first != nil,
              !arguments.contains(where: { $0.contains("\0") }) else { return SendResult(exit: .launchFailed) }
        #endif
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
        for line in stdout.split(whereSeparator: \.isNewline) { // CRLF is a single Swift Character.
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
        #if os(Windows)
        // FileHandle.nullDevice can be a write-only NUL handle on Windows. Provide actual readable EOF to noninteractive children.
        let input = Pipe()
        try input.fileHandleForWriting.close()
        process.standardInput = input
        #else
        process.standardInput = FileHandle.nullDevice
        #endif
        let out = Pipe(), err = Pipe()
        process.standardOutput = out
        process.standardError = err

        #if os(Windows)
        guard timeout.isFinite, timeout > 0 else { throw AppServerError.timeout("process") }
        try process.run()
        let deadline = DispatchTime.now() + timeout
        var stopDrainingAt: DispatchTime?
        var timedOut = false
        var outOpen = true, errOpen = true
        var outData = Data(), errData = Data()
        var buffer = [UInt8](repeating: 0, count: 16 * 1024)
        // Interleave nonblocking reads with a clock check. Even after either capture fills we
        // continue draining both pipes, so a verbose child cannot starve stderr or defeat timeout.
        func drain(_ handle: FileHandle, _ open: inout Bool, _ capture: inout Data) -> Bool {
            guard open else { return false }
            guard let chunk = WindowsPipeReader.next(handle, buffer: &buffer) else { open = false; return false }
            capture.append(chunk.prefix(maxCapture - capture.count))
            return !chunk.isEmpty
        }
        while true {
            let gotOut = drain(out.fileHandleForReading, &outOpen, &outData)
            let gotErr = drain(err.fileHandleForReading, &errOpen, &errData)
            let now = DispatchTime.now()
            let running = process.isRunning
            if !running && !outOpen && !errOpen { break }
            if stopDrainingAt == nil {
                if !running { stopDrainingAt = now + 1 } // A descendant may have inherited a writer.
                else if now >= deadline {
                    timedOut = true
                    process.terminate() // Foundation uses TerminateProcess, not POSIX signals.
                    stopDrainingAt = now + 1
                }
            } else if let end = stopDrainingAt, now >= end { timedOut = true; break }
            if !gotOut && !gotErr { Thread.sleep(forTimeInterval: 0.005) }
        }
        return Output(status: process.isRunning ? -1 : process.terminationStatus,
                      stdout: String(decoding: outData, as: UTF8.self), stderr: String(decoding: errData, as: UTF8.self), timedOut: timedOut)
        #else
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
        #endif
    }
}
