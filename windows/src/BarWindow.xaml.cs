using System.Runtime.InteropServices;
using Microsoft.UI;
using Microsoft.UI.Dispatching;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Composition.SystemBackdrops;
using WinRT.Interop;

namespace ApiBalancePet;

/// <summary>
/// A small always-on-top pill that rests just above the notification area. Click for the
/// details flyout, drag to move (position remembered), right-click for the menu.
/// </summary>
public sealed partial class BarWindow : Window
{
    private const int WmNcHitTest = 0x0084;
    private const int HtTransparent = -1;
    private const int WmSysCommand = 0x0112;
    private const int ScMinimize = 0xF020;
    private const int GwlStyle = -16;
    private const long WsPopup = unchecked((long)0x80000000);
    private const long WsCaption = 0x00C00000;
    private const long WsThickFrame = 0x00040000;
    private const long WsMinimizeBox = 0x00020000;
    private const long WsMaximizeBox = 0x00010000;
    private const long WsSysMenu = 0x00080000;
    private const int GwlExStyle = -20;
    private const long WsExToolWindow = 0x00000080;
    private const int DwmUseImmersiveDarkMode = 20;

    private readonly AppModel model;
    private readonly Action openSettings;
    private readonly nint hwnd;
    private static readonly nint Topmost = -1;
    private readonly SubclassProc subclass;
    private MenuFlyout menu = null!;
    private readonly Flyout detailsFlyout = null!;
    private BalancePanelPage DetailsPage { get; set; } = null!;
    private int workingRight;
    private int workingBottom;

    public BarWindow(AppModel model, Action openSettings)
    {
        App.Log("bar: before InitializeComponent");
        InitializeComponent();
        App.Log("bar: after InitializeComponent");
        this.model = model;
        this.openSettings = openSettings;
        Title = "APIBalancePet 余额条";
        ExtendsContentIntoTitleBar = true;
        AppWindow.IsShownInSwitchers = false;
        hwnd = WindowNative.GetWindowHandle(this);
        App.Log("bar: hwnd ok");
        ConfigureNativeWindow();
        App.Log("bar: native style ok");
        MakeWindowTransparent();
        subclass = Subclass;
        SetWindowSubclass(hwnd, subclass, 1, 0);
        var work = PrimaryWorkArea();
        workingRight = work.Right;
        workingBottom = work.Bottom;
        App.Log($"bar: work area ok {work.Left},{work.Top},{work.Right},{work.Bottom}");

        DetailsPage = (BalancePanelPage)Root.Resources["DetailsPageResource"];
        App.Log("bar: details page loaded");
        DetailsPage.Configure(model, openSettings, showHeader: false);
        App.Log("bar: details configured");
        detailsFlyout = new Flyout
        {
            Content = DetailsPage,
            Placement = FlyoutPlacementMode.Top,
        };

        BuildMenu();
        model.PropertyChanged += (_, _) => dispatcher.TryEnqueue(UpdatePill);
        model.AccountsChanged += (_, _) => dispatcher.TryEnqueue(UpdatePill);
        Closed += (_, _) =>
        {
            RemoveWindowSubclass(hwnd, subclass, 1);
            var position = Position();
            model.SaveBarPosition(position.X, position.Y);
        };
        App.Log("bar: before first UpdatePill");
        UpdatePill();
        App.Log("bar: before RestorePosition");
        RestorePosition();
        App.Log("bar: restored");
        Activated += (_, _) => SafeFitSize();
    }

    /// Re-measuring is cosmetic; a failure here must never take the bar down.
    private void SafeFitSize()
    {
        try { FitSize(); }
        catch (Exception error) { App.Log("FitSize: " + error); }
    }

    private static DispatcherQueue dispatcher => DispatcherQueue.GetForCurrentThread();

