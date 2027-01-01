import Foundation
import QWSCore
#if os(Windows)
import WinSDK
#endif

typealias Object = [String: Any]

struct Reply {
    var fields: Object
    var text: String
    var code: Int32

    init(_ fields: Object, _ text: String, code: Int32 = 0) {
        self.fields = fields; self.text = text; self.code = code
    }

    func write(json: Bool) -> Int32 {
        var line = text, exitCode = code
        if json {
            do {
                let data = try JSONSerialization.data(withJSONObject: fields, options: [.sortedKeys])
                line = String(decoding: data, as: UTF8.self)
            } catch {
                line = #"{"error":{"code":"internal.json","message":"Cannot encode output."}}"#
                exitCode = 1
            }
        }
        // Redirected JSON/text is always UTF-8 without a BOM. On a real Windows console, write
        // UTF-16 directly rather than changing the user's shared console code page.
        let stderr = !json && exitCode != 0
        line += "\n"
        #if os(Windows)
        let console = GetStdHandle(stderr ? STD_ERROR_HANDLE : STD_OUTPUT_HANDLE)
        var mode: DWORD = 0
        if GetConsoleMode(console, &mode) {
            let units = Array(line.utf16)
            var count: DWORD = 0
            let ok = units.withUnsafeBufferPointer { WriteConsoleW(console, $0.baseAddress, DWORD($0.count), &count, nil) }
            if ok { return exitCode }
        }
        #endif
        (stderr ? FileHandle.standardError : FileHandle.standardOutput).write(Data(line.utf8))
        return exitCode
    }
}

struct CLIError: Error {
    var exit: Int32
    var code: String
    var message: String
    init(_ exit: Int32, _ code: String, _ message: String) {
        self.exit = exit; self.code = code; self.message = message
    }
    var reply: Reply { Reply(["error": ["code": code, "message": message]], message, code: exit) }
    static var confirmOpening: Self { Self(2, "opening.confirm", tr("请先预览，再用 --confirm --expect-revision N 确认开窗及续跑范围。", "Preview first, then confirm the opening and continuation scope with --confirm --expect-revision N.")) }
    static var unexpected: Self { Self(2, "usage.unexpected_argument", tr("参数不适用于此命令，请运行 smoo help。", "Unexpected argument for this command. Run smoo help.")) }
    static var duplicate: Self { Self(2, "usage.duplicate_option", tr("选项不能重复。", "An option was specified more than once.")) }
    static var missingValue: Self { Self(2, "usage.missing_value", tr("选项缺少值。", "An option is missing its value.")) }
    init(store: StoreError) {
        switch store {
        case .revisionConflict(let expected, let actual):
            self.init(3, "config.revision_conflict", tr("修订号已改变（预期 \(expected)，当前 \(actual)）。请重新预览。", "Revision conflict (expected \(expected), now \(actual)). Preview again."))
        case .invalidPlan(let issues): self.init(2, "plan.invalid", issues.map(\.message).joined(separator: "; "))
        case .unsupportedSchema: self.init(1, "config.unsupported_schema", tr("配置版本不受支持。", "Unsupported configuration version."))
        case .corrupt: self.init(1, "store.corrupt", tr("配置损坏；未覆盖原文件。", "Damaged configuration; original file not replaced."))
        case .io: self.init(1, "config.io", tr("无法读写本地配置。请检查数据目录与权限。", "Cannot access the local configuration. Check the data directory and permissions."))
        }
    }
}

func makeStore() throws -> ConfigStore {
    #if os(Windows)
    return try ConfigStore()
    #else
    return ConfigStore()
    #endif
}

struct Options {
    private var values: [String: String] = [:]
    init(_ args: ArraySlice<String>, allowing allowed: Set<String>, flags: Set<String> = []) throws {
        var rest = args
        while let key = rest.popFirst() {
            guard allowed.contains(key) || flags.contains(key) else { throw CLIError.unexpected }
            guard values[key] == nil else { throw CLIError.duplicate }
            if flags.contains(key) { values[key] = ""; continue }
            guard let value = rest.popFirst(), !value.hasPrefix("--") else { throw CLIError.missingValue }
            values[key] = value
        }
    }
    subscript(_ key: String) -> String? { values[key] }
    func expectedRevision() throws -> Int? {
        guard let s = values["--expect-revision"] else { return nil }
        guard !s.isEmpty, s.utf8.allSatisfy({ (48...57).contains($0) }), let n = Int(s) else {
            throw CLIError(2, "usage.revision", tr("修订号必须为非负整数。", "Revision must be a nonnegative integer."))
        }
        return n
    }
}
