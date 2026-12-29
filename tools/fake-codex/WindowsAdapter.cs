// Test-only Windows console executable. Compiles with the in-box .NET Framework csc;
// no packages, SDK, network, account access or forwarding to an installed Codex.
using System;
using System.IO;
using System.Runtime.Serialization.Json;
using System.Text;
using System.Threading;
using System.Xml;

internal static class WindowsAdapter
{
    const string Private = "SMOO_FIXTURE_PRIVATE";
    static readonly string Log = Environment.GetEnvironmentVariable("QWS_FAKE_LOG");
    static readonly string Mode = Environment.GetEnvironmentVariable("QWS_FAKE_MODE");
    static void Record(string text) { File.AppendAllText(Log, text + "\n"); }
    static void Check(bool ok) { if (!ok) throw new InvalidDataException(); }

    public static int Main(string[] args)
    {
        bool discovered = Mode == "discovery" && String.Equals(typeof(WindowsAdapter).Assembly.Location,
            Environment.GetEnvironmentVariable("QWS_FAKE_EXPECT_EXE"), StringComparison.OrdinalIgnoreCase);
        if (String.IsNullOrEmpty(Log) || (!discovered && Environment.GetEnvironmentVariable("QWS_REQUIRE_FAKE") != "1")) return 2;
        try {
            Record("launch");
            Check(args.Length == 1 && args[0] == "app-server");
            Console.Error.WriteLine(Private + "_stderr");
            string[] methods = { "initialize", "initialized", "account/read", "account/rateLimits/read" };
            string line; int n = 0;
            while ((line = Console.ReadLine()) != null) {
                var doc = new XmlDocument();
                using (var json = JsonReaderWriterFactory.CreateJsonReader(Encoding.UTF8.GetBytes(line), XmlDictionaryReaderQuotas.Max)) doc.Load(json);
                var msg = doc.DocumentElement;
                string method = msg["method"].InnerText;
                Check(n < methods.Length && method == methods[n++]);
                var p = msg["params"];
                if (method == "initialized") {
                    Check(msg["id"] == null && p == null); Record(method); continue;
                }
                int id;
                Check(Int32.TryParse(msg["id"].InnerText, out id));
                string result = "{}";
                if (method == "initialize") {
                    Check(p["clientInfo"]["title"].InnerText == "5hSmoo");
                } else if (method == "account/read") {
                    Check(p.ChildNodes.Count == 1 && p.SelectSingleNode("refreshToken[@type='boolean' and .='false']") != null);
                    result = Mode == "signed-out" ? "{\"account\":null}" :
                        "{\"account\":{\"type\":\"chatgpt\",\"email\":\"" + Private + "@example.invalid\"}}";
                } else {
                    Check(p.ChildNodes.Count == 1 && p.SelectSingleNode("excludeResetCreditDetails[@type='boolean' and .='true']") != null);
                    string primary = Mode == "weekly-only" ? "null" : "{\"usedPercent\":37.5,\"windowDurationMins\":300,\"resetsAt\":1893456000}";
                    string snapshot = "{\"primary\":" + primary + ",\"secondary\":{\"usedPercent\":61,\"windowDurationMins\":10080,\"resetsAt\":1893974400}}";
                    string pool = Mode == "other-pool" ? "other" : "codex";
                    result = "{\"accountId\":\"" + Private + "_account\",\"rateLimits\":" + snapshot +
                        ",\"rateLimitsByLimitId\":{\"" + pool + "\":" + snapshot + "}}";
                }
                Record(method); // record before replying; the client may immediately exit/terminate us
                string payload = "\"result\":" + result;
                if (method == methods[3] && (Mode == "error" || Mode == "signed-out"))
                    payload = "\"error\":{\"code\":-1,\"message\":\"" + Private + "_rpc\"}";
                if (method == methods[3] && Mode == "timeout") {
                    Console.Write("{\"partial\":\"" + Private); Console.Out.Flush(); Thread.Sleep(45000); return 2;
                }
                string reply = "{\"id\":" + id + "," + payload + "}\r\n";
                if (Mode == "split") {
                    // Cross the client's read buffer; neither a fragment nor CR alone ends a frame.
                    Console.Write(reply.Substring(0, 1) + new string(' ', 9000)); Console.Out.Flush(); Thread.Sleep(40);
                    Console.Write(reply.Substring(1, reply.Length - 2)); Console.Out.Flush(); Thread.Sleep(40);
                    Console.Write("\n");
                } else Console.Write(reply);
                Console.Out.Flush();
                if (method == methods[3] && Mode != "split") return 0; // reply and exit without waiting for EOF
            }
            return n == methods.Length ? 0 : 2;
        } catch { Record("REJECT"); return 2; }
    }
}
