namespace Smoo.Tray;

internal static class Program
{
    [STAThread]
    private static int Main(string[] args)
    {
        ApplicationConfiguration.Initialize();
        if (args is ["--self-test"]) return SelfTest.Run();
        bool loginLaunch = args is ["--login"];
        if (!loginLaunch && args.Length != 0) return 2;
        var login = LoginAtStartup.Current();
        using var form = new MainForm(new Client(LocalCli.Run), login.Read, login.Set);
        if (loginLaunch) {
            // Create the dispatcher handle, not a visible window. Shown is never required to start the worker.
            form.FormClosed += (_, _) => Application.ExitThread();
            _ = form.Handle;
            form.BeginInvoke(form.StartDesktop);
            Application.Run();
        } else {
            form.Shown += (_, _) => form.StartDesktop();
            Application.Run(form);
        }
        return 0;
    }
}
