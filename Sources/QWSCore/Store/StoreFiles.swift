import Foundation

/// Windows files inherit the data directory's ACL. Custom data roots must be private to the user.
/// POSIX keeps the original 0700/0600 creation modes and reapplies 0600 after atomic replacement.
enum StoreFiles {
    static func createDirectory(at url: URL) throws {
        #if os(Windows)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        #else
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        #endif
    }

    static func createEmptyFile(at url: URL) throws {
        #if os(Windows)
        let attributes: [FileAttributeKey: Any]? = nil
        #else
        let attributes: [FileAttributeKey: Any]? = [.posixPermissions: 0o600]
        #endif
        guard FileManager.default.createFile(atPath: url.path, contents: nil, attributes: attributes) else {
            throw StoreError.io("无法创建 \(url.lastPathComponent)")
        }
    }

    /// Split on bytes so one invalid UTF-8 sequence cannot hide the other JSONL records.
    /// Display reads may fall back to an empty list; compaction must propagate read failures.
    static func readLines<T: Decodable>(_ type: T.Type, from url: URL) throws -> [T] {
        let data: Data
        do { data = try Data(contentsOf: url) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { return [] }
        let records = data.split(separator: 0x0A).compactMap { try? ConfigStore.decoder.decode(type, from: $0) }
        if !data.isEmpty && records.isEmpty { throw StoreError.corrupt(url.lastPathComponent) }
        return records
    }

    /// Called under the store lock. Isolate a torn final record from the next valid append.
    static func appendLine(_ line: Data, to url: URL) throws {
        if !FileManager.default.fileExists(atPath: url.path) { try createEmptyFile(at: url) }
        let handle = try FileHandle(forUpdating: url)
        defer { try? handle.close() }
        let end = try handle.seekToEnd()
        var data = Data()
        if end > 0 {
            try handle.seek(toOffset: end - 1)
            if try handle.read(upToCount: 1)?.first != 0x0A { data.append(0x0A) }
            try handle.seek(toOffset: end)
        }
        data.append(line)
        data.append(0x0A)
        try handle.write(contentsOf: data)
    }

    static func writeAtomically(_ data: Data, to url: URL) throws {
        try data.write(to: url, options: .atomic)
        #if !os(Windows)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        #endif
    }
}
