namespace Smoo.Tray;

// Standalone STA test of the control, real button clicks, paint and pointer/keyboard handlers.
// No process runner, saved plan, providers, or system settings are involved.
internal static class ScheduleTimelineSelfTest
{
    private sealed class Probe : ScheduleTimeline
    {
        private int PixelX(int minute) => LogicalToDeviceUnits(44) + (int)Math.Round(
            (ClientSize.Width - LogicalToDeviceUnits(44) - LogicalToDeviceUnits(12)) * minute / 1440.0);
        public void Pointer(int minute, int y, int? drop = null)
        {
            MouseEventArgs At(int m) => new(MouseButtons.Left, 1, PixelX(m), LogicalToDeviceUnits(y), 0);
            OnMouseDown(At(minute)); if (drop.HasValue) OnMouseMove(At(drop.Value)); OnMouseUp(At(drop ?? minute));
        }
        public void Key(Keys keys) => OnKeyDown(new KeyEventArgs(keys));
        public Button Button(string id) => (Button)Controls.Find(id, false).Single();
        public string Status => Controls.Find("TimelineStatus", false).Single().Text;
    }
    public static void Run()
    {
        static void Check(bool ok, string why) { if (!ok) throw new InvalidOperationException("timeline: " + why); }
        using var host = new Form { ShowInTaskbar = false, Opacity = 0, ClientSize = new Size(720, 210) };
        var chart = new Probe(); host.Controls.Add(chart); host.Show();
        host.ClientSize = host.LogicalToDeviceUnits(new Size(720, 210));
        var draft = Draft.Parse("", "19:30,20:00", "20:00"); int changes = 0;
        chart.DraftChanged += d => { draft = d; ++changes; chart.SetDraft(d); }; // Includes the real host's silent projection echo.
        chart.SetDraft(draft); chart.SetWindows([new Window("20:00", "01:15")]);
        chart.Pointer(45, 56);
        Check(chart.Status.Contains("20:00") && chart.Status.Contains("次日 01:15") && changes == 0, "midnight segment selects CLI-supplied endpoint");
        chart.Pointer(20 * 60 + 30, 34);
        Check(draft.Openings == "19:30,20:00,20:30" && draft.ContinueAt == "20:00" && changes == 1, "close spacing, open only, no implicit mark");
        chart.Pointer(20 * 60, 34, 20 * 60 + 30);
        Check(changes == 1 && draft.ContinueAt == "20:00" && chart.Status.Contains("重复"), "collision retains both original points and permission");
        chart.Pointer(19 * 60 + 30, 34); chart.SetEveryOpening(true);
        Check(chart.Status.Contains("开窗＋继续") && !chart.Button("TimelineOpenOnly").Enabled && !chart.Button("TimelineContinue").Enabled &&
            changes == 1 && draft.ContinueAt == "20:00", "every opening is a non-mutating overlay");
        chart.SetEveryOpening(false);
        Check(chart.Status.Contains("仅开窗") && chart.Button("TimelineContinue").Enabled && draft.ContinueAt == "20:00", "marked-only restores original choices");
        chart.Button("TimelineContinue").PerformClick();
        Check(draft.ContinueAt == "19:30,20:00", "explicit continuation choice");
        chart.Button("TimelineOpenOnly").PerformClick();
        Check(draft.ContinueAt == "20:00", "explicit open-only choice");
        chart.Button("TimelineContinue").PerformClick(); chart.Pointer(20 * 60, 34, 21 * 60);
        Check(draft.ContinueAt == "19:30" && draft.Openings == "19:30,20:30,21:00", "drag revokes only the moved point's mark");
        chart.Pointer(19 * 60 + 30, 34); chart.Button("TimelineOpenOnly").PerformClick(); chart.Pointer(21 * 60, 34);
        chart.Button("TimelineContinue").PerformClick(); chart.Button("TimelineDelete").PerformClick(); chart.Pointer(21 * 60, 34);
        Check(draft.ContinueAt == "none" && draft.Openings.Contains("21:00"), "delete and recreate never resurrects permission");
        chart.Pointer(13 * 60, 84, 9 * 60);
        Check(draft.Blocks == "09:00-13:00", "leftward work creation");
        chart.Pointer(10 * 60, 84, 9 * 60); chart.Pointer(12 * 60, 84, 12 * 60 + 30);
        Check(draft.Blocks == "08:00-12:30", "work body move and end resize");
        chart.Pointer(8 * 60, 84, 8 * 60 + 30);
        Check(draft.Blocks == "08:30-12:30", "work start resize");
        chart.Pointer(9 * 60, 84); chart.Key(Keys.Delete);
        Check(draft.Blocks == "none", "delete selected work");
        chart.Key(Keys.End); chart.Key(Keys.Insert);
        Check(draft.Blocks == "23:30-24:00", "keyboard work creation up to midnight");
        chart.Key(Keys.Up); chart.Key(Keys.Insert); chart.Key(Keys.Shift | Keys.Right);
        Check(draft.Openings.StartsWith("00:00,") && !draft.Openings.Contains("23:30") && draft.ContinueAt == "none", "keyboard opening creation and move across midnight");
        chart.Key(Keys.PageDown); chart.Key(Keys.Delete);
        Check(!draft.Openings.Contains("19:30") && draft.Openings.Contains("00:00"), "keyboard exact-item selection");
        using var bitmap = new Bitmap(chart.Width, chart.Height); chart.DrawToBitmap(bitmap, chart.ClientRectangle);
    }
}
