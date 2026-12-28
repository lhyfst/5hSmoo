import Foundation

/// A Codex executable this Mac can run.
public struct CodexRuntime: Codable, Equatable, Sendable {
    public enum Source: String, Codable, Sendable {
        case configured, environment, desktopApp = "desktop-app", path
    }

    public var path: String
    public var source: Source
    /// Bundle id / app name when found inside a desktop app bundle.
    public var appBundle: String?
    public var version: String?
}

public enum CodexRuntimeLocator {
    /// Relative locations of the bundled CLI inside known desktop app bundles (observed, not a stable ABI).
    static let bundleRelativePaths = ["Contents/Resources/codex-cli/bin/codex", "Contents/Resources/codex"]
    static let appNames = ["ChatGPT.app", "Codex.app"]

    public static func candidates(configured: String?, environment: [String: String] = ProcessInfo.processInfo.environment,
                                  home: String = NSHomeDirectory()) -> [CodexRuntime] {
        var found: [CodexRuntime] = []
        let fm = FileManager.default
        func add(_ path: String, _ source: CodexRuntime.Source, bundle: String? = nil) {
            let resolved = (path as NSString).expandingTildeInPath
            guard fm.isExecutableFile(atPath: resolved), !found.contains(where: { $0.path == resolved }) else { return }
            found.append(CodexRuntime(path: resolved, source: source, appBundle: bundle, version: nil))
        }
        // Development / CI guard: with QWS_REQUIRE_FAKE=1 only $QWS_CODEX is used, never a discovered real Codex.
        // If it is missing the list is empty and nothing can be read or sent.
        if environment["QWS_REQUIRE_FAKE"] == "1" {
            if let env = environment["QWS_CODEX"], !env.isEmpty { add(env, .environment) }
            return found
        }
        if let configured, !configured.isEmpty { add(configured, .configured) }
        if let env = environment["QWS_CODEX"], !env.isEmpty { add(env, .environment) }
        for root in ["/Applications", home + "/Applications"] {
            for app in appNames {
                let appPath = root + "/" + app
                guard fm.fileExists(atPath: appPath) else { continue }
                let bundleID = Bundle(path: appPath)?.bundleIdentifier ?? app
                for rel in bundleRelativePaths { add(appPath + "/" + rel, .desktopApp, bundle: bundleID) }
            }
        }
        var dirs = (environment["PATH"] ?? "").split(separator: ":").map(String.init)
        dirs += ["/opt/homebrew/bin", "/usr/local/bin", home + "/.local/bin", home + "/.npm-global/bin", home + "/.bun/bin"]
        for dir in dirs where !dir.isEmpty { add(dir + "/codex", .path) }
        return found
    }

    /// Runs `<codex> --version` (no network, no auth).
    public static func version(of runtime: CodexRuntime, timeout: TimeInterval = 10) -> String? {
        guard let out = try? ProcessRunner.run(runtime.path, ["--version"], timeout: timeout), out.status == 0 else { return nil }
        return out.stdout.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: "\n").first.map(String.init)
    }

    public static func discover(configured: String?) -> [CodexRuntime] {
        candidates(configured: configured).map { rt in
            var r = rt
            r.version = version(of: rt)
            return r
        }
    }
}

struct ProcessOutput {
    var status: Int32
    var stdout: String
    var stderr: String
}

enum ProcessRunner {
    static func run(_ path: String, _ args: [String], timeout: TimeInterval) throws -> ProcessOutput {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        let out = Pipe(), err = Pipe()
        p.standardOutput = out
        p.standardError = err
        p.standardInput = FileHandle.nullDevice
        try p.run()
        let deadline = Date().addingTimeInterval(timeout)
        while p.isRunning && Date() < deadline { usleep(20_000) }
        if p.isRunning { p.terminate() }
        p.waitUntilExit()
        let o = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        let e = String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        return ProcessOutput(status: p.terminationStatus, stdout: o, stderr: e)
    }
}
