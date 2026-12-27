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
    private const int UlwAlpha = 0x02;
    private const uint SwpNoSize = 0x0001;
    private const uint SwpNoMove = 0x0002;
    private const uint SwpNoActivate = 0x0010;
    private const uint SwpNoZOrder = 0x0004;
    private const uint WmTaskbarCreated = 0x0C03; // registered by Explorer at runtime, same value every session
    private const uint WmMouseMove = 0x0200;
    private const uint WmLButtonDown = 0x0201;
    private const uint WmLButtonUp = 0x0202;
    private const uint WmRButtonUp = 0x0205;
    private const uint WmCaptureChanged = 0x0215;
    private const uint WmWtsSessionChange = 0x02B1;
    private const uint WmSettingChange = 0x001A;
    private const uint WmDisplayChange = 0x007E;
    private const uint WmTimer = 0x0113;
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
    private bool paintedOnce;
    private bool shown;
    private bool exiting;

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

    /// <summary>
    /// Raised on the window thread when the desktop could have replaced the pill's pixels without telling
    /// it (Explorer restarting, a UAC secure desktop, session unlock, display settings). On any of these
    /// the pixel surface handed to DWM earlier is no longer attached to what is on screen, and only the
    /// owner can decide where the pill should be now.
    /// </summary>
    public event Action? SurfaceChanged;

    /// <summary>The pill's own window, for Win32 popup menus that take an owner window.</summary>
    public nint Handle
    {
        get
        {
            if (!ready.Wait(5000)) return 0;
            return hwnd;
        }
    }

    public void Render(PillText next)
    {
        lock (gate) text = next;
        Apply();
    }

    /// <summary>Target top-left corner, applied by the window thread on its next drained item.</summary>
    private volatile int targetX = int.MinValue;
    private volatile int targetY = int.MinValue;
    private bool placed;
    /// <summary>Width the pill would like right now; 0 means keep the current one.</summary>
    private volatile int slideWidth;

    /// <summary>Target position, applied by the window thread on its next drained item.</summary>
    private readonly ConcurrentQueue<Action> work = new();

    /// <summary>
    /// Queues drawing work on the window thread. Windows drops threaded messages posted before
    /// that thread has created its message queue, so a queue drained by a 15 ms timer is used.
    /// </summary>
    private void Apply()
    {
        if (threadId == 0 || exiting) return;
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
        // Created hidden: the first frame is drawn into the bitmap first, and only then is the window shown.
        hwnd = CreateWindowEx(WsExLayered | WsExToolWindow | WsExTopmost, "APIBalancePetPill", "APIBalancePet",
            WsPopup, 0, 0, width, Height, 0, 0, instance, 0);
        App.Log($"pill: window created hwnd={hwnd} error={Marshal.GetLastWin32Error()}");
        font = CreateFontW(-13, 0, 0, 0, 600, 0, 0, 0, 1, 0, 0, 5, 0, "Segoe UI");
        App.Log($"pill: font={font}");
        ready.Set();
        SetTimer(hwnd, 1, 15, 0);
        while (GetMessageW(out var message, 0, 0, 0) > 0)
        {
            if (message.message == WmTimer)
            {
                while (work.TryDequeue(out var action)) action();
                DrainLayout();
                continue;
            }
            TranslateMessage(ref message);
            DispatchMessageW(ref message);
        }
    }

    /// <summary>
    /// Paints the pill and only then shows it (or shows the new pixels) on screen. UpdateLayeredWindow with a
    /// position both sets the window's place and replaces its whole surface in one step, so there is never a
    /// visible window with nothing drawn in it.
    /// </summary>
    private void Present(int x, int y)
    {
        if (placed && GetWindowRect(hwnd, out var rect) && rect.Left == x && rect.Top == y && rect.Right - rect.Left == width) return;
        var screen = GetDC(0);
        var memory = CreateCompatibleDC(screen);
        var surface = CreateSurface(memory, width, Height);
        var previous = SelectObject(memory, surface);
        PaintInto(memory);
        var size = new Point(width, Height);
        var source = new Point();
        var destination = new Point(x, y);
        var blend = new Blend { Opacity = 255 };
        // Pass the destination point rather than IntPtr.Zero: zero would make the window jump to the top-left.
        var ok = UpdateLayeredWindow(hwnd, screen, ref destination, ref size, memory, ref source, 0, ref blend, UlwAlpha);
        if (!ok) App.Log("pill: UpdateLayeredWindow failed " + Marshal.GetLastWin32Error() + " at " + x + "," + y);
        SelectObject(memory, previous);
        DeleteObject(surface);
        DeleteDC(memory);
        ReleaseDC(0, screen);
        if (!ok) return;
        if (!shown)
        {
            // ShowWindow with SW_SHOWNOACTIVATE alone did not make the pill appear on a desktop that Explorer
            // had already drawn (the window reported visible=True, stayed first in z-order, accepted clicks,
            // yet nothing was painted until something forced the desktop to composite it again). The reliable
            // sequence is: show, then toggle topmost so the window is re-inserted at the top of the z-order,
            // which makes the desktop redraw it. Both steps are skipped if already topmost at the top.
            ShowWindow(hwnd, 5 /* SW_SHOWNOACTIVATE */);
            SetWindowPos(hwnd, -1 /* HWND_TOPMOST */, 0, 0, 0, 0,
                0x0001 | 0x0002 | 0x0004 | 0x0010 | 0x0040 /* NOSIZE | NOMOVE | NOZORDER | NOACTIVATE | SHOWWINDOW */);
            // NOTOPMOST then TOPMOST moves the window to the very top of the topmost band above any other
            // topmost window (shell, overlays). Note NOZORDER here: it must not be set, or nothing moves.
            SetWindowPos(hwnd, -2 /* HWND_NOTOPMOST */, 0, 0, 0, 0, 0x0001 | 0x0002 | 0x0010);
            SetWindowPos(hwnd, -1 /* HWND_TOPMOST */, 0, 0, 0, 0, 0x0001 | 0x0002 | 0x0010);
            shown = true;
            // EXPERIMENT: after the window is shown, try the DIB again and a plain CompatibleBitmap surface.
            PresentAgain(x, y);
            App.Log($"pill: shown visible={IsWindowVisible(hwnd)} at {x},{y}");
            DumpTopmost("first show");
        }
        placed = true;
        if (!paintedOnce)
        {
            paintedOnce = true;
            App.Log($"pill: painted {width}x{Height} at {x},{y}");
        }
    }

    /// <summary>
    /// EXPERIMENT: after the window is shown, present (1) our own DIB through the normal path and (2) an
    /// independently built 32-bit premultiplied capsule DIB, exactly like the external probe that displayed
    /// blue/orange correctly. If (2) shows but (1) does not, the difference lies in our surface; if neither
    /// shows, calling update in-app right after show is the issue.
    /// </summary>
    private void PresentAgain(int x, int y)
    {
        var screen = GetDC(0);
        var memory = CreateCompatibleDC(screen);
        var surface = CreateSurface(memory, width, Height);
        var previous = SelectObject(memory, surface);
        PaintInto(memory);
        var size = new Point(width, Height);
        var source = new Point();
        var destination = new Point(x, y);
        var blend = new Blend { Opacity = 255 };
        var ok = UpdateLayeredWindow(hwnd, screen, ref destination, ref size, memory, ref source, 0, ref blend, UlwAlpha);
        App.Log($"pill: own DIB ok={ok} err={Marshal.GetLastWin32Error()}");
        // independent capsule via raw bits
        var pixels = new byte[width * Height * 4];
        for (var py = 0; py < Height; py++)
        {
            var cy = py + 0.5 < Radius ? Radius : py + 0.5 > Height - Radius ? Height - Radius : py + 0.5;
            for (var px = 0; px < width; px++)
            {
                var cx = px + 0.5 < Radius ? Radius : px + 0.5 > width - Radius ? width - Radius : px + 0.5;
                var dx = px + 0.5 - cx; var dy = py + 0.5 - cy;
                if (dx * dx + dy * dy <= (double)Radius * Radius)
                {
                    var i = (py * width + px) * 4;
                    pixels[i] = 255; pixels[i + 1] = 128; pixels[i + 2] = 0; pixels[i + 3] = 255; // orange-blue capsule
                }
            }
        }
        var capsule = CreateSurface(memory, width, Height);
        if (surfaceBits != 0) Marshal.Copy(pixels, 0, surfaceBits, pixels.Length);
        SelectObject(memory, capsule);
        var ok2 = UpdateLayeredWindow(hwnd, screen, ref destination, ref size, memory, ref source, 0, ref blend, UlwAlpha);
        App.Log($"pill: capsule DIB ok={ok2} err={Marshal.GetLastWin32Error()}");
        SelectObject(memory, previous);
        DeleteObject(capsule);
        DeleteObject(surface);
        DeleteDC(memory);
        ReleaseDC(0, screen);
    }

    /// Pointer to the DIB's pixels, kept only so the alpha probe can read a few bytes back.
    private nint surfaceBits;

    /// <summary>
    /// A top-down 32-bit DIB section, which is what UpdateLayeredWindow takes for per-pixel alpha. It is
    /// zeroed, so everything the rounded rectangle does not touch stays fully transparent (alpha 0). GDI text
    /// and shapes leave alpha at 0, so the region inside the rounded outline is filled with alpha 255
    /// afterwards; it is the exact same outline, so the corners outside it keep their alpha 0.
    /// </summary>
    private nint CreateSurface(nint memory, int w, int h)
    {
        var header = new BitmapInfoHeader
        {
            Size = Marshal.SizeOf<BitmapInfoHeader>(),
            Width = w,
            Height = -h, // top-down
            Planes = 1,
            BitCount = 32,
            Compression = 0,
        };
        var dib = CreateDIBSection(memory, ref header, 0 /* DIB_RGB_COLORS */, out surfaceBits, 0, 0);
        if (dib == 0) App.Log("pill: CreateDIBSection failed " + Marshal.GetLastWin32Error());
        return dib;
    }

    private void PaintInto(nint memory)
    {
        PillText current;
        lock (gate) current = text;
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
        // Colours are complete; mark them opaque inside the outline.
        SetOpaqueAlpha();
        if (!alphaLogged)
        {
            alphaLogged = true;
            LogAlpha();
        }
    }

    private static nint WindowProc(nint hwnd, uint message, nint wParam, nint lParam)
    {
        var pill = owner;
        if (pill is null || pill.hwnd != hwnd) return DefWindowProcW(hwnd, message, wParam, lParam);
        try
        {
            return pill.OnMessage(hwnd, message, wParam, lParam);
        }
        catch (Exception error)
        {
            App.Log("pill: " + message + " failed: " + error);
            return DefWindowProcW(hwnd, message, wParam, lParam);
        }
    }

    private nint OnMessage(nint hwnd, uint message, nint wParam, nint lParam)
    {
        switch (message)
        {
            case WmLButtonDown:
                dragging = false;
                dragFrom = default;
                GetCursorPos(out dragFrom);
                GetWindowRect(hwnd, out dragStart);
                SetCapture(hwnd);
                return 0;
            case WmMouseMove:
                return OnMouseButton(wParam, false);
            case WmCaptureChanged:
                if (dragging) FinishDrag();
                return 0;
            case WmRButtonUp:
                // The popup menu is owned by this window, so it must be the foreground window for the menu to
                // appear and to dismiss on an outside click. Only this thread may make its window foreground.
                SetForegroundWindow(hwnd);
                RightClicked?.Invoke();
                return 0;
            case WmLButtonUp:
                return OnMouseButton(wParam, true);
            case WmDisplayChange:
            case WmSettingChange:
                // Both arrive for any window; only act when the screen layout actually differs.
                CheckLayout();
                return 0;
            case WmTaskbarCreated:
                // Explorer restarted and rebuilt the taskbar: whatever was on screen for us is gone.
                if (shown) { App.Log("pill: taskbar recreated"); SurfaceChanged?.Invoke(); }
                return 0;
            case WmWtsSessionChange:
                if (wParam == 4 /* WTS_SESSION_UNLOCK */ || wParam == 7 /* WTS_CONSOLE_CONNECT */ || wParam == 8 /* WTS_CONSOLE_DISCONNECT */ || wParam == 11 /* WTS_SESSION_REMOTE_CONNECT */)
                {
                    App.Log($"pill: session change {wParam}");
                    // Same reasoning as the display events: note it now, act once the queue has drained.
                    layoutEvent = true;
                }
                return 0;
        }
        return DefWindowProcW(hwnd, message, wParam, lParam);
    }

    private bool dragging;
    private Point dragFrom;
    private Rect dragStart;

    /// <summary>
    /// Button-up and mouse-move arrive with the button state in the low word of wParam; a drag is judged from
    /// where the pointer is relative to where it went down, and the finished position is taken from the pointer
    /// delta so the result is exact even when the messages were coalesced.
    /// </summary>
    private nint OnMouseButton(nint wParam, bool released)
    {
        if (released)
        {
            // The pointer position at release is authoritative: Windows may coalesce moves, and the button
            // bit in wParam of the release message is not reliably set.
            if (GetCursorPos(out var end)) Track(end);
            if (dragging) FinishDrag();
            else Clicked?.Invoke();
            if (GetCapture() == hwnd) ReleaseCapture();
            return 0;
        }
        if ((wParam & 0x1) == 0) return 0;
        if (GetCursorPos(out var at)) Track(at);
        return 0;
    }

    /// <summary>Follows the held pointer once it has really left the spot where the press began.</summary>
    private void Track(Point at)
    {
        var dx = at.X - dragFrom.X;
        var dy = at.Y - dragFrom.Y;
        if (!dragging)
        {
            if (Math.Abs(dx) + Math.Abs(dy) < 3) return;
            dragging = true;
            App.Log("pill: drag started");
        }
        Follow(dragStart.Left + dx, dragStart.Top + dy);
    }

    /// <summary>Moves the window with the pointer, held inside the work area of the screen it is over.</summary>
    private void Follow(int x, int y)
    {
        var rect = new Rect { Left = x, Top = y, Right = x + width, Bottom = y + Height };
        var info = new MonitorInfo { Size = Marshal.SizeOf<MonitorInfo>() };
        var monitor = MonitorFromRect(ref rect, 2 /* MONITOR_DEFAULTTONEAREST */);
        if (monitor != 0 && GetMonitorInfo(monitor, ref info)) Fit(ref rect, info.Work);
        if (GetWindowRect(hwnd, out var current) && current.Left == rect.Left && current.Top == rect.Top) return;
        SetWindowPos(hwnd, 0, rect.Left, rect.Top, 0, 0, SwpNoActivate | SwpNoZOrder | SwpNoSize);
    }

    /// <summary>A finished drag keeps the window where the pointer left it and tells the app to remember it.</summary>
    private void FinishDrag()
    {
        dragging = false;
        if (!GetWindowRect(hwnd, out var rect)) return;
        var info = new MonitorInfo { Size = Marshal.SizeOf<MonitorInfo>() };
        var monitor = MonitorFromRect(ref rect, 2 /* nearest */);
        if (monitor != 0 && GetMonitorInfo(monitor, ref info)) Fit(ref rect, info.Work);
        SetWindowPos(hwnd, 0, rect.Left, rect.Top, width, Height, SwpNoActivate | SwpNoZOrder);
        targetX = rect.Left;
        targetY = rect.Top;
        // The app handles Moved on its UI thread; calling it later keeps the popup-menu modal loop from
        // re-entering this window's message loop while the button is still captured.
        var moved = Moved;
        if (moved is not null) ThreadPool.QueueUserWorkItem(_ => moved(rect.Left, rect.Top));
    }

    /// <summary>Clamps rect into the work area, keeping its size.</summary>
    private static void Fit(ref Rect rect, Rect work)
    {
        var w = rect.Right - rect.Left;
        var h = rect.Bottom - rect.Top;
        var x = work.Right - work.Left <= w ? work.Left : Math.Clamp(rect.Left, work.Left, work.Right - w);
        var y = work.Bottom - work.Top <= h ? work.Top : Math.Clamp(rect.Top, work.Top, work.Bottom - h);
        rect = new Rect { Left = x, Top = y, Right = x + w, Bottom = y + h };
    }

    private void Place()
    {
        PillText current;
        lock (gate) current = text;
        width = Math.Clamp(current.Width, 96, 420);
        if (!placed)
        {
            if (targetX == int.MinValue || targetY == int.MinValue || width == 0) return;
            Present(targetX, targetY);
            return;
        }
        var rect = new Rect();
        GetWindowRect(hwnd, out rect);
        rect.Right = rect.Left + width;
        rect.Bottom = rect.Top + Height;
        if (slideWidth != 0)
        {
            // Only grows into the space to its right; never pulls a pill the user placed back leftwards.
            width = slideWidth;
            rect.Right = rect.Left + width;
            slideWidth = 0;
            var info = new MonitorInfo { Size = Marshal.SizeOf<MonitorInfo>() };
            var monitor = MonitorFromRect(ref rect, 2 /* nearest */);
            if (monitor != 0 && GetMonitorInfo(monitor, ref info)) Fit(ref rect, info.Work);
        }
        Present(rect.Left, rect.Top);
    }

    /// <summary>
    /// WM_DISPLAYCHANGE and WM_SETTINGCHANGE are sent to every window, so the window proc only notes them;
    /// the timer acts on the note once the message queue has drained. Acting inside the handler would move
    /// and repaint the window in the middle of the system's own desktop re-layout.
    /// </summary>
    private bool layoutEvent;

    private void CheckLayout()
    {
        if (!shown) return;
        layoutEvent = true;
    }

    private void DrainLayout()
    {
        if (!layoutEvent) return;
        layoutEvent = false;
        App.Log("pill: display settings changed");
        SurfaceChanged?.Invoke();
    }

    /// <summary>
    /// GDI fills (RoundRect, DrawText) write colour only and leave the alpha byte of a DIB as it was: zero
    /// from creation. This walks the pixels once and sets alpha to 255 for every pixel inside the pill's
    /// rounded outline (the icon and label lie inside it), leaving the corners and the outside at 0 so
    /// UpdateLayeredWindow composites them away.
    /// </summary>
    private void SetOpaqueAlpha()
    {
        if (surfaceBits == 0) return;
        var pixels = new byte[width * Height * 4];
        Marshal.Copy(surfaceBits, pixels, 0, pixels.Length);
        // One test per pixel centre against the rounded rectangle: full inside the straight bands, and
        // within Radius of the corner centre in the four corner squares.
        const int r = Radius;
        for (var y = 0; y < Height; y++)
        {
            var cy = y + 0.5 < r ? r : y + 0.5 > Height - r ? Height - r : y + 0.5;
            var dy = y + 0.5 - cy;
            for (var x = 0; x < width; x++)
            {
                var cx = x + 0.5 < r ? r : x + 0.5 > width - r ? width - r : x + 0.5;
                var dx = x + 0.5 - cx;
                if (dx * dx + dy * dy <= (double)r * r) pixels[(y * width + x) * 4 + 3] = 255;
            }
        }
        Marshal.Copy(pixels, 0, surfaceBits, pixels.Length);
    }

    private bool alphaLogged;

    /// <summary>
    /// Logs the alpha bytes of a few key pixels once, so a wrong mask shows up in crash.log even without a
    /// screenshot: the corner should be 0 (transparent), padding and centre 255 (opaque).
    /// </summary>
    private void LogAlpha()
    {
        if (surfaceBits == 0) { App.Log("pill: alpha probe no dib bits"); return; }
        // Byte 3 of each BGRA pixel is its alpha. Middle row: left padding, centre, right padding.
        var row = Height / 2 * width * 4;
        byte Read(int x) => Marshal.ReadByte(surfaceBits, row + x * 4 + 3);
        App.Log($"pill: alpha probe topLeft={(int)Marshal.ReadByte(surfaceBits, 3)} padding={Read(5)} centre={Read(width / 2)} rightPad={Read(width - 5)} topRight={(int)Marshal.ReadByte(surfaceBits, width * 4 - 1)}");
    }

    /// <summary>Diagnostic: logs the windows Windows reports at the top of the z-order after the pill is shown.</summary>
    private void DumpTopmost(string why)
    {
        var names = new List<string>();
        var first = GetWindow(0, 0 /* GW_HWNDFIRST */);
        var top = GetTopWindow(0);
        names.Add($"first={first} top={top}");
        var shown = 0;
        for (var h = first; h != 0 && shown < 6; h = GetWindow(h, 2 /* GW_HWNDNEXT */))
        {
            var name = new System.Text.StringBuilder(64);
            GetClassNameW(h, name, 64);
            var fg = GetForegroundWindow() == h ? "(fg)" : "";
            if ((GetWindowLongW(h, -20) & 8) != 0) { names.Add($"{h}:{name}{fg}"); shown++; }
        }
        App.Log($"pill: topmost after {why}: " + string.Join(" ", names));
    }

    private static int GetAnchor(nint h) => h == 0 ? 0 : 1;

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

    /// <summary>First placement for the given text, in screen pixels.</summary>
    public void PlaceAt(int x, int y, int w)
    {
        _ = w; // the width comes from the text handed to Render
        targetX = x;
        targetY = y;
        placed = false;
        Apply();
    }

    /// <summary>Re-applies a corrected placement (display or taskbar change) on the window thread.</summary>
    public void Restore(int x, int y)
    {
        if (threadId == 0 || exiting) return;
        work.Enqueue(() =>
        {
            try
            {
                targetX = x;
                targetY = y;
                placed = false;
                Place();
                // The window may have been handed to a new desktop; TopMost + visible again is harmless.
                if (shown) SetWindowPos(hwnd, -1 /* HWND_TOPMOST */, 0, 0, 0, 0, SwpNoMove | SwpNoSize | SwpNoZOrder | SwpNoActivate | 0x0040 /* SHOWWINDOW */);
            }
            catch (Exception error) { App.Log("pill: restore failed: " + error); }
        });
    }

    /// <summary>Draws the current pixels again at the same place (after the desktop reset the surface).</summary>
    public void Repaint()
    {
        if (threadId == 0 || exiting) return;
        work.Enqueue(() =>
        {
            try
            {
                placed = false;
                Place();
                if (shown) SetWindowPos(hwnd, -1 /* HWND_TOPMOST */, 0, 0, 0, 0, SwpNoMove | SwpNoSize | SwpNoZOrder | SwpNoActivate);
            }
            catch (Exception error) { App.Log("pill: repaint failed: " + error); }
        });
    }

    /// <summary>
    /// Called after Render changed the text width. A widened pill keeps its left edge and is pulled back only
    /// when it would run past the right edge of its screen; the usual case is the pill starting as "—" at the
    /// bottom-right corner and then growing to fit "24.84 USD".
    /// </summary>
    public void Slide(int w)
    {
        slideWidth = w;
        Apply();
    }

    public void Dispose()
    {
        exiting = true;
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
    [DllImport("user32.dll", EntryPoint = "GetWindowRect", SetLastError = true)] private static extern bool GetWindowRect(nint hwnd, out Rect rect);
    [DllImport("user32.dll", EntryPoint = "ShowWindow")] private static extern bool ShowWindow(nint hwnd, int command);
    [DllImport("user32.dll")] private static extern bool SetForegroundWindow(nint hwnd);
    [DllImport("user32.dll")] private static extern nint SetCapture(nint hwnd);
    [DllImport("user32.dll")] private static extern bool ReleaseCapture();
    [DllImport("user32.dll")] private static extern nint GetCapture();
    [DllImport("user32.dll")] private static extern bool GetCursorPos(out Point point);
    [DllImport("user32.dll")] private static extern int GetSystemMetrics(int index);
    [DllImport("user32.dll")] private static extern bool IsWindowVisible(nint hwnd);
    [DllImport("user32.dll")] private static extern nint GetWindow(nint hwnd, uint command);
    [DllImport("user32.dll")] private static extern nint GetTopWindow(nint hwnd);
    [DllImport("user32.dll")] private static extern nint GetForegroundWindow();
    [DllImport("user32.dll")] private static extern int GetWindowLongW(nint hwnd, int index);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] private static extern int GetClassNameW(nint hwnd, System.Text.StringBuilder name, int size);
    [DllImport("user32.dll")] private static extern nint SetTimer(nint hwnd, nint id, uint elapse, nint callback);
    [DllImport("user32.dll")] private static extern bool SetWindowPos(nint hwnd, nint after, int x, int y, int cx, int cy, uint flags);
    [DllImport("user32.dll")] private static extern nint MonitorFromRect(ref Rect rect, uint flags);
    [DllImport("user32.dll", CharSet = CharSet.Unicode, EntryPoint = "GetMonitorInfoW")] private static extern bool GetMonitorInfo(nint monitor, ref MonitorInfo info);
    [DllImport("user32.dll")] private static extern nint GetDC(nint hwnd);
    [DllImport("user32.dll")] private static extern int ReleaseDC(nint hwnd, nint dc);
    [DllImport("gdi32.dll")] private static extern nint CreateCompatibleDC(nint dc);
    [DllImport("gdi32.dll")] private static extern int DeleteDC(nint dc);
    [DllImport("gdi32.dll")] private static extern nint CreateCompatibleBitmap(nint dc, int w, int h);
    [DllImport("gdi32.dll")] private static extern nint CreateDIBSection(nint dc, ref BitmapInfoHeader header, uint usage, out IntPtr bits, nint section, uint offset);
    [DllImport("gdi32.dll")] private static extern nint SelectObject(nint dc, nint obj);
    [DllImport("gdi32.dll")] private static extern bool DeleteObject(nint obj);
    [DllImport("gdi32.dll")] private static extern nint CreateSolidBrush(int color);
    [DllImport("gdi32.dll")] private static extern nint CreatePen(int style, int width, int color);
    [DllImport("user32.dll")] private static extern int FillRect(nint dc, ref Rect rect, nint brush);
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
    [DllImport("user32.dll", EntryPoint = "UpdateLayeredWindow", SetLastError = true)]
    private static extern bool UpdateLayeredWindow(nint hwnd, nint screen, ref Point screenPos, ref Point size,
        nint memory, ref Point source, int colorKey, ref Blend blend, int flags);

    private struct BitmapInfoHeader
    {
        public int Size, Width, Height;
        public short Planes, BitCount;
        public int Compression, SizeImage, XPelsPerMeter, YPelsPerMeter, ClrUsed, ClrImportant;
    }

}
