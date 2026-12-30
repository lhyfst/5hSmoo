using System.ComponentModel;
using System.Runtime.InteropServices;
using System.Security;
using System.Security.Cryptography;
using System.Text;
using Microsoft.Win32.SafeHandles;

namespace Smoo.Tray;

// Registered describes our shortcut, not the effective Windows/organization startup policy.
internal sealed record LoginStartupState(bool Registered, bool CanChange, string Detail);

internal sealed class LoginAtStartup(string startupDirectory, string executable, string recoveryDirectory)
{
    private const string Name = "5hSmoo.lnk", Arguments = "--login", Description = "5hSmoo · 登录时启动托盘";
    private const string Conflict = "启动文件夹有同名项，但不属于本位置或已被修改。不会覆盖或移除它；请在 Windows 启动文件夹中核对。";
    private string Link => Path.Combine(startupDirectory, Name);
    private string Working => Path.GetDirectoryName(executable)!;

    internal static LoginAtStartup Current()
    {
        try {
            var local = Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);
            var startup = Environment.GetFolderPath(Environment.SpecialFolder.Startup);
            var expected = Path.GetFullPath(Path.Combine(AppContext.BaseDirectory, "5hSmoo.exe"));
            // Never register dotnet.exe, a launcher, or another copy found on PATH.
            return new(startup, SamePath(expected, Environment.ProcessPath) ? expected : "",
                local.Length == 0 ? "" : Path.Combine(local, "5hSmoo", "LoginBackups"));
        } catch (Exception e) when (Recoverable(e)) { return new("", "", ""); }
    }

    private static bool SamePath(string a, string? b) => b != null && Path.IsPathFullyQualified(b) &&
        string.Equals(Path.GetFullPath(a), Path.GetFullPath(b), StringComparison.OrdinalIgnoreCase);
    private static bool Recoverable(Exception e) => e is IOException or UnauthorizedAccessException or SecurityException
        or ArgumentException or NotSupportedException or COMException or Win32Exception or InvalidOperationException
        or TypeLoadException or InvalidCastException or System.Reflection.TargetInvocationException or Microsoft.CSharp.RuntimeBinder.RuntimeBinderException;
    private static LoginStartupState Unavailable => new(false, false, "无法核对登录项。请检查当前程序位置、启动文件夹和访问权限。");
    private static LoginStartupState Foreign => new(false, false, Conflict);

    // Match the exact bytes we published AND the original installation path. Keep the copy outside
    // Startup so disabling is reversible. Never interpret or resolve an unknown shortcut.
    private string Backup(byte[] bytes)
    {
        using var hash = IncrementalHash.CreateHash(HashAlgorithmName.SHA256);
        hash.AppendData(Encoding.UTF8.GetBytes(Path.GetFullPath(executable) + "\0")); hash.AppendData(bytes);
        return Path.Combine(recoveryDirectory, "5hSmoo-" + Convert.ToHexString(hash.GetHashAndReset()) + ".lnk");
    }
    private static byte[]? LinkBytes(FileStream file)
    {
        if (file.Length is <= 0 or > 1024 * 1024) return null;
        var bytes = new byte[(int)file.Length]; file.ReadExactly(bytes); return bytes;
    }
    private static bool Regular(FileAttributes attributes) => (attributes & (FileAttributes.Directory | FileAttributes.ReparsePoint)) == 0;
    private bool MatchesBackup(byte[] bytes)
    {
        string path = Backup(bytes);
        try {
            if (!Regular(File.GetAttributes(path))) return false;
            using var file = File.OpenRead(path);
            return file.Length == bytes.Length && bytes.AsSpan().SequenceEqual(LinkBytes(file));
        } catch (FileNotFoundException) { return false; } catch (DirectoryNotFoundException) { return false; }
    }
    internal LoginStartupState Read()
    {
        try {
            if (!Path.IsPathFullyQualified(executable) || !Path.IsPathFullyQualified(startupDirectory) ||
                !Path.IsPathFullyQualified(recoveryDirectory) || !string.Equals(Path.GetFileName(executable), "5hSmoo.exe", StringComparison.OrdinalIgnoreCase) ||
                !File.Exists(executable) || !Directory.Exists(startupDirectory)) return Unavailable;
            FileAttributes attrs;
            try { attrs = File.GetAttributes(Link); }
            catch (FileNotFoundException) { return new(false, true, "未登记登录项。移动程序后不会自动重新登记。"); }
            if (!Regular(attrs)) return Foreign;
            using var file = File.OpenRead(Link);
            return LinkBytes(file) is { } bytes && MatchesBackup(bytes)
                ? new(true, true, "已为此位置登记；Windows 设置或组织策略仍可能阻止登录启动。") : Foreign;
        } catch (Exception e) when (Recoverable(e)) { return Unavailable; }
    }

    internal LoginStartupState Set(bool enabled)
    {
        var before = Read();
        if (!before.CanChange || before.Registered == enabled) return before;
        try {
            if (enabled) Register(); else Unregister();
            var after = Read();
            return !enabled && after is { CanChange: true, Registered: false }
                ? after with { Detail = "已关闭登录启动，原快捷方式在应用的 LoginBackups 文件夹中保留。" } : after;
        } catch (Exception e) when (Recoverable(e)) {
            var now = Read();
            return now with { Detail = "未能完成登录项修改；请检查权限、文件占用或同名项。" + now.Detail };
        }
    }

    private void Register()
    {
        Directory.CreateDirectory(recoveryDirectory);
        // Generate with the standard Windows shortcut API; no script, command line or shell is run.
        // WScript.Shell loads an existing .lnk, so generate the shortcut in a fresh private temp folder.
        var temp = Directory.CreateTempSubdirectory("5hSmoo-login-");
        string fresh = Path.Combine(temp.FullName, Name);
        try {
            Shortcut(fresh, write: true);
            if (!Shortcut(fresh, write: false)) throw new IOException("Shortcut did not round-trip");
            byte[] bytes;
            using (var file = File.OpenRead(fresh)) bytes = LinkBytes(file) ?? throw new IOException("Invalid shortcut size");
            try { File.Copy(fresh, Backup(bytes), overwrite: false); }
            catch (IOException) when (MatchesBackup(bytes)) { /* already preserved */ }
            // An exclusive copy will not replace another install that registered between Read and Set.
            File.Copy(fresh, Link, overwrite: false);
        } finally {
            // Only the fresh temporary shortcut is disposable. Never recursively clean a user folder.
            if (File.Exists(fresh)) File.Delete(fresh);
            temp.Delete();
        }
    }
    private bool Shortcut(string path, bool write)
    {
        object shell = Activator.CreateInstance(Type.GetTypeFromProgID("WScript.Shell", throwOnError: true)!)!;
        try {
            object shortcut = ((dynamic)shell).CreateShortcut(path);
            try {
                dynamic s = shortcut;
                if (write) {
                    s.TargetPath = executable; s.Arguments = Arguments; s.WorkingDirectory = Working; s.Description = Description;
                    s.Save(); return true;
                }
                return SamePath(executable, (string)s.TargetPath) && (string)s.Arguments == Arguments &&
                    SamePath(Working, (string)s.WorkingDirectory) && (string)s.Description == Description;
            } finally { Marshal.FinalReleaseComObject(shortcut); }
        } finally { Marshal.FinalReleaseComObject(shell); }
    }

    // Verify and unlink by the SAME handle: a replacement raced into this name cannot be removed.
    // The byte-identical recovery .lnk was saved before opt-in; do not touch any StartupApproved setting.
    private void Unregister()
    {
        using var handle = CreateFile(Link, 0x80010000 /* GENERIC_READ | DELETE */, FileShare.Read,
            IntPtr.Zero, FileMode.Open, 0x00200000 /* OPEN_REPARSE_POINT */, IntPtr.Zero);
        if (handle.IsInvalid) throw new Win32Exception(Marshal.GetLastWin32Error());
        using var file = new FileStream(handle, FileAccess.Read);
        if (LinkBytes(file) is not { } bytes || !MatchesBackup(bytes)) throw new IOException(Conflict);
        byte delete = 1;
        if (!SetFileInformationByHandle(handle, 4 /* FileDispositionInfo */, ref delete, 1))
            throw new Win32Exception(Marshal.GetLastWin32Error());
    }
    [DllImport("kernel32.dll", EntryPoint = "CreateFileW", CharSet = CharSet.Unicode, ExactSpelling = true, SetLastError = true)]
    private static extern SafeFileHandle CreateFile(string path, uint access, FileShare share, IntPtr security, FileMode disposition, uint flags, IntPtr template);
    [DllImport("kernel32.dll", ExactSpelling = true, SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool SetFileInformationByHandle(SafeFileHandle handle, int infoClass, ref byte info, uint size);

    internal static void SelfTest()
    {
        static void Check(bool ok, string name) { if (!ok) throw new InvalidOperationException("Login shortcut: " + name); }
        var root = Directory.CreateTempSubdirectory("5hSmoo-login-test-");
        string startup = Directory.CreateDirectory(Path.Combine(root.FullName, "模拟 Startup")).FullName;
        string backup = Path.Combine(root.FullName, "模拟 Backup");
        string package = Directory.CreateDirectory(Path.Combine(root.FullName, "安装 路径")).FullName;
        string exe = Path.Combine(package, "5hSmoo.exe"), link = Path.Combine(startup, Name);
        File.WriteAllText(exe, "fixture, never executed");
        var entry = new LoginAtStartup(startup, exe, backup);
        try {
            Check(entry.Read() is { Registered: false, CanChange: true } && !Directory.Exists(backup), "read-only default");
            Check(entry.Set(true).Registered && entry.Shortcut(link, write: false), "exact Unicode target, arguments and working directory");
            byte[] original = File.ReadAllBytes(link);
            string otherExe = Path.Combine(root.FullName, "5hSmoo.exe"); File.WriteAllText(otherExe, "other copy");
            var other = new LoginAtStartup(startup, otherExe, backup);
            Check(!other.Read().CanChange && !other.Set(false).CanChange && !other.Set(true).CanChange, "another install cannot adopt or remove");
            Check(File.ReadAllBytes(link).SequenceEqual(original), "foreign install left original untouched");
            using (File.OpenRead(link)) Check(entry.Set(false).Registered, "sharing denial preserves item");
            File.AppendAllText(link, "external edit");
            Check(!entry.Set(false).CanChange && !entry.Set(true).CanChange && File.ReadAllBytes(link).Length > original.Length, "external edit preserved");
            File.Move(link, Path.Combine(root.FullName, "edited.lnk")); File.WriteAllBytes(link, original);
            Check(entry.Set(false) is { Registered: false, CanChange: true } && !File.Exists(link) &&
                File.ReadAllBytes(entry.Backup(original)).SequenceEqual(original), "opt-out with recoverable original");
            Check(!entry.Set(false).Registered && entry.Set(true).Registered, "repeat explicit opt-in/out");
            File.Move(link, Path.Combine(root.FullName, "removed-externally.lnk"));
            Check(!entry.Read().Registered && !File.Exists(link), "external removal is not repaired");
            File.WriteAllText(link, "unrelated");
            Check(!entry.Set(true).CanChange && !entry.Set(false).CanChange && File.ReadAllText(link) == "unrelated", "same-name collision untouched");
        } finally { root.Delete(recursive: true); } // Our private, freshly-created synthetic test tree only.
    }
}
