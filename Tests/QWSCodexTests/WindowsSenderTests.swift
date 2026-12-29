import Foundation
import XCTest
@testable import QWSCodex

final class WindowsSenderTests: XCTestCase {
    func testTagMatchesSaltedSHA256OnBothSystems() {
        XCTAssertEqual(CodexParsing.tag("synthetic-account", salt: "local-salt"), "a378495eaa")
        XCTAssertNotEqual(CodexParsing.tag("synthetic-account", salt: "another-install"), "a378495eaa")
        XCTAssertNil(CodexParsing.tag(nil, salt: "local-salt"))
    }

    func testClassifiesWindowsJSONLines() {
        let output = "{\"type\":\"thread.started\"}\r\n{\"type\":\"turn.failed\"}\r\n"
        XCTAssertTrue(CodexExecSender.classify(stdout: output, stderr: "").turnFailed)
    }

    func testIdentityComesFromTheCurrentUsageSnapshotOnly() {
        let login: [String: Any] = ["userId": "different-namespace", "account": ["type": "chatgpt", "planType": "plus", "email": "fixture@example.invalid"]]
        func read(_ id: Any, _ account: [String: Any]? = nil) -> String? {
            CodexParsing.reading(rateLimits: ["accountId": id, "ordinaryUsageAllowed": true, "rateLimits": ["accountId": "wrong-field", "planType": "plus"]],
                                 account: account ?? login, readAt: Date(), salt: "local-salt").accountTag
        }
        XCTAssertNil(read(NSNull()))
        XCTAssertEqual(read("synthetic-account"), "a378495eaa")
        XCTAssertNotEqual(read("different-workspace"), read("synthetic-account"))
        #if os(Windows)
        XCTAssertNil(CodexParsing.tag("synthetic-account", salt: ""), "read-only status uses no installation salt")
        XCTAssertNil(read(" "))
        XCTAssertNil(read("workspace-a", login.merging(["workspaceRouting": ["chatgptAccountId": "workspace-b"]]) { _, new in new }))
        XCTAssertNil(read("workspace-a", ["account": ["type": "chatgpt", "planType": "free"]]))
        for invalid in [1 as Any, "true" as Any, NSNull() as Any] {
            let r = CodexParsing.reading(rateLimits: ["ordinaryUsageAllowed": invalid, "accountId": "synthetic-account"], account: login, readAt: Date(), salt: "s")
            XCTAssertNil(r.ordinaryUsageAllowed); XCTAssertNil(r.accountTag, "unvalidated readings have no owner")
        }
        let exhausted = CodexParsing.reading(rateLimits: ["ordinaryUsageAllowed": false, "accountId": "synthetic-account"], account: login, readAt: Date(), salt: "local-salt")
        XCTAssertEqual(exhausted.ordinaryUsageAllowed, false); XCTAssertEqual(exhausted.accountTag, "a378495eaa")
        #endif
    }