    private void ConfigureNativeWindow()
    {
        // Tool window (popup + tool window): no taskbar entry, no Alt+Tab. Border and caption
        // stay: dropping WS_POPUP alone leaves a normal resizable frame with title bar buttons.
        var style = GetWindowLongPtr(hwnd, GwlStyle).ToInt64();
        var exStyle = GetWindowLongPtr(hwnd, GwlExStyle).ToInt64();
        style &= ~(WsCaption | WsThickFrame | WsMinimizeBox | WsMaximizeBox | WsSysMenu);
        SetWindowLongPtr(hwnd, GwlStyle, (nint)(style | WsPopup));
        SetWindowLongPtr(hwnd, GwlExStyle, (nint)(exStyle | WsExToolWindow));
        SetWindowPos(hwnd, Topmost, 0, 0, 0, 0,
            0x0001 | 0x0002 | 0x0004 | 0x0020 | 0x0040 | 0x0080
            /* NOSIZE | NOMOVE | NOZORDER | FRAMECHANGED | SHOWWINDOW | NOACTIVATE */);
        var color = DwmColor();
        if (color >= 0)
            DwmSetWindowAttribute(hwnd, DwmUseImmersiveDarkMode, ref color, sizeof(int));
    }

    /// The window itself must not paint: WinUI's backdrop is white and shows as a rectangle
    /// around the rounded pill. A transparent brush on the window is what removes it.
    private void MakeWindowTransparent()
    {
        try
        {
            SystemBackdrop = new TransparentBackdrop();
            App.Log("bar: transparent backdrop set");
        }
        catch (Exception error)
        {
            App.Log("bar: transparent backdrop failed: " + error.Message);
        }
    }

    // MARK: Content

    private void UpdatePill()
    {
        var state = model.MenuBarState;
        if (state?.Snapshot is { } snapshot)
        {
            AmountText.Text = snapshot.Unlimited ? "不限额" : ApiBalancePet.AmountText.Format(snapshot.Amount);
            UnitText.Text = snapshot.Unlimited ? "" : snapshot.Unit;
        }
        else
        {
            AmountText.Text = "—";
            UnitText.Text = "";
        }
        var low = state?.Snapshot is { Unlimited: false } s && s.Amount < state.Account.Threshold;
        var primary = Application.Current.Resources.TryGetValue("TextFillColorPrimaryBrush", out var brush) && brush is Brush found
            ? found
            : new SolidColorBrush(Colors.White);
        AmountText.Foreground = low ? new SolidColorBrush(Colors.HotPink) : primary;
        WarningGlyph.Visibility = state is { HasError: true } ? Visibility.Visible : Visibility.Collapsed;
        Busy.IsActive = state?.IsLoading == true;
        Busy.Visibility = state?.IsLoading == true ? Visibility.Visible : Visibility.Collapsed;
        ToolTipService.SetToolTip(Pill, state is null
            ? "尚未配置连接"
            : state.HasError ? $"{state.Account.Name}：{state.Error}" : $"{state.Account.Name} · {state.Secondary}");
        FitSize();
    }

    /// Shrinks the window to the pill. Until the window has been shown once the layout still
    /// reports the default window size, so the caller retries after the first activation.
    private void FitSize()
    {
        Pill.Measure(new Windows.Foundation.Size(double.PositiveInfinity, double.PositiveInfinity));
        var width = (int)Math.Ceiling(Math.Max(96, Pill.DesiredSize.Width));
        var height = (int)Math.Ceiling(Math.Max(30, Pill.DesiredSize.Height));
        GetWindowRect(hwnd, out var rect);
        if (rect.Right - rect.Left == width && rect.Bottom - rect.Top == height) return;
        MoveWindow(hwnd, rect.Left, rect.Top, width, height, true);
    }

    // MARK: Position

    private struct NativePoint { public int X, Y; }
    private struct NativeRect { public int Left, Top, Right, Bottom; }
    private struct MonitorInfo { public int Size; public NativeRect Monitor; public NativeRect Work; public uint Flags; }

    private (int X, int Y) Position()
    {
        GetWindowRect(hwnd, out var rect);
        return (rect.Left, rect.Top);
    }

    private static NativeRect PrimaryWorkArea()
    {
        var info = new MonitorInfo { Size = Marshal.SizeOf<MonitorInfo>() };
        GetMonitorInfo(MonitorFromPoint(default, 1 /* primary */), ref info);
        return info.Work;
    }

