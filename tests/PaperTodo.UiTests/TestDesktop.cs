using System.ComponentModel;
using System.Runtime.InteropServices;
using System.Text;

internal static class TestDesktop
{
    const string Prefix = "PaperTodoTests-";
    internal const string ChildFlag = "--private-desktop";

    // The STA runtime can create a message window before Main, so assigning
    // the desktop must happen at process creation, not on the WPF thread.
    internal static bool IsIsolated()
    {
        var name = new StringBuilder(256);
        const int userObjectName = 2;
        if (!GetUserObjectInformation(GetThreadDesktop(GetCurrentThreadId()), userObjectName,
                name, name.Capacity * sizeof(char), out _))
            throw new Win32Exception(Marshal.GetLastPInvokeError());
        return name.ToString().StartsWith(Prefix, StringComparison.Ordinal);
    }

    internal static int Run()
    {
        if (Environment.GetCommandLineArgs().Contains(ChildFlag))
            throw new InvalidOperationException("Cannot run UI tests outside the test desktop.");
        var name = Prefix + Guid.NewGuid().ToString("N");
        const uint genericAll = 0x10000000;
        var desktop = CreateDesktop(name, 0, 0, 0, genericAll, 0);
        if (desktop == 0) throw new Win32Exception(Marshal.GetLastPInvokeError());
        ProcessInfo process = default;
        try
        {
            var start = new StartupInfo { Size = Marshal.SizeOf<StartupInfo>(), Desktop = name };
            var command = new StringBuilder($"{Environment.CommandLine} {ChildFlag}");
            if (!CreateProcess(Environment.ProcessPath!, command, 0, 0, true, 0, 0, null, ref start, out process))
                throw new Win32Exception(Marshal.GetLastPInvokeError());
            if (WaitForSingleObject(process.Process, uint.MaxValue) != 0 ||
                !GetExitCodeProcess(process.Process, out var exitCode))
                throw new Win32Exception(Marshal.GetLastPInvokeError());
            return exitCode;
        }
        finally
        {
            if (process.Thread != 0) CloseHandle(process.Thread);
            if (process.Process != 0) CloseHandle(process.Process);
            CloseDesktop(desktop);
        }
    }

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    struct StartupInfo
    {
        public int Size;
        public nint Reserved;
        public string Desktop;
        public nint Title;
        public int X, Y, Width, Height, Columns, Rows, Attributes, Flags;
        public short ShowWindow, ReservedSize;
        public nint ReservedData, Input, Output, Error;
    }

    [StructLayout(LayoutKind.Sequential)]
    struct ProcessInfo
    {
        public nint Process, Thread;
        public uint ProcessId, ThreadId;
    }

    [DllImport("user32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    static extern nint CreateDesktop(string name, nint device, nint mode, uint flags, uint access, nint security);
    [DllImport("user32.dll")]
    static extern bool CloseDesktop(nint desktop);
    [DllImport("user32.dll", SetLastError = true)]
    static extern nint GetThreadDesktop(uint threadId);
    [DllImport("user32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    static extern bool GetUserObjectInformation(nint handle, int index, StringBuilder value, int size, out int needed);
    [DllImport("kernel32.dll")]
    static extern uint GetCurrentThreadId();
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    static extern bool CreateProcess(string application, StringBuilder command, nint processSecurity, nint threadSecurity,
        bool inherit, uint flags, nint environment, string? directory, ref StartupInfo start, out ProcessInfo process);
    [DllImport("kernel32.dll", SetLastError = true)]
    static extern uint WaitForSingleObject(nint handle, uint milliseconds);
    [DllImport("kernel32.dll", SetLastError = true)]
    static extern bool GetExitCodeProcess(nint process, out int exitCode);
    [DllImport("kernel32.dll")]
    static extern bool CloseHandle(nint handle);
}
