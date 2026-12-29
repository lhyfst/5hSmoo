#if os(Windows)
import Foundation
import XCTest
@testable import QWSCore

final class WindowsStoreTests: XCTestCase {
    func testDataRootPrecedenceAndNoCurrentDriveFallback() throws {
        let base = #"C:\Users\开发 Test\AppData\Local"#
        let alt = #"D:\私有\5hSmoo QA"#
        let normal = URL(fileURLWithPath: base, isDirectory: true).appendingPathComponent("5hSmoo", isDirectory: true)
        let custom = URL(fileURLWithPath: alt, isDirectory: true)
        XCTAssertEqual(try ConfigStore.windowsDirectory(environment: ["LocalAppData": base]), normal)
        XCTAssertEqual(try ConfigStore.windowsDirectory(environment: ["QWS_HOME": "", "LOCALAPPDATA": base]), normal)
        XCTAssertEqual(try ConfigStore.windowsDirectory(environment: ["qws_home": alt, "LOCALAPPDATA": base]), custom)
        XCTAssertEqual(try ConfigStore.windowsDirectory(environment: ["QWS_HOME": alt]), custom)
        XCTAssertThrowsError(try ConfigStore.windowsDirectory(environment: [:]))
        for path in [".", "relative", #"C:relative"#, #"\folder"#, #"C:\"#, #"C:\a\.."#, #"\\server\share\folder"#] {
            // A malformed explicit override must not quietly read/write the ordinary installation.
            XCTAssertThrowsError(try ConfigStore.windowsDirectory(environment: ["QWS_HOME": path, "LOCALAPPDATA": base]))
            XCTAssertThrowsError(try ConfigStore.windowsDirectory(environment: ["LOCALAPPDATA": path]))
        }
    }

    // The test child uses Windows' own filesystem APIs, not another in-process Swift lock object.
    private func powerShell(_ script: String, directory: URL) throws -> Process {
        let env = ProcessInfo.processInfo.environment
        let system = try XCTUnwrap(env.first { $0.key.caseInsensitiveCompare("SystemRoot") == .orderedSame }?.value)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: system).appendingPathComponent("System32/WindowsPowerShell/v1.0/powershell.exe")
        p.environment = env.merging(["SMOO_TEST_DIR": directory.path]) { _, new in new }
        let code = "$ErrorActionPreference = 'Stop';\n" + script
        p.arguments = ["-NoLogo", "-NoProfile", "-NonInteractive", "-EncodedCommand",
                       try XCTUnwrap(code.data(using: .utf16LittleEndian)).base64EncodedString()]
        return p
    }

    func testExecutorLockHeldByAnotherProcessAndReleasedOnProcessExit() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("smoo 锁 \(UUID())", isDirectory: true)
        try StoreFiles.createDirectory(at: dir)
        let store = ConfigStore(directory: dir)
        let p = try powerShell("""
            $name = Join-Path $env:SMOO_TEST_DIR '.executor.lock'
            $f = [IO.File]::Open($name, 'OpenOrCreate', 'ReadWrite', 'ReadWrite')
            $f.Lock(0, 1)
            $out = [Console]::OpenStandardOutput(); $out.WriteByte(65); $out.Flush()
            $stdin = [Console]::OpenStandardInput(); $one = New-Object byte[] 1
            if (-not $stdin.ReadAsync($one, 0, 1).Wait(15000)) { [Environment]::Exit(3) }
            [Environment]::Exit(0)
            """, directory: dir)
        let ready = Pipe(), finish = Pipe()
        p.standardOutput = ready
        p.standardInput = finish
        try p.run()
        defer { try? finish.fileHandleForWriting.close() }
        // No sleeps: the child announces only after the kernel grants it the lock, then waits for our byte.
        let marker = try ready.fileHandleForReading.read(upToCount: 1)
        XCTAssertEqual(marker, Data([65]))
        XCTAssertNil(store.tryAcquireExecutorLock())
        try finish.fileHandleForWriting.write(contentsOf: Data([1]))
        p.waitUntilExit()
        XCTAssertEqual(p.terminationStatus, 0)
        let next = try XCTUnwrap(store.tryAcquireExecutorLock())
        next.release()
    }

    func testCreatedAndReplacedFilesInheritDirectoryACL() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("smoo ACL \(UUID())", isDirectory: true)
        let store = ConfigStore(directory: dir)
        try store.update(by: "a") { $0.paused = true }
        try store.update(by: "b") { $0.paused = false }
        _ = try store.installSalt()
        try store.updateAnchorLedger { _ in }
        try store.updateContinuationLedger { _ in }
        try store.compactHistory()
        store.log("test", "test", "test")
        _ = try store.anchorSandboxDirectory()
        let p = try powerShell("""
            foreach ($name in '.lock','config.json','state.json','anchors.json','continuations.json','events.jsonl','history.jsonl','anchor-sandbox') {
                $path = [IO.Path]::Combine($env:SMOO_TEST_DIR, $name)
                $acl = if ([IO.Directory]::Exists($path)) { [IO.Directory]::GetAccessControl($path) } else { [IO.File]::GetAccessControl($path) }
                $inherited = $acl.GetAccessRules($false, $true, [Security.Principal.SecurityIdentifier])
                if ($acl.AreAccessRulesProtected -or $inherited.Count -eq 0) { throw ('No inherited ACL: ' + $name) }
            }
            """, directory: dir)
        try p.run()
        p.waitUntilExit()
        XCTAssertEqual(p.terminationStatus, 0)
    }
}
#endif
