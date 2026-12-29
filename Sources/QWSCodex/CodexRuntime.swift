import Foundation
#if os(Windows)
import WinSDK
#endif

/// A candidate native Codex executable.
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
    #if os(Windows)
    /// Use native images only. Never search the launch directory, run a shell shim or probe the account store.
    public static func candidates(configured: String?, environment: [String: String] = ProcessInfo.processInfo.environment,
                                  home: String = NSHomeDirectory()) -> [CodexRuntime] {
        let fm = FileManager.default
        var found: [CodexRuntime] = []
        func env(_ name: String) -> String? {
            environment.first { $0.key.caseInsensitiveCompare(name) == .orderedSame }?.value
        }
        // Drive-relative (C:foo), rooted-but-drive-relative (\foo), UNC and device paths are not local absolutes.
        func absolute(_ path: String) -> Bool {
            let prefix = Array(path.utf8.prefix(3))
            return prefix.count == 3 && ((65...90).contains(prefix[0]) || (97...122).contains(prefix[0]))
                && prefix[1] == 58 && (prefix[2] == 47 || prefix[2] == 92) && !path.contains("\0")
                && !path.dropFirst(2).contains(":")
        }
        func pathKey(_ p: String) -> String {
            URL(fileURLWithPath: p).standardizedFileURL.path.replacingOccurrences(of: "\\", with: "/").lowercased()
                .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        }
        let cwd = pathKey(fm.currentDirectoryPath)
        func add(_ path: String?, _ source: CodexRuntime.Source) {
            guard let path, absolute(path), path.lowercased().hasSuffix(".exe") else { return }
            let native = path.replacingOccurrences(of: "/", with: "\\")
            // Unlike opening the file for reading, this also works for WindowsApps execution aliases.
            let flags = native.withCString(encodedAs: UTF16.self) { GetFileAttributesW($0) }
            guard flags != DWORD.max, flags & DWORD(FILE_ATTRIBUTE_DIRECTORY) == 0,
                  !found.contains(where: { pathKey($0.path) == pathKey(native) }) else { return }
            found.append(CodexRuntime(path: native, source: source, appBundle: nil, version: nil))
        }
        let explicit = env("QWS_CODEX")
        if env("QWS_REQUIRE_FAKE") == "1" { add(explicit, .environment); return found }
        if let configured, !configured.isEmpty { add(configured, .configured); return found }
        if let explicit, !explicit.isEmpty { add(explicit, .environment); return found }

        // The official standalone install creates a stable bin junction; no account/config files are needed.
        if let dir = env("LOCALAPPDATA"), absolute(dir) {
            add(dir + "/Programs/OpenAI/Codex/bin/codex.exe", .path)
            add(dir + "/Microsoft/WindowsApps/codex.exe", .path)
        }
        var dirs = (env("PATH") ?? "").split(separator: ";").map { String($0).trimmingCharacters(in: .whitespaces) }
        if let roaming = env("APPDATA"), absolute(roaming) { dirs.append(roaming + "/npm") }
        #if arch(arm64)
        let platform = "win32-arm64", triple = "aarch64-pc-windows-msvc"
        #else
        let platform = "win32-x64", triple = "x86_64-pc-windows-msvc"
        #endif
        for entry in dirs {
            let dir = entry.hasPrefix("\"") && entry.hasSuffix("\"") ? String(entry.dropFirst().dropLast()) : entry
            guard absolute(dir), pathKey(dir) != cwd else { continue }
            add(dir + "/codex.exe", .path)
            // npm global optional package, hoisted or nested; also older all-in-one vendor layouts.
            let scope = dir + "/node_modules/@openai/"
            for root in [scope + "codex-" + platform, scope + "codex/node_modules/@openai/codex-" + platform, scope + "codex"] {
                for bin in ["bin", "codex"] { add(root + "/vendor/" + triple + "/" + bin + "/codex.exe", .path) }
            }
        }
        return found
    }
    #else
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
    #endif
}

#if !os(Windows)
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
#endif
