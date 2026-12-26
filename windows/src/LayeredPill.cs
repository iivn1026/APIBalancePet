using System.Collections.Concurrent;
using System.Runtime.InteropServices;

namespace ApiBalancePet;

/// <summary>
/// The floating pill: a Win32 layered window painted with GDI. Layered windows support real
/// per-pixel transparency on every Windows version, unlike WinUI content, whose opaque surface
/// showed as a white frame around the rounded bar.
/// The window lives on its own thread with its own message loop; drawing happens there, and
/// the UI thread only posts small commands to it.
/// </summary>
public sealed class LayeredPill
{
    private const int WsPopup = unchecked((int)0x80000000);
    private const int WsExLayered = 0x00080000;
    private const int WsExToolWindow = 0x00000080;
    private const int WsExTopmost = 0x00000008;
    private const uint SwpNoActivate = 0x0010;
    private const uint SwpNoZOrder = 0x0004;
    private const int UlwAlpha = 0x02;
    private const uint WmApp = 0x8000;
    private const uint WmRender = WmApp + 1;
    private const uint WmMoveTo = WmApp + 2;
    private const uint WmMouseMove = 0x0200;
    private const uint WmLButtonDown = 0x0201;
    private const uint WmLButtonUp = 0x0202;
    private const uint WmRButtonUp = 0x0205;
    private const uint WmTimer = 0x0113;
    private const int HtCaption = 2;
    private const int HtClient = 1;
    private const int WmNcHitTest = 0x0084;

    private const int Height = 34;
    private const int Radius = 17;

    private readonly Thread thread;
    private readonly ManualResetEventSlim ready = new();
    private readonly object gate = new();
    private volatile uint threadId;
    private volatile PillText text = new("—", "", false, false, false, "");
    private nint hwnd;
    private nint font;
    private int width = 112;
    private int pendingX = int.MinValue;
    private bool paintedOnce;
    private int pendingY = int.MinValue;

    private static readonly WndProc Proc = WindowProc;
    private static LayeredPill? owner;

    public LayeredPill()
    {
        owner = this;
        thread = new Thread(Run) { IsBackground = true, Name = "pill" };
        thread.SetApartmentState(ApartmentState.STA);
        thread.Start();
        if (!ready.Wait(5000)) App.Log("pill: window did not come up");
    }

    /// <summary>Left click, right click and finished drags tell the app what the user did.</summary>
    public event Action? Clicked;
    public event Action? RightClicked;
    public event Action<int, int>? Moved;

    /// <summary>Shows the pill with its top-left corner at (x, y).</summary>
    public void Show(int x, int y)
    {
        targetX = x;
        targetY = y;
        Apply();
    }

    public void Render(PillText next)
    {
        lock (gate) text = next;
        Apply();
    }

    private volatile int targetX = int.MinValue;
    private volatile int targetY = int.MinValue;

    /// <summary>Target position, applied by the window thread on its next drained item.</summary>
    private readonly ConcurrentQueue<Action> work = new();

    /// <summary>
    /// Queues drawing work on the window thread. Windows drops threaded messages posted before
    /// that thread has created its message queue, so a queue drained by a 15 ms timer is used.
    /// </summary>
    private void Apply()
    {
        if (threadId == 0) return;
        work.Enqueue(() =>
        {
            try { Place(); }
            catch (Exception error) { App.Log("pill: place failed: " + error); }
        });
    }

    private void Run()
    {
        threadId = GetCurrentThreadId();
        var instance = GetModuleHandle(null);
        var wc = new WndClass
        {
            style = 0x0001 | 0x0002,
            lpfnWndProc = Marshal.GetFunctionPointerForDelegate(Proc),
            hInstance = instance,
            lpszClassName = "APIBalancePetPill",
            hCursor = LoadCursor(0, 32644 /* IDC_SIZEALL */),
        };
        var registered = RegisterClassW(ref wc);
        App.Log($"pill: class registered={registered} error={Marshal.GetLastWin32Error()}");
        hwnd = CreateWindowEx(WsExLayered | WsExToolWindow | WsExTopmost, "APIBalancePetPill", "APIBalancePet",
            WsPopup, 0, 0, width, Height, 0, 0, instance, 0);
        App.Log($"pill: window created hwnd={hwnd} error={Marshal.GetLastWin32Error()}");
        // Without ShowWindow the window is never visible, whatever it paints.
        SetWindowPos(hwnd, -1 /* HWND_TOPMOST */, 0, 0, 0, 0,
            0x0001 | 0x0002 | 0x0040 /* NOSIZE | NOMOVE | SHOWWINDOW */);
        App.Log($"pill: shown visible={IsWindowVisible(hwnd)}");
        font = CreateFontW(-13, 0, 0, 0, 600, 0, 0, 0, 1, 0, 0, 5, 0, "Segoe UI");
        App.Log($"pill: font={font}");
        ready.Set();
        SetTimer(hwnd, 1, 15, 0);
        Place();
        while (GetMessageW(out var message, 0, 0, 0) > 0)
        {
            if (message.message == WmTimer)
            {
                while (work.TryDequeue(out var action)) action();
                continue;
            }
            TranslateMessage(ref message);
            DispatchMessageW(ref message);
        }
    }