    private void RestorePosition()
    {
        FitSize();
        GetWindowRect(hwnd, out var rect);
        var width = rect.Right - rect.Left;
        var height = rect.Bottom - rect.Top;
        var saved = model.Settings.Bar;
        int x, y;
        if (saved is null)
        {
            x = workingRight - width - 16;
            y = workingBottom - height - 8;
        }
        else
        {
            // The saved point may come from another monitor layout or resolution. Keep it only
            // if it is on a screen; otherwise pull the bar back into the nearest work area.
            x = (int)Math.Clamp(Math.Round(saved.X), -32000, 32000);
            y = (int)Math.Clamp(Math.Round(saved.Y), -32000, 32000);
            var work = WorkAreaNear(x, y);
            x = Math.Clamp(x, work.Left, Math.Max(work.Left, work.Right - width));
            y = Math.Clamp(y, work.Top, Math.Max(work.Top, work.Bottom - height));
        }
        MoveWindow(hwnd, x, y, width, height, true);
        GetWindowRect(hwnd, out rect);
        App.Log($"bar: placed at {rect.Left},{rect.Top} size {width}x{height}; saved={(saved is null ? "none" : $"{saved.X},{saved.Y}")}");
    }

    private static NativeRect WorkAreaNear(int x, int y)
    {
        var info = new MonitorInfo { Size = Marshal.SizeOf<MonitorInfo>() };
        var monitor = MonitorFromPoint(new NativePoint { X = x, Y = y }, 2 /* nearest */);
        if (monitor != 0 && GetMonitorInfo(monitor, ref info) && info.Work.Right > info.Work.Left && info.Work.Bottom > info.Work.Top)
            return info.Work;
        return PrimaryWorkArea();
    }

    // MARK: Interaction

    private bool dragging;
    private bool pressed;
    private NativePoint pressCursor;
    private int pressX, pressY;

    private void Pill_Tapped(object sender, TappedRoutedEventArgs e)
    {
        if (dragging) return;
        if (detailsFlyout.IsOpen)
        {
            detailsFlyout.Hide();
            return;
        }
        model.RefreshAll();
        detailsFlyout.ShowAt(Pill);
    }

    private void Pill_RightTapped(object sender, RightTappedRoutedEventArgs e)
    {
        if (dragging) return;
        menu.ShowAt(Pill);
    }

    private void Pill_PointerPressed(object sender, PointerRoutedEventArgs e)
    {
        pressed = true;
        dragging = false;
        GetCursorPos(out pressCursor);
        (pressX, pressY) = Position();
    }

    private void Pill_PointerMoved(object sender, PointerRoutedEventArgs e)
    {
        if (!pressed) return;
        GetCursorPos(out var cursor);
        var dx = cursor.X - pressCursor.X;
        var dy = cursor.Y - pressCursor.Y;
        if (!dragging && Math.Abs(dx) + Math.Abs(dy) < 4) return;
        dragging = true;
        GetWindowRect(hwnd, out var rect);
        MoveWindow(hwnd, pressX + dx, pressY + dy, rect.Right - rect.Left, rect.Bottom - rect.Top, true);
    }

    private void Pill_PointerReleased(object sender, PointerRoutedEventArgs e)
    {
        if (!pressed) return;
        pressed = false;
        if (!dragging) return;
        dragging = false;
        ClampToWorkArea();
        var position = Position();
        model.SaveBarPosition(position.X, position.Y);
    }

    private void ClampToWorkArea()
    {
        GetCursorPos(out var cursor);
        var info = new MonitorInfo { Size = Marshal.SizeOf<MonitorInfo>() };
        GetMonitorInfo(MonitorFromPoint(cursor, 2 /* nearest */), ref info);
        var work = info.Work;
        GetWindowRect(hwnd, out var rect);
        var width = rect.Right - rect.Left;
        var height = rect.Bottom - rect.Top;
        var x = Math.Clamp(rect.Left, work.Left, Math.Max(work.Left, work.Right - width));
        var y = Math.Clamp(rect.Top, work.Top, Math.Max(work.Top, work.Bottom - height));
        MoveWindow(hwnd, x, y, width, height, true);
    }