    #if os(Windows)
    /// Compile a tiny native-image fixture locally; it has no Codex implementation, login or network access.
    func testWindowsNativeSenderAndBoundedPipes() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("smoo fake \(UUID().uuidString)", isDirectory: true)
        let empty = root.appendingPathComponent("empty working dir", isDirectory: true)
        try fm.createDirectory(at: empty, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let exe = root.appendingPathComponent("fake codex.exe"), source = root.appendingPathComponent("fixture.cs")
        try #"""
        using System;
        using System.IO;
        using System.Threading;
        class Fixture {
            static int Main(string[] a) {
                if (a[0] == "flood") {
                    byte[] b = new byte[65536]; for (int i=0; i<b.Length; ++i) b[i] = 65;
                    var o = Console.OpenStandardOutput(); var e = Console.OpenStandardError();
                    for (int i=0; i<24; ++i) { o.Write(b,0,b.Length); e.Write(b,0,b.Length); }
                    return 7;
                }
                if (a[0] == "wait") { Thread.Sleep(30000); return 8; }
                if (a[0] != "exec" || a[a.Length-1] != "Reply with OK." || a[Array.IndexOf(a,"-s")+1] != "read-only") return 1;
                if (Array.IndexOf(a,"model_provider=\"openai\"")<0 || Array.IndexOf(a,"openai_base_url=\"https://chatgpt.com/backend-api/codex\"")<0) return 2;
                if (!String.Equals(Path.GetFullPath(a[Array.IndexOf(a,"-C")+1]).TrimEnd('\\'), Environment.CurrentDirectory.TrimEnd('\\'), StringComparison.OrdinalIgnoreCase) || Directory.GetFileSystemEntries(".").Length != 0) return 3;
                if (Environment.GetEnvironmentVariable("OPENAI_API_KEY") != null || Environment.GetEnvironmentVariable("CODEX_API_KEY") != null ||
                    Environment.GetEnvironmentVariable("OPENAI_BASE_URL") != null || Environment.GetEnvironmentVariable("CODEX_HOME") != "test-codex-home") return 4;
                // A GUI-launched process has redirected byte streams, not a console or console code page.
                if (Console.OpenStandardInput().ReadByte() != -1) return 5;
                byte[] msg = System.Text.Encoding.UTF8.GetBytes("usage limit\r\n");
                byte[] evt = System.Text.Encoding.UTF8.GetBytes("{\"type\":\"turn.failed\"}\r\n");
                Console.OpenStandardError().Write(msg, 0, msg.Length); Console.OpenStandardOutput().Write(evt, 0, evt.Length); return 0;
            }
        }
        """#.write(to: source, atomically: true, encoding: .utf8)
        var base = ProcessInfo.processInfo.environment
        let win = try XCTUnwrap(base.first { $0.key.caseInsensitiveCompare("SystemRoot") == .orderedSame }?.value)
        let csc = URL(fileURLWithPath: win).appendingPathComponent("Microsoft.NET/Framework64/v4.0.30319/csc.exe")
        let build = try BoundedProcess.run(executable: csc.path, arguments: ["/nologo", "/noconfig", "/target:exe", "/platform:x64", "/out:\(exe.path)", source.path],
                                           environment: nil, currentDirectory: root.path, timeout: 30)
        XCTAssertEqual(build.status, 0, build.stdout + build.stderr)
        // Inject a mixed-case fixture independently of the host's real environment.
        base = base.filter { $0.key.caseInsensitiveCompare("CODEX_HOME") != .orderedSame }
        base["oPeNaI_ApI_kEy"] = "synthetic"; base["coDEX_api_Key"] = "synthetic"; base["openAi_baSe_Url"] = "synthetic"
        base["codeX_HomE"] = "test-codex-home"
        let sender = CodexExecSender(executable: exe.path, workingDirectory: empty.path, baseEnvironment: base)
        let result = sender.send(timeout: 10)
        if result.exit != .ok {
            // Replay only this locally compiled synthetic executable; production diagnostics remain redacted.
            let diagnostic = try BoundedProcess.run(executable: exe.path, arguments: sender.arguments, environment: sender.environment,
                                                    currentDirectory: empty.path, timeout: 10)
            XCTFail("Synthetic sender exited \(diagnostic.status): \(diagnostic.stderr.prefix(1600))")
        }
        XCTAssertEqual(result.exitCode, 0)
        XCTAssertTrue(result.usageLimitHint); XCTAssertTrue(result.turnFailed)
        try Data().write(to: empty.appendingPathComponent("unexpected"))
        XCTAssertEqual(sender.send(timeout: 10).exit, .launchFailed, "never send in a populated sandbox")

        let flood = try BoundedProcess.run(executable: exe.path, arguments: ["flood"], environment: nil, currentDirectory: root.path, timeout: 20)
        XCTAssertFalse(flood.timedOut); XCTAssertEqual(flood.status, 7)
        XCTAssertEqual(flood.stdout.utf8.count, BoundedProcess.maxCapture); XCTAssertEqual(flood.stderr.utf8.count, BoundedProcess.maxCapture)
        let started = Date()
        let wait = try BoundedProcess.run(executable: exe.path, arguments: ["wait"], environment: nil, currentDirectory: root.path, timeout: 0.6)
        XCTAssertTrue(wait.timedOut); XCTAssertLessThan(Date().timeIntervalSince(started), 5)
    }
    #endif
}
