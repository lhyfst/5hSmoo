using System.Diagnostics;
using System.Text;

namespace Smoo.Tray;

// The worker owns the cross-process scheduler lock. Keep its control pipe open while the tray is
// alive, including when hidden. An unexpected tray exit also closes the only write handle (EOF).
internal static class SchedulerWorker
{
    public static async Task Run(IProgress<string> status, CancellationToken stop)
    {
        while (!stop.IsCancellationRequested) {
            try { await RunOnce(status, stop); }
            catch (OperationCanceledException) when (stop.IsCancellationRequested) { return; }
            catch (Exception) { /* No child diagnostics or provider data in the UI. */ }
            if (stop.IsCancellationRequested) return;
            status.Report("本实例调度器未运行，稍后重试；其他实例可能正在调度。");
            try { await Task.Delay(TimeSpan.FromSeconds(Random.Shared.Next(12, 20)), stop); }
            catch (OperationCanceledException) when (stop.IsCancellationRequested) { return; }
        }
    }

    private static async Task RunOnce(IProgress<string> status, CancellationToken stop)
    {
        var info = LocalCli.StartInfo(["scheduler", "run"]);
        // A reconnect is only a request to recheck quota. Never write to the stop pipe for it.
        var id = Guid.NewGuid().ToString("D");
        using var reconnect = new EventWaitHandle(false, EventResetMode.AutoReset, @"Local\5hSmoo-Recheck-" + id);
        info.Environment["QWS_RECHECK_EVENT"] = id;
        void NetworkChanged(object? sender, System.Net.NetworkInformation.NetworkAvailabilityEventArgs e)
        {
            if (!e.IsAvailable) return;
            try { reconnect.Set(); } catch (ObjectDisposedException) { }
        }
        info.RedirectStandardInput = true;
        info.StandardInputEncoding = new UTF8Encoding(false); // Even a BOM would signal shutdown.
        using var child = new Process { StartInfo = info };
        stop.ThrowIfCancellationRequested();
        if (!child.Start()) return;
        using var output = child.StandardOutput;
        using var errors = child.StandardError;
        var listening = false;
        try {
            try {
                System.Net.NetworkInformation.NetworkChange.NetworkAvailabilityChanged += NetworkChanged;
                listening = true;
            } catch (System.Net.NetworkInformation.NetworkInformationException) { /* Fall back to the quota retry. */ }
            var outDone = Discard(output.BaseStream);
            var errDone = Discard(errors.BaseStream);
            status.Report("本实例调度器已启动；仅按已保存的计划与授权执行。");
            // There is intentionally no send timeout on the long-lived scheduler.
            await child.WaitForExitAsync(stop);
            await Task.WhenAll(outDone, errDone).WaitAsync(stop);
        } finally {
            if (listening) System.Net.NetworkInformation.NetworkChange.NetworkAvailabilityChanged -= NetworkChanged;
            try { child.StandardInput.Close(); } // EOF lets the worker finish cancellation before escalation.
            catch (IOException) { /* Pipe may already be closed on the child side. */ }
            if (!child.HasExited && !child.WaitForExit(3000)) {
                try { child.Kill(entireProcessTree: true); }
                catch (InvalidOperationException) when (child.HasExited) { }
                // Termination is already requested for the entire tree; never hang the exiting UI on OS cleanup.
                child.WaitForExit(1500);
            }
        }
    }

    private static async Task Discard(Stream stream)
    {
        try { await stream.CopyToAsync(Stream.Null); }
        catch (IOException) { }
        catch (ObjectDisposedException) { }
    }
}
