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

    private static bool SamePath(string a, string? b)
    {
        if (!Path.IsPathFullyQualified(a) || b == null || !Path.IsPathFullyQualified(b)) return false;
        a = Path.TrimEndingDirectorySeparator(Path.GetFullPath(a)); b = Path.TrimEndingDirectorySeparator(Path.GetFullPath(b));
        if (string.Equals(a, b, StringComparison.OrdinalIgnoreCase)) return true;
        // Shell Link may expand an existing 8.3 component (including the user's TEMP path). Compare the
        // OS's long spellings, not just leaf names; don't search for or resolve a moved target.
        static string? LongPath(string path) {
            var text = new StringBuilder(32768);
            uint n = GetLongPathNameW(path, text, (uint)text.Capacity);
            return n > 0 && n < text.Capacity ? text.ToString() : null;
        }
        return LongPath(a) is string left && string.Equals(left, LongPath(b), StringComparison.OrdinalIgnoreCase);
    }
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, ExactSpelling = true)]
    private static extern uint GetLongPathNameW(string path, [Out] StringBuilder text, uint capacity);
    private static bool Recoverable(Exception e) => e is IOException or InvalidDataException or UnauthorizedAccessException or SecurityException
        or ArgumentException or NotSupportedException or COMException or Win32Exception or InvalidOperationException
        or TypeLoadException or InvalidCastException or System.Reflection.TargetInvocationException;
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
        var temp = Directory.CreateTempSubdirectory("5hSmoo-login-");
        string fresh = Path.Combine(temp.FullName, Name);
        try {
            Shortcut(fresh, write: true);
            Shortcut(fresh, write: false);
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
    // Unicode vtable from ShObjIdl_core.h. IPersistFile loads/saves the .lnk; never call Resolve or run it.
    [ComImport, Guid("000214F9-0000-0000-C000-000000000046"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IShellLinkW {
        void GetPath([Out, MarshalAs(UnmanagedType.LPWStr)] StringBuilder text, int capacity, IntPtr findData, uint flags);
        void GetIDList(out IntPtr list);
        void SetIDList(IntPtr list);
        void GetDescription([Out, MarshalAs(UnmanagedType.LPWStr)] StringBuilder text, int capacity);
        void SetDescription([MarshalAs(UnmanagedType.LPWStr)] string text);
        void GetWorkingDirectory([Out, MarshalAs(UnmanagedType.LPWStr)] StringBuilder text, int capacity);
        void SetWorkingDirectory([MarshalAs(UnmanagedType.LPWStr)] string text);
        void GetArguments([Out, MarshalAs(UnmanagedType.LPWStr)] StringBuilder text, int capacity);
        void SetArguments([MarshalAs(UnmanagedType.LPWStr)] string text);
        void GetHotkey(out ushort key);
        void SetHotkey(ushort key);
        void GetShowCmd(out int command);
        void SetShowCmd(int command);
        void GetIconLocation([Out, MarshalAs(UnmanagedType.LPWStr)] StringBuilder text, int capacity, out int index);
        void SetIconLocation([MarshalAs(UnmanagedType.LPWStr)] string path, int index);
        void SetRelativePath([MarshalAs(UnmanagedType.LPWStr)] string path, uint reserved);
        void Resolve(IntPtr parent, uint flags);
        void SetPath([MarshalAs(UnmanagedType.LPWStr)] string path);
    }
    private void Shortcut(string path, bool write)
    {
        object instance = Activator.CreateInstance(Type.GetTypeFromCLSID(new Guid("00021401-0000-0000-C000-000000000046"), throwOnError: true)!)!;
        try {
            var shell = (IShellLinkW)instance;
            var file = (System.Runtime.InteropServices.ComTypes.IPersistFile)instance;
            if (write) {
                shell.SetPath(executable); shell.SetWorkingDirectory(Working); shell.SetArguments(Arguments); shell.SetDescription(Description);
                file.Save(path, true); return;
            }
            file.Load(path, 0); // STGM_READ, no shell UI or target resolution
            var text = new StringBuilder(32768);
            shell.GetPath(text, text.Capacity, IntPtr.Zero, 0);
            if (!SamePath(executable, text.ToString())) throw new InvalidDataException("target mismatch");
            text.Clear(); shell.GetWorkingDirectory(text, text.Capacity);
            if (!SamePath(Working, text.ToString())) throw new InvalidDataException("working directory mismatch");
            text.Clear(); shell.GetArguments(text, text.Capacity);
            if (text.ToString() != Arguments) throw new InvalidDataException("argument mismatch");
            text.Clear(); shell.GetDescription(text, text.Capacity);
            if (text.ToString() != Description) throw new InvalidDataException("description mismatch");
        } finally { Marshal.FinalReleaseComObject(instance); }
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
            try { entry.Register(); entry.Shortcut(link, write: false); }
            catch (Exception e) when (Recoverable(e)) {
                var reason = e is InvalidDataException ? e.Message : $"{e.GetType().Name} 0x{e.HResult:X8}";
                throw new InvalidOperationException("Login shortcut: create or read the Unicode test shortcut: " + reason);
            }
            Check(entry.Read() is { Registered: true, CanChange: true } && entry.Set(true).Registered, "saved shortcut ownership and explicit opt-in");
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