    private void BuildMenu()
    {
        menu = new MenuFlyout();
        var refresh = new MenuFlyoutItem { Text = "立即刷新" };
        refresh.Click += (_, _) => model.RefreshAll();
        var settings = new MenuFlyoutItem { Text = "设置…" };
        settings.Click += (_, _) => openSettings();
        var quit = new MenuFlyoutItem { Text = "退出" };
        quit.Click += (_, _) => ((App)Application.Current).Quit();
        menu.Items.Add(refresh);
        menu.Items.Add(settings);
        menu.Items.Add(new MenuFlyoutSeparator());
        menu.Items.Add(quit);
    }

    // MARK: Window plumbing

    private nint Subclass(nint hwnd, uint message, nint wParam, nint lParam, nint id, nint data)
    {
        switch (message)
        {
            case WmNcHitTest when !dragging:
                // Rounded corners and transparent margins let clicks reach what is below.
                var hit = DefSubclassProc(hwnd, message, wParam, lParam);
                if (hit != 1 /* HTCLIENT */) return hit;
                GetWindowRect(hwnd, out var rect);
                var x = (short)(lParam.ToInt64() & 0xFFFF);
                var y = (short)((lParam.ToInt64() >> 16) & 0xFFFF);
                var left = x - rect.Left;
                var top = y - rect.Top;
                var width = rect.Right - rect.Left;
                var height = rect.Bottom - rect.Top;
                return IsInsidePill(left, top, width, height) ? hit : HtTransparent;
            case WmSysCommand when (wParam & 0xFFF0) == ScMinimize:
                return 0;
        }
        return DefSubclassProc(hwnd, message, wParam, lParam);
    }

    private bool IsInsidePill(int x, int y, int width, int height)
    {
        // The pill spans the full window height with rounded corners of radius 18 (device pixels ≈ points at 100 %).
        const double radius = 18;
        if (x < 1 || y < 1 || x >= width - 1 || y >= height - 1) return false;
        double cx = x < radius ? radius : x > width - radius ? width - radius : x;
        double cy = y < radius ? radius : y > height - radius ? height - radius : y;
        return (x - cx) * (x - cx) + (y - cy) * (y - cy) <= (radius - 1) * (radius - 1);
    }

    private delegate nint SubclassProc(nint hwnd, uint message, nint wParam, nint lParam, nint id, nint data);

    [DllImport("comctl32.dll")]
    private static extern bool SetWindowSubclass(nint hwnd, SubclassProc proc, nint id, nint data);

    [DllImport("comctl32.dll")]
    private static extern bool RemoveWindowSubclass(nint hwnd, SubclassProc proc, nint id);

    [DllImport("comctl32.dll")]
    private static extern nint DefSubclassProc(nint hwnd, uint message, nint wParam, nint lParam);

    [DllImport("user32.dll")]
    private static extern bool GetCursorPos(out NativePoint point);

    [DllImport("user32.dll")]
    private static extern bool GetWindowRect(nint hwnd, out NativeRect rect);

    [DllImport("user32.dll")]
    private static extern bool MoveWindow(nint hwnd, int x, int y, int width, int height, bool repaint);

    [DllImport("user32.dll")]
    private static extern nint MonitorFromPoint(NativePoint point, uint flags);

    [DllImport("user32.dll")]
    private static extern bool GetMonitorInfo(nint monitor, ref MonitorInfo info);

    [DllImport("user32.dll", EntryPoint = "GetWindowLongPtrW")]
    private static extern nint GetWindowLongPtr(nint hwnd, int index);

    [DllImport("user32.dll", EntryPoint = "SetWindowLongPtrW")]
    private static extern nint SetWindowLongPtr(nint hwnd, int index, nint value);

    private static int DwmColor()
    {
        try
        {
            using var key = Microsoft.Win32.Registry.CurrentUser.OpenSubKey(@"Software\Microsoft\Windows\CurrentVersion\Themes\Personalize");
            return key?.GetValue("AppsUseLightTheme") is int light && light == 0 ? 1 : 0;
        }
        catch
        {
            return -1;
        }
    }

    [DllImport("dwmapi.dll")]
    private static extern int DwmSetWindowAttribute(nint hwnd, int attribute, ref int value, int size);

    [DllImport("user32.dll")]
    private static extern bool SetWindowPos(nint hwnd, nint insertAfter, int x, int y, int cx, int cy, uint flags);
}