    private static nint WindowProc(nint hwnd, uint message, nint wParam, nint lParam)
    {
        var pill = owner;
        if (pill is null || pill.hwnd != hwnd) return DefWindowProcW(hwnd, message, wParam, lParam);
        try
        {
            return pill.Handle(hwnd, message, wParam, lParam);
        }
        catch (Exception error)
        {
            App.Log("pill: " + message + " failed: " + error);
            return DefWindowProcW(hwnd, message, wParam, lParam);
        }
    }

    private nint Handle(nint hwnd, uint message, nint wParam, nint lParam)
    {
        switch (message)
        {
            case WmRender:
                Place();
                return 0;
            case WmMoveTo:
                pendingX = (int)wParam;
                pendingY = (int)lParam;
                Place();
                return 0;
            case WmNcHitTest:
                return HtCaption; // lets the user drag the bar by its body
            case WmLButtonUp:
                draggedView = !dragged;
                dragged = false;
                GetWindowRect(hwnd, out var rect);
                if (draggedView)
                {
                    Clamp(ref rect);
                    Moved?.Invoke(rect.Left, rect.Top);
                }
                else
                {
                    Clicked?.Invoke();
                }
                return 0;
            case WmMouseMove:
                if ((wParam & 0x1) != 0) dragged = true;
                return 0;
            case WmRButtonUp:
                RightClicked?.Invoke();
                return 0;
        }
        return DefWindowProcW(hwnd, message, wParam, lParam);
    }

    private bool dragged;
    private bool draggedView;

    private void Place()
    {
        PillText current;
        lock (gate) current = text;
        width = current.Width;
        GetWindowRect(hwnd, out var rect);
        var x = pendingX != int.MinValue ? pendingX : targetX != int.MinValue ? targetX : rect.Left;
        var y = pendingY != int.MinValue ? pendingY : targetY != int.MinValue ? targetY : rect.Top;
        pendingX = int.MinValue;
        pendingY = int.MinValue;
        SetWindowPos(hwnd, 0, x, y, width, Height, SwpNoActivate | SwpNoZOrder);
        Paint(current);
    }

    private void Paint(PillText current)
    {
        var label = string.IsNullOrEmpty(current.Unit) ? current.Amount : $"{current.Amount} {current.Unit}";
        var screen = GetDC(0);
        var memory = CreateCompatibleDC(screen);
        var surface = CreateCompatibleBitmap(screen, width, Height);
        var previous = SelectObject(memory, surface);

        var background = CreateSolidBrush(Rgb(238, 240, 243));
        var border = CreatePen(0, 1, Rgb(206, 211, 218));
        var oldBrush = SelectObject(memory, background);
        var oldPen = SelectObject(memory, border);
        RoundRect(memory, 0, 0, width, Height, Radius * 2, Radius * 2);
        SelectObject(memory, oldBrush);
        SelectObject(memory, oldPen);
        DeleteObject(background);
        DeleteObject(border);

        DrawIcon(memory);
        DrawLabel(memory, current);
        if (current.Busy) DrawBusy(memory);
        if (current.Error) DrawWarning(memory);

        var size = new Point(width, Height);
        var source = new Point();
        var blend = new Blend { Opacity = 255 };
        if (!UpdateLayeredWindow(hwnd, screen, IntPtr.Zero, ref size, memory, ref source, 0, ref blend, UlwAlpha))
            App.Log("pill: UpdateLayeredWindow failed " + Marshal.GetLastWin32Error());
        else if (!paintedOnce)
        {
            paintedOnce = true;
            App.Log($"pill: painted {width}x{Height} label \"{label}\"");
        }

        SelectObject(memory, previous);
        DeleteObject(surface);
        DeleteDC(memory);
        ReleaseDC(0, screen);
    }

