# Prints every top-level window of the given process with its class, visibility and rectangle.
param([Parameter(Mandatory)] [int] $ProcessId)
Add-Type @"
using System; using System.Runtime.InteropServices; using System.Text;
public static class WinList {
  public delegate bool EnumProc(IntPtr h, IntPtr l);
  [DllImport("user32.dll")] public static extern bool EnumWindows(EnumProc cb, IntPtr l);
  [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
  [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr h);
  [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr h, out RECT r);
  [DllImport("user32.dll")] public static extern int GetClassName(IntPtr h, StringBuilder s, int n);
  [StructLayout(LayoutKind.Sequential)] public struct RECT { public int Left, Top, Right, Bottom; }
  public static string[] List(uint pid) {
    var rows = new System.Collections.Generic.List<string>();
    EnumWindows((h, l) => {
      uint p; GetWindowThreadProcessId(h, out p);
      if (p == pid) {
        RECT r; GetWindowRect(h, out r);
        var n = new StringBuilder(128); GetClassName(h, n, 128);
        rows.Add(n + " visible=" + IsWindowVisible(h) + " " + r.Left + "," + r.Top + "," + r.Right + "," + r.Bottom);
      }
      return true; }, IntPtr.Zero);
    return rows.ToArray();
  }
}
"@
[WinList]::List([uint32]$ProcessId) | ForEach-Object { "window: $_" }
