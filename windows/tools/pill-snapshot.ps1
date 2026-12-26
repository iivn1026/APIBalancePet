# Reads back the floating pill of a running APIBalancePet: where it is, whether it is visible and in the
# topmost band, and the bitmap Windows holds for it (with the GDI text that PrintWindow renders into it).
# Usage: pill-snapshot.ps1 -ProcessId <pid> -Path <png> -Log <txt>
param([Parameter(Mandatory)] [int] $ProcessId, [Parameter(Mandatory)] [string] $Path, [string] $Log)
Add-Type -AssemblyName System.Drawing
Add-Type @"
using System; using System.Runtime.InteropServices; using System.Text;
public static class PillSnap {
  public delegate bool EnumProc(IntPtr h, IntPtr l);
  [StructLayout(LayoutKind.Sequential)] public struct RECT { public int Left, Top, Right, Bottom; }
  [DllImport("user32.dll")] public static extern bool EnumWindows(EnumProc cb, IntPtr l);
  [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
  [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int GetClassNameW(IntPtr h, StringBuilder s, int n);
  [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr h);
  [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr h, out RECT r);
  [DllImport("user32.dll")] public static extern IntPtr GetWindow(IntPtr h, uint cmd);
  [DllImport("user32.dll")] public static extern IntPtr GetTopWindow(IntPtr h);
  [DllImport("user32.dll")] public static extern int GetWindowLongW(IntPtr h, int index);
  [DllImport("user32.dll")] public static extern bool PrintWindow(IntPtr h, IntPtr dc, uint flags);
  [DllImport("user32.dll")] public static extern IntPtr GetDC(IntPtr h);
  [DllImport("user32.dll")] public static extern int ReleaseDC(IntPtr h, IntPtr dc);
  [DllImport("user32.dll")] public static extern bool InvalidateRect(IntPtr h, IntPtr rect, bool erase);
  [DllImport("user32.dll")] public static extern bool UpdateWindow(IntPtr h);
  [DllImport("user32.dll")] public static extern bool RedrawWindow(IntPtr h, IntPtr rect, IntPtr region, uint flags);
  [DllImport("user32.dll")] public static extern bool IsWindow(IntPtr h);
  [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr h, int cmd);
  public static IntPtr Find(uint pid) {
    IntPtr found = IntPtr.Zero;
    EnumWindows((h, l) => {
      uint p; GetWindowThreadProcessId(h, out p);
      if (p == pid) {
        var n = new StringBuilder(128); GetClassNameW(h, n, 128);
        if (n.ToString() == "APIBalancePetPill") { found = h; return false; }
      }
      return true; }, IntPtr.Zero);
    return found;
  }
  public static string Describe(IntPtr h) {
    RECT r; GetWindowRect(h, out r);
    return "hwnd=" + h + " visible=" + IsWindowVisible(h) + " rect=" + r.Left + "," + r.Top + "," + r.Right + "," + r.Bottom + " size=" + (r.Right - r.Left) + "x" + (r.Bottom - r.Top) + " style=0x" + GetWindowLongW(h, -16).ToString("X") + " exStyle=0x" + GetWindowLongW(h, -20).ToString("X");
  }
  public static string Topmost() {
    var s = new StringBuilder(); int n = 0;
    for (IntPtr h = GetWindow(IntPtr.Zero, 0); h != IntPtr.Zero && n < 20; h = GetWindow(h, 2)) { s.AppendLine("  topmost: " + Describe(h)); n++; }
    return s.Length == 0 ? "  topmost: (none)\n" : s.ToString();
  }
  public static bool Capture(IntPtr h, IntPtr dc) { return PrintWindow(h, dc, 2); }
}
"@
$lines = New-Object System.Collections.Generic.List[string]
$pill = [PillSnap]::Find([uint32]$ProcessId)
if ($pill -eq [IntPtr]::Zero) { $lines.Add("pill: not found for pid $ProcessId"); if ($Log) { $lines | Set-Content -Path $Log }; exit 0 }
$lines.Add("pill: " + [PillSnap]::Describe($pill))
$rect = New-Object PillSnap+RECT
[PillSnap]::GetWindowRect($pill, [ref]$rect) | Out-Null
$w = $rect.Right - $rect.Left; $h = $rect.Bottom - $rect.Top
if ($w -gt 0 -and $h -gt 0) {
  $bitmap = New-Object System.Drawing.Bitmap $w, $h, ([System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
  $graphics = [System.Drawing.Graphics]::FromImage($bitmap)
  $hdc = $graphics.GetHdc()
  # Ask the window for a real repaint of its layered surface into whatever DC PrintWindow is given.
  $ok = [PillSnap]::Capture($pill, $hdc)
  $graphics.ReleaseHdc($hdc); $graphics.Dispose()
  $lines.Add("pill: PrintWindow=$ok")
  # Summarise: how many pixels are inside the rounded body, how many carry text/icon ink, and the corner colour.
  $inside = 0; $ink = 0; $transparentOrBlack = 0
  for ($y = 0; $y -lt $h; $y++) { for ($x = 0; $x -lt $w; $x++) {
    $c = $bitmap.GetPixel($x, $y)
    if ($c.R -ge 230 -and $c.G -ge 232 -and $c.B -ge 236) { $inside++ }
    elseif ($c.R -lt 140 -and $c.G -lt 140 -and $c.B -lt 150 -and ($c.R + $c.G + $c.B) -gt 0) { $ink++ }
    elseif ($c.R -eq 0 -and $c.G -eq 0 -and $c.B -eq 0) { $transparentOrBlack++ }
  } }
  $corner = $bitmap.GetPixel(0, 0); $middle = $bitmap.GetPixel([int]($w / 2), [int]($h / 2))
  $lines.Add("pill: body=$inside ink=$ink transparent=$transparentOrBlack corner=$($corner.R),$($corner.G),$($corner.B) middle=$($middle.R),$($middle.G),$($middle.B)")
  $bitmap.Save($Path, [System.Drawing.Imaging.ImageFormat]::Png)
  $bitmap.Dispose()
}
$lines.Add("band (top of z-order):")
$lines.Add(([PillSnap]::Topmost()).TrimEnd())
$lines | ForEach-Object { $_ }
if ($Log) { $lines | Set-Content -Path $Log }