    private void DrawIcon(nint dc)
    {
        var brush = CreateSolidBrush(Rgb(0x60, 0x64, 0x6b));
        var pen = SelectObject(dc, GetStockObject(8 /* NULL_PEN */));
        var strip = CreateSolidBrush(Rgb(238, 240, 243));
        var old = SelectObject(dc, brush);
        RoundRect(dc, 13, 11, 31, 23, 4, 4);
        SelectObject(dc, strip);
        RoundRect(dc, 14, 14, 30, 16, 2, 2);
        SelectObject(dc, old);
        DeleteObject(brush);
        DeleteObject(strip);
        SelectObject(dc, pen);
    }

    private void DrawLabel(nint dc, PillText current)
    {
        var label = string.IsNullOrEmpty(current.Unit) ? current.Amount : $"{current.Amount} {current.Unit}";
        var oldFont = SelectObject(dc, font);
        SetBkMode(dc, 1 /* TRANSPARENT */);
        SetTextColor(dc, current.Low ? Rgb(0xd6, 0x39, 0x8e) : Rgb(0x1b, 0x1c, 0x1f));
        var rect = new Rect { Left = 37, Top = 0, Right = width - 22, Bottom = Height };
        DrawTextW(dc, label, -1, ref rect, 0x0004 /* VCenter */ | 0x0010 /* SingleLine */ | 0x0020 /* Left */ | 0x0800 /* EndEllipsis */);
        SelectObject(dc, oldFont);
    }

    private void DrawBusy(nint dc)
    {
        // A small ring in the corner; the pill itself cannot animate without timer churn.
        var pen = CreatePen(0, 2, Rgb(0x60, 0x64, 0x6b));
        var oldPen = SelectObject(dc, pen);
        var oldBrush = SelectObject(dc, GetStockObject(5 /* NULL_BRUSH */));
        Ellipse(dc, width - 21, 12, width - 13, 20);
        SelectObject(dc, oldPen);
        SelectObject(dc, oldBrush);
        DeleteObject(pen);
    }

    private void DrawWarning(nint dc)
    {
        var brush = CreateSolidBrush(Rgb(0xc0, 0x74, 0x00));
        var bar = new Rect { Left = width - 16, Top = 12, Right = width - 14, Bottom = 17 };
        FillRect(dc, ref bar, brush);
        bar = new Rect { Left = width - 16, Top = 19, Right = width - 14, Bottom = 23 };
        FillRect(dc, ref bar, brush);
        DeleteObject(brush);
    }

    private void Clamp(ref Rect rect)
    {
        var info = new MonitorInfo { Size = Marshal.SizeOf<MonitorInfo>() };
        GetMonitorInfo(MonitorFromRect(ref rect, 2 /* nearest */), ref info);
        var w = rect.Right - rect.Left;
        var h = rect.Bottom - rect.Top;
        var x = Math.Clamp(rect.Left, info.Work.Left, Math.Max(info.Work.Left, info.Work.Right - w));
        var y = Math.Clamp(rect.Top, info.Work.Top, Math.Max(info.Work.Top, info.Work.Bottom - h));
        SetWindowPos(hwnd, 0, x, y, w, h, SwpNoActivate | SwpNoZOrder);
        rect = new Rect { Left = x, Top = y, Right = x + w, Bottom = y + h };
    }

    /// <summary>Moves the pill and sizes it for the given text.</summary>
    public void PlaceAt(int x, int y, int w)
    {
        targetX = x;
        targetY = y;
        _ = w;
        Apply();
    }

    public void Dispose()
    {
        if (threadId != 0) PostThreadMessage(threadId, 0x0012 /* WM_QUIT */, 0, 0);
    }

    private static int Rgb(int r, int g, int b) => r | (g << 8) | (b << 16);

    private struct Point { public int X, Y; public Point(int x, int y) { X = x; Y = y; } }
    internal struct Rect { public int Left, Top, Right, Bottom; }
    private struct Blend { public byte Opacity, BlendFlags, AlphaFormat, Unused; }
    internal struct MonitorInfo { public int Size; public Rect Monitor; public Rect Work; public uint Flags; }
    private struct Msg { public nint hwnd; public uint message; public nint wParam, lParam; public uint time; public Point pt; }

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    private struct WndClass
    {
        public uint style;
        public nint lpfnWndProc;
        public int cbClsExtra;
        public int cbWndExtra;
        public nint hInstance;
        public nint hIcon;
        public nint hCursor;
        public nint hbrBackground;
        public string? lpszMenuName;
        public string? lpszClassName;
    }

