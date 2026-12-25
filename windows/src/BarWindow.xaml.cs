using System.Runtime.InteropServices;
using Microsoft.UI;
using Microsoft.UI.Dispatching;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;
using Microsoft.UI.Xaml.Input;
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

    private readonly AppModel model;
    private readonly Action openSettings;
    private readonly nint hwnd;
    private static readonly nint Topmost = -1;
    private readonly SubclassProc subclass;
    private readonly MenuFlyout menu = null!;
    private readonly Flyout detailsFlyout = null!;
    private int workingRight;
    private int workingBottom;

    public BarWindow(AppModel model, Action openSettings)
    {
        InitializeComponent();
        this.model = model;
        this.openSettings = openSettings;
        Title = "APIBalancePet 余额条";
        ExtendsContentIntoTitleBar = true;
        AppWindow.IsShownInSwitchers = false;
        if (Branding.IconPath.Length > 0) AppWindow.SetIcon(Branding.IconPath);
        hwnd = WindowNative.GetWindowHandle(this);
        ConfigureNativeWindow();
        subclass = Subclass;
        SetWindowSubclass(hwnd, subclass, 1, 0);
        var work = PrimaryWorkArea();
        workingRight = work.Right;
        workingBottom = work.Bottom;

        Details.Configure(model, openSettings, showHeader: false);
        detailsFlyout = new Flyout
        {
            Content = Details,
            Placement = FlyoutPlacementMode.Top,
            FlyoutPresenterStyle = (Style)Root.Resources["DetailsPresenterStyle"],
        };
        Details.DismissRequested += (_, _) => detailsFlyout.Hide();

        BuildMenu();
        model.PropertyChanged += (_, _) => dispatcher.TryEnqueue(UpdatePill);
        model.AccountsChanged += (_, _) => dispatcher.TryEnqueue(UpdatePill);
        Closed += (_, _) =>
        {
            RemoveWindowSubclass(hwnd, subclass, 1);
            var position = Position();
            model.SaveBarPosition(position.X, position.Y);
        };
        UpdatePill();
        RestorePosition();
    }

    private static DispatcherQueue dispatcher => DispatcherQueue.GetForCurrentThread();

    private void ConfigureNativeWindow()
    {
        // Tool window: no taskbar entry or Alt+Tab, never activates on click.
        var style = GetWindowLongPtr(hwnd, GwlStyle).ToInt64();
        SetWindowLongPtr(hwnd, GwlStyle, (nint)(style | WsPopup));
        SetWindowPos(hwnd, Topmost, 0, 0, 0, 0,
            0x0001 | 0x0002 | 0x0040 /* NOSIZE | NOMOVE | SHOWWINDOW */);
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
        AmountText.Foreground = low
            ? new Microsoft.UI.Xaml.Media.SolidColorBrush(Colors.HotPink)
            : (Microsoft.UI.Xaml.Media.Brush)Application.Current.Resources["TextFillColorPrimaryBrush"];
        WarningGlyph.Visibility = state is { HasError: true } ? Visibility.Visible : Visibility.Collapsed;
        Busy.IsActive = state?.IsLoading == true;
        Busy.Visibility = state?.IsLoading == true ? Visibility.Visible : Visibility.Collapsed;
        ToolTipService.SetToolTip(Pill, state is null
            ? "尚未配置连接"
            : state.HasError ? $"{state.Account.Name}：{state.Error}" : $"{state.Account.Name} · {state.Secondary}");
        FitSize();
    }

    private void FitSize()
    {
        Pill.Measure(new Windows.Foundation.Size(double.PositiveInfinity, double.PositiveInfinity));
        var width = (int)Math.Ceiling(Math.Max(96, Pill.DesiredSize.Width));
        var height = (int)Math.Ceiling(Math.Max(30, Pill.DesiredSize.Height));
        var position = Position();
        MoveWindow(hwnd, position.X, position.Y, width, height, true);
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
        var saved = model.Settings.Bar;
        var x = saved is null ? workingRight - (rect.Right - rect.Left) - 16 : (int)saved.X;
        var y = saved is null ? workingBottom - (rect.Bottom - rect.Top) - 8 : (int)saved.Y;
        MoveWindow(hwnd, x, y, rect.Right - rect.Left, rect.Bottom - rect.Top, true);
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

    [DllImport("user32.dll")]
    private static extern bool SetWindowPos(nint hwnd, nint insertAfter, int x, int y, int cx, int cy, uint flags);
}
