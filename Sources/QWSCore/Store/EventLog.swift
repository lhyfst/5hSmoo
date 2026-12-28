import Foundation

/// One line of the debugging log (`events.jsonl`): what the app did or decided, and why.
/// Codes and short messages only — no conversation content, paths, account identifiers or raw errors.
public struct EventRecord: Codable, Equatable, Sendable {
    public var time: Date
    /// `anchor` | `decision` | `power` | `read` | `notice` | `config`
    public var kind: String
    public var code: String
    public var message: String

    public init(time: Date = Date(), kind: String, code: String, message: String) {
        self.time = time
        self.kind = kind
        self.code = code
        self.message = String(message.prefix(300))
    }
}

extension ConfigStore {
    public var eventsURL: URL { directory.appendingPathComponent("events.jsonl") }
    static let eventsCompactBytes = 1_000_000
    static let eventsKeep = 3_000

    /// Best effort; logging never breaks the app.
    public func log(_ kind: String, _ code: String, _ message: String, at time: Date = Date()) {
        try? withLock {
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                     attributes: [.posixPermissions: 0o700])
            var line = try ConfigStore.historyEncoder.encode(EventRecord(time: time, kind: kind, code: code, message: message))
            line.append(0x0A)
            if !FileManager.default.fileExists(atPath: eventsURL.path) {
                FileManager.default.createFile(atPath: eventsURL.path, contents: nil, attributes: [.posixPermissions: 0o600])
            }
            let handle = try FileHandle(forWritingTo: eventsURL)
            try handle.seekToEnd()
            try handle.write(contentsOf: line)
            try handle.close()
            let size = (try? FileManager.default.attributesOfItem(atPath: eventsURL.path)[.size] as? NSNumber)?.intValue ?? 0
            if size > ConfigStore.eventsCompactBytes {
                let kept = loadEvents().suffix(ConfigStore.eventsKeep)
                var data = Data()
                for e in kept { data.append(try ConfigStore.historyEncoder.encode(e)); data.append(0x0A) }
                try data.write(to: eventsURL, options: [.atomic])
                try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: eventsURL.path)
            }
        }
    }

    /// Oldest first; malformed lines skipped.
    public func loadEvents(limit: Int? = nil) -> [EventRecord] {
        guard let text = try? String(contentsOf: eventsURL, encoding: .utf8) else { return [] }
        let all = text.split(separator: "\n").compactMap { line -> EventRecord? in
            guard let data = line.data(using: .utf8) else { return nil }
            return try? ConfigStore.decoder.decode(EventRecord.self, from: data)
        }
        if let limit { return Array(all.suffix(limit)) }
        return all
    }
}