    private delegate nint WndProc(nint hwnd, uint message, nint wParam, nint lParam);

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode)] private static extern uint GetCurrentThreadId();
    [DllImport("user32.dll")] private static extern bool PostThreadMessage(uint id, uint message, nint wParam, nint lParam);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] private static extern int GetMessageW(out Msg message, nint hwnd, uint min, uint max);
    [DllImport("user32.dll")] private static extern bool TranslateMessage(ref Msg message);
    [DllImport("user32.dll")] private static extern nint DispatchMessageW(ref Msg message);
    [DllImport("user32.dll")] private static extern nint DefWindowProcW(nint hwnd, uint message, nint wParam, nint lParam);
    [DllImport("user32.dll", CharSet = CharSet.Unicode, EntryPoint = "RegisterClassW", SetLastError = true)] private static extern ushort RegisterClassW(ref WndClass wc);
    [DllImport("user32.dll", CharSet = CharSet.Unicode, EntryPoint = "CreateWindowExW", SetLastError = true)]
    private static extern nint CreateWindowEx(int exStyle, string className, string title, int style, int x, int y,
        int width, int height, nint parent, nint menu, nint instance, nint param);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, EntryPoint = "GetModuleHandleW")] private static extern nint GetModuleHandle(string? name);
    [DllImport("user32.dll", EntryPoint = "LoadCursorW")] private static extern nint LoadCursor(nint instance, int name);
    [DllImport("user32.dll")] private static extern bool GetWindowRect(nint hwnd, out Rect rect);
    [DllImport("user32.dll")] private static extern bool IsWindowVisible(nint hwnd);
    [DllImport("user32.dll")] private static extern nint SetTimer(nint hwnd, nint id, uint elapse, nint callback);
    [DllImport("user32.dll")] private static extern bool SetWindowPos(nint hwnd, nint after, int x, int y, int cx, int cy, uint flags);
    [DllImport("user32.dll")] private static extern nint MonitorFromRect(ref Rect rect, uint flags);
    [DllImport("user32.dll", CharSet = CharSet.Unicode, EntryPoint = "GetMonitorInfoW")] private static extern bool GetMonitorInfo(nint monitor, ref MonitorInfo info);
    [DllImport("user32.dll")] private static extern nint GetDC(nint hwnd);
    [DllImport("user32.dll")] private static extern int ReleaseDC(nint hwnd, nint dc);
    [DllImport("gdi32.dll")] private static extern nint CreateCompatibleDC(nint dc);
    [DllImport("gdi32.dll")] private static extern int DeleteDC(nint dc);
    [DllImport("gdi32.dll")] private static extern nint CreateCompatibleBitmap(nint dc, int w, int h);
    [DllImport("gdi32.dll")] private static extern nint SelectObject(nint dc, nint obj);
    [DllImport("gdi32.dll")] private static extern bool DeleteObject(nint obj);
    [DllImport("gdi32.dll")] private static extern nint CreateSolidBrush(int color);
    [DllImport("gdi32.dll")] private static extern nint CreatePen(int style, int width, int color);
    [DllImport("gdi32.dll")] private static extern int FillRect(nint dc, ref Rect rect, nint brush);
    [DllImport("gdi32.dll")] private static extern bool RoundRect(nint dc, int l, int t, int r, int b, int w, int h);
    [DllImport("gdi32.dll")] private static extern bool Ellipse(nint dc, int l, int t, int r, int b);
    [DllImport("gdi32.dll")] private static extern nint GetStockObject(int index);
    [DllImport("gdi32.dll", CharSet = CharSet.Unicode, EntryPoint = "CreateFontW")]
    private static extern nint CreateFontW(int height, int width, int escapement, int orientation, int weight,
        uint italic, uint underline, uint strike, uint charset, uint outPrecision, uint clipPrecision,
        uint quality, uint pitch, string face);
    [DllImport("gdi32.dll")] private static extern int SetBkMode(nint dc, int mode);
    [DllImport("gdi32.dll")] private static extern int SetTextColor(nint dc, int color);
    [DllImport("user32.dll", CharSet = CharSet.Unicode, EntryPoint = "DrawTextW")]
    private static extern int DrawTextW(nint dc, string text, int length, ref Rect rect, uint format);
    [DllImport("user32.dll")]
    private static extern bool UpdateLayeredWindow(nint hwnd, nint screen, IntPtr screenPos, ref Point size,
        nint memory, ref Point source, int colorKey, ref Blend blend, int flags);
}
