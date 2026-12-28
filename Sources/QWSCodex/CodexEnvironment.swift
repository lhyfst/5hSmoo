import Foundation

/// Read-only checks of how Codex is configured to route requests. Never prints secrets.
public struct RouteReport: Codable, Equatable, Sendable {
    /// `model_provider` from the user's config.toml top level; nil = built-in default (`openai`).
    public var configuredProvider: String?
    /// `profile` from the top level, if any (a profile may override the provider).
    public var configuredProfile: String?
    /// Host part of the provider's `base_url`, if the provider section declares one.
    public var providerBaseHost: String?
    /// Names (not values) of routing-related environment variables that are set.
    public var routingEnvVars: [String]
    public var configFound: Bool

    /// True when requests most likely go to OpenAI with the ChatGPT login (the subscription pool).
    public var looksLikeOfficialRoute: Bool {
        (configuredProvider == nil || configuredProvider == "openai") && configuredProfile == nil
            && !routingEnvVars.contains("OPENAI_BASE_URL")
    }
}

public enum CodexEnvironment {
    public static func codexHome(environment: [String: String] = ProcessInfo.processInfo.environment) -> String {
        if let h = environment["CODEX_HOME"], !h.isEmpty { return (h as NSString).expandingTildeInPath }
        return NSHomeDirectory() + "/.codex"
    }

    /// Parses only the few non-secret keys needed; ignores everything else in the file.
    public static func routeReport(configText: String?, environment: [String: String]) -> RouteReport {
        var provider: String?
        var profile: String?
        var host: String?
        if let text = configText {
            var section: String? = nil
            var sections: [String: [String: String]] = [:]
            for raw in text.split(separator: "\n", omittingEmptySubsequences: false) {
                let line = raw.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init)?
                    .trimmingCharacters(in: .whitespaces) ?? ""
                if line.hasPrefix("[") && line.hasSuffix("]") {
                    section = String(line.dropFirst().dropLast()).trimmingCharacters(in: CharacterSet(charactersIn: "[] "))
                    continue
                }
                guard let eq = line.firstIndex(of: "=") else { continue }
                let key = line[..<eq].trimmingCharacters(in: .whitespaces)
                let value = line[line.index(after: eq)...].trimmingCharacters(in: .whitespaces)
                    .trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
                guard ["model_provider", "profile", "base_url"].contains(key) else { continue }
                if section == nil {
                    if key == "model_provider" { provider = value }
                    if key == "profile" { profile = value }
                } else {
                    sections[section!, default: [:]][key] = value
                }
            }
            if let p = provider, let base = sections["model_providers.\(p)"]?["base_url"] ?? sections["model_providers.\"\(p)\""]?["base_url"] {
                host = URL(string: base)?.host
            }
        }
        let routingVars = ["OPENAI_BASE_URL", "OPENAI_API_KEY", "CODEX_HOME", "CODEX_API_KEY"].filter {
            !(environment[$0] ?? "").isEmpty
        }
        return RouteReport(configuredProvider: provider, configuredProfile: profile, providerBaseHost: host,
                           routingEnvVars: routingVars, configFound: configText != nil)
    }

    public static func routeReport(environment: [String: String] = ProcessInfo.processInfo.environment) -> RouteReport {
        let path = codexHome(environment: environment) + "/config.toml"
        let text = try? String(contentsOfFile: path, encoding: .utf8)
        return routeReport(configText: text, environment: environment)
    }

    /// `codex login status` first line, e.g. "Logged in using ChatGPT". Contains no secrets.
    public static func loginStatus(runtime: CodexRuntime) -> (ok: Bool, summary: String) {
        guard let out = try? ProcessRunner.run(runtime.path, ["login", "status"], timeout: 15) else {
            return (false, "无法运行 codex login status")
        }
        let first = (out.stdout + "\n" + out.stderr).split(separator: "\n").first.map(String.init) ?? ""
        return (out.status == 0, String(first.prefix(120)))
    }
}
