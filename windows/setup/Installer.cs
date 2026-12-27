using System;
using System.IO;
using System.Reflection;
using System.Runtime.InteropServices;
using Microsoft.Win32;

static class Installer
{
    public const string Key = @"Software\MojoWindowsDev";
    public static readonly string Version = Assembly.GetExecutingAssembly().GetName().Version.ToString(3);
    public static Stream Resource(string name) { return Assembly.GetExecutingAssembly().GetManifestResourceStream(name); }
    public static string Read(string name)
    {
        using (var k = Registry.CurrentUser.OpenSubKey(Key))
            return k == null ? "" : Convert.ToString(k.GetValue(name));
    }

    delegate int Handler(IntPtr context, uint type, uint record);
    [DllImport("msi.dll")] static extern uint MsiSetInternalUI(uint level, IntPtr hwnd);
    [DllImport("msi.dll")] static extern uint MsiSetExternalUIRecord(Handler cb, uint filter, IntPtr ctx, IntPtr previous);
    [DllImport("msi.dll")] static extern int MsiRecordGetInteger(uint record, uint field);
    [DllImport("msi.dll", CharSet=CharSet.Unicode)] static extern uint MsiInstallProduct(string file, string properties);
    [DllImport("msi.dll", CharSet=CharSet.Unicode)] static extern uint MsiEnableLog(uint mode, string file, uint flags);

    public static string Validate(string input)
    {
        if (String.IsNullOrWhiteSpace(input) || input.Length < 3 || input[1] != ':' || input[2] != '\\'
            || input.IndexOfAny(new char[] {'"', ';', '*', '?', '\r', '\n'}) >= 0)
            throw new ArgumentException();
        string folder = Path.GetFullPath(input).TrimEnd('\\');
        if (folder.Length < 4 || folder.Length > 200 || File.Exists(folder) ||
            !Directory.Exists(Path.GetPathRoot(folder)) || folder.EndsWith(".") || folder.EndsWith(" "))
            throw new ArgumentException();
        return folder;
    }

    public static uint Run(string properties, string log, Action<int> progress)
    {
        // MSI repairs look up the original package name in the current source folder.
        string work = Directory.CreateDirectory(Path.Combine(Path.GetTempPath(), "Mojo-" + Guid.NewGuid().ToString("N"))).FullName;
        string file = Path.Combine(work, "mojo-windows-x64-" + Version + ".msi");
        int total = 0, ticks = 0, increment = 0, last = 0;
        bool estimating = true;
        Handler handler = delegate(IntPtr ctx, uint type, uint record) {
            if ((type >> 24) == 9) ticks += increment;
            else if ((type >> 24) == 10) {
                int value = MsiRecordGetInteger(record, 2);
                switch (MsiRecordGetInteger(record, 1)) {
                    case 0:
                        total = value;
                        ticks = increment = 0;
                        estimating = MsiRecordGetInteger(record, 4) == 1;
                        break;
                    case 1: increment = MsiRecordGetInteger(record, 3) == 1 ? value : 0; break;
                    case 2: ticks += value; break;
                    case 3: total += value; break;
                }
            }
            if (total > 0) {
                int pct = Math.Min(99, (estimating ? 2 : 15) + (int)((long)ticks * (estimating ? 13 : 84) / total));
                if (pct > last) { last = pct; progress(pct); }
            }
            return 1;
        };
        uint old = MsiSetInternalUI(2, IntPtr.Zero);
        try {
            using (var input = Resource("package.msi"))
            using (var output = new FileStream(file, FileMode.CreateNew, FileAccess.Write, FileShare.None))
                input.CopyTo(output);
            progress(2);
            MsiEnableLog(0x1fff, log, 0);
            MsiSetExternalUIRecord(handler, (1u << 10) | (1u << 9), IntPtr.Zero, IntPtr.Zero);
            uint result = MsiInstallProduct(file, "REBOOT=ReallySuppress " + properties);
            if (result == 0 || result == 3010) progress(100);
            return result;
        } finally {
            MsiSetExternalUIRecord(null, 0, IntPtr.Zero, IntPtr.Zero);
            GC.KeepAlive(handler);
            MsiEnableLog(0, null, 0);
            MsiSetInternalUI(old, IntPtr.Zero);
            try { File.Delete(file); Directory.Delete(work); } catch (IOException) { }
        }
    }
}
