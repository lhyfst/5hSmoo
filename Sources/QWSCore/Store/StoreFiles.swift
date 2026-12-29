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

    static func writeAtomically(_ data: Data, to url: URL) throws {
        try data.write(to: url, options: .atomic)
        #if !os(Windows)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        #endif
    }
}
