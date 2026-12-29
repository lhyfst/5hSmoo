// Test-only x64 EXE, built with the in-box .NET Framework; no network or Codex dependencies.
// Unknown arguments, writes, extra fields and malformed frames leave a REJECT in the trace.
using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Text;
using System.Web.Script.Serialization;
using Obj = System.Collections.Generic.Dictionary<string, object>;

internal static class WindowsAutomation {
    const string ThreadID = "01234567-89ab-4cde-8fab-0123456789ab", OldTurn = "quota-interrupted", NewTurn = "accepted-turn";
    const string Message = "The previous turn was interrupted because the Codex usage limit ran out; the quota is back now. First check what was already done, then continue the previous task without repeating finished steps. Handle permissions the way this conversation always has: permissions granted in the previous turn applied to that turn only, so request them again as usual when needed. Stop and explain only if the task is actually finished, a permission request is refused, or the progress cannot be confirmed.";
    static readonly JavaScriptSerializer Json = new JavaScriptSerializer();
    static readonly string State = Env("QWS_FAKE_STATE"), Mode = Env("QWS_FAKE_MODE");
    static readonly DateTime Epoch = new DateTime(1970,1,1,0,0,0,DateTimeKind.Utc);
    static string Trace, Marker; static long Reset; static TextWriter Output;
    static string Env(string k) { return Environment.GetEnvironmentVariable(k); }
    static long Ms() { return (long)(DateTime.UtcNow - Epoch).TotalMilliseconds; }
    static bool EligibleMode { get { return Mode == "turn" || Mode == "queue" || Mode == "refuse"; } }
    static void Log(string s) { File.AppendAllText(Trace, Ms() + " " + s + "\n"); }
    static void Check(bool value) { if (!value) throw new InvalidDataException(); }
    static void Keys(Obj o, params string[] keys) { Check(o != null && o.Count == keys.Length && keys.All(o.ContainsKey)); }
    static void Exact(Obj o, string k, object v) { Check(Object.Equals(o[k], v)); }
    static void ArrayIs(Obj o, string k, params string[] items) {
        var a = (System.Collections.IList)o[k]; Check(a.Cast<string>().OrderBy(x=>x).SequenceEqual(items.OrderBy(x=>x)));
    }
    static void Reply(object response) { Output.WriteLine(Json.Serialize(response)); }
    static void Counted() {
        // Publish atomically; concurrent readers see no partial timestamp. Move never overwrites a duplicate.
        string tmp=Trace+".pending"; File.WriteAllText(tmp,(Ms()/1000).ToString()); File.Move(tmp,Marker);
    }
    static object Limits() {
        long now = Ms()/1000, resets = now + 18000; int used = 0;
        if (File.Exists(Marker)) { used = 1; resets = Int64.Parse(File.ReadAllText(Marker)) + 18000; }
        else if (EligibleMode && now < Reset) { used = 100; resets = Reset; }
        Log("quota:" + used);
        var bucket = new {limitId="codex", planType="plus", primary=new {usedPercent=used, windowDurationMins=300, resetsAt=resets},
            secondary=new {usedPercent=20, windowDurationMins=10080, resetsAt=now+3*86400}};
        return new {accountId="SMOO_FIXTURE_PRIVATE_account", ordinaryUsageAllowed=true, rateLimits=bucket, rateLimitsByLimitId=new {codex=bucket}};
    }
    static object ThreadInfo() { return new {id=ThreadID, modelProvider="openai", source="vscode", status=new {type="idle"},
        cwd=State, ephemeral=false, archived=false, updatedAt=Reset-5, preview="SMOO_FIXTURE_PRIVATE_preview"}; }
    static void ListParams(Obj p) {
        var keys = new List<string>(new[]{"currentAccountOnly", "archived", "useStateDbOnly", "modelProviders", "sourceKinds"});
        if (p.ContainsKey("includedThreadIds")) { keys.Add("includedThreadIds"); ArrayIs(p,"includedThreadIds",ThreadID); }
        else { keys.AddRange(new[]{"limit","sortKey","sortDirection"}); Exact(p,"limit",50); Exact(p,"sortKey","updated_at"); Exact(p,"sortDirection","desc"); }
        Keys(p,keys.ToArray()); Exact(p,"currentAccountOnly",true); Exact(p,"archived",false); Exact(p,"useStateDbOnly",true);
        ArrayIs(p,"modelProviders","openai"); ArrayIs(p,"sourceKinds","cli","vscode","appServer");
    }
    static int Serve() {
        bool initialized=false, ready=false, account=false, quota=false, resumed=false;
        var inputReader = new StreamReader(Console.OpenStandardInput(),new UTF8Encoding(false,true));
        for (string line; (line=inputReader.ReadLine())!=null;) {
            var m=Json.Deserialize<Obj>(line); string method=(string)m["method"];
            if (method=="initialized") { Keys(m,"method"); Check(initialized && !ready); ready=true; Log(method); continue; }
            Keys(m,"id","method","params"); int id=(int)m["id"]; Check(id>0); var p=(Obj)m["params"]; object result;
            if (method=="initialize") {
                Check(!initialized); Keys(p,"clientInfo"); var info=(Obj)p["clientInfo"]; Keys(info,"name","title","version");
                Exact(info,"title","5hSmoo"); Exact(info,"name","quota_window_scheduler"); Check(!String.IsNullOrEmpty((string)info["version"]));
                initialized=true; result=new {userAgent="fixture"};
            } else {
                Check(ready);
                switch(method) {
                case "account/read": Keys(p,"refreshToken"); Exact(p,"refreshToken",false); account=true;
                    result=new {account=new {type="chatgpt",planType="plus"},requiresOpenaiAuth=true}; break;
                case "account/rateLimits/read": Check(account); Keys(p,"excludeResetCreditDetails"); Exact(p,"excludeResetCreditDetails",true);
                    account=false; quota=true; result=Limits(); break;
                case "thread/list": Check(EligibleMode); ListParams(p); result=new {data=new[]{ThreadInfo()},nextCursor=(string)null}; break;
                case "thread/turns/list": Check(EligibleMode); Keys(p,"threadId","limit","itemsView"); Exact(p,"threadId",ThreadID); Exact(p,"limit",1); Exact(p,"itemsView","notLoaded");
                    result=new {data=new[]{new {id=OldTurn,status="failed",completedAt=Reset-5,startedAt=Reset-35,
                        error=new {codexErrorInfo="usageLimitExceeded",message="SMOO_FIXTURE_PRIVATE_error"}}}}; break;
                case "thread/resume": Check(EligibleMode && !resumed && quota); Keys(p,"threadId","excludeTurns"); Exact(p,"threadId",ThreadID); Exact(p,"excludeTurns",true);
                    if (Mode=="queue") { Log(method); Reply(new {id=id,error=new {code=-32600,message="thread " + ThreadID + " already has an active writer"}}); continue; }
                    resumed=true; result=new {thread=ThreadInfo(),cwd=State,modelProvider="openai"}; break;
                case "turn/start": Check(resumed && quota && Mode!="queue"); Keys(p,"threadId","clientUserMessageId","input"); Exact(p,"threadId",ThreadID);
                    Guid guid; Check(Guid.TryParse((string)p["clientUserMessageId"],out guid)); var inputs=(System.Collections.IList)p["input"]; Check(inputs.Count==1);
                    var input=(Obj)inputs[0]; Keys(input,"type","text"); Exact(input,"type","text"); Exact(input,"text",Message);
                    Log(method); if (Mode=="refuse") { Reply(new {id=id,error=new {code=-32602,message="SMOO_FIXTURE_PRIVATE_refused"}}); continue; }
                    Counted(); Reply(new {id=id,result=new {turn=new {id=NewTurn,status="inProgress"}}});
                    Reply(new {method="turn/completed",@params=new {threadId=ThreadID,turn=new {id=NewTurn,status="completed"}}}); continue;
                default: throw new InvalidDataException();
                }
            }
            Log(method); Reply(new {id=id,result=result});
        }
        return 0;
    }
    public static int Main(string[] args) {
        if (Env("QWS_REQUIRE_FAKE")!="1" || !Directory.Exists(State)) return 2;
        Trace=Path.Combine(State,Guid.NewGuid().ToString("N")+".trace"); Marker=Path.Combine(State,"active.txt");
        try {
            Reset=Int64.Parse(Env("QWS_FAKE_RESET"));
            // Pipes need UTF-8 even when CreateNoWindow means there is no attached Win32 console.
            Output=new StreamWriter(Console.OpenStandardOutput(),new UTF8Encoding(false)) { AutoFlush=true };
            Log("launch");
            if (args.SequenceEqual(new[]{"app-server"})) return Serve();
            if (args.Length>0 && args[0]=="queue") {
                Check(Mode=="queue" && args.SequenceEqual(new[]{"queue","--thread",ThreadID,"--message",Message}));
                Log("queue"); Output.WriteLine("Queued message synthetic for thread " + ThreadID + "."); return 0; // a receipt, not a started turn or a counted request
            }
            var cwd=Path.GetFullPath(Path.Combine(Env("QWS_HOME"),"anchor-sandbox"));
            Check(args.Length==17 && args.Take(11).SequenceEqual(new[]{"exec","--ignore-user-config","--ignore-rules","--ephemeral","--skip-git-repo-check","-s","read-only","--json","--color","never","-C"}) &&
                args.Skip(12).SequenceEqual(new[]{"-c","model_provider=\"openai\"","-c","openai_base_url=\"https://chatgpt.com/backend-api/codex\"","Reply with OK."}));
            Check(Env("OPENAI_API_KEY")==null && Env("OPENAI_BASE_URL")==null);
            Check(String.Equals(Path.GetFullPath(args[11]).TrimEnd(Path.DirectorySeparatorChar),cwd,StringComparison.OrdinalIgnoreCase));
            Check(String.Equals(Directory.GetCurrentDirectory(),cwd,StringComparison.OrdinalIgnoreCase) && Directory.GetFileSystemEntries(cwd).Length==0);
            Log("exec"); Check(Mode=="desktop" || Mode=="race"); Counted(); Reply(new {type="turn.completed"}); return 0;
        } catch { Log("REJECT"); return 2; }
    }
}
