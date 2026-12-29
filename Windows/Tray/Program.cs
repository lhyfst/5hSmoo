namespace Smoo.Tray;

internal static class Program
{
    [STAThread]
    private static int Main(string[] args)
    {
        ApplicationConfiguration.Initialize();
        if (args is ["--self-test"]) return SelfTest.Run();
        if (args.Length != 0) return 2;
        Application.Run(new MainForm(new Client(LocalCli.Run)));
        return 0;
    }
}
