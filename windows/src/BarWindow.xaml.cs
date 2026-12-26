using System.Runtime.InteropServices;
using Microsoft.UI;
using Microsoft.UI.Dispatching;
using Microsoft.UI.Windowing;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;
using WinRT.Interop;

namespace ApiBalancePet;

/// <summary>
/// A small always-on-top pill that rests just above the notification area. The pill itself is an
/// HTML element in a WebView2 so its rounded shape can be fully transparent; click opens the
/// details flyout, drag moves the window, right-click shows a menu.
/// </summary>
public sealed partial class BarWindow : Window
{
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
    private const int PillHeight = 34;

    private readonly AppModel model;
    private readonly Action openSettings;
    private readonly nint hwnd;
    private static readonly nint Topmost = -1;
    private MenuFlyout menu = null!;
    private readonly Flyout detailsFlyout = null!;
    private BalancePanelPage DetailsPage { get; set; } = null!;
    private PillHost? pill;
    private int workingRight;
    private int workingBottom;
    private bool placed;
    private NativeRect pressRect;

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
        ConfigureNativeWindow();
        App.Log("bar: native style ok");

        DetailsPage = (BalancePanelPage)Root.Resources["DetailsPageResource"];
        DetailsPage.Configure(model, openSettings, showHeader: false);
        detailsFlyout = new Flyout
        {
            Content = DetailsPage,
            Placement = FlyoutPlacementMode.Top,
        };

        // The WebView renders the whole window; its mouse events drive dragging and clicks.
        pill = new PillHost(PillView,
            clicked: ToggleDetails,
            pressed: () => GetWindowRect(hwnd, out pressRect),
            moved: point => DragTo(point),
            released: () => ClampToWorkArea(),
            menuRequested: ShowMenu);

        BuildMenu();
        model.PropertyChanged += (_, _) => dispatcher.TryEnqueue(UpdatePill);
        model.AccountsChanged += (_, _) => dispatcher.TryEnqueue(UpdatePill);
        Closed += (_, _) =>
        {
            var position = Position();
            model.SaveBarPosition(position.X, position.Y);
        };
        UpdatePill();
        RestorePosition();
        App.Log("bar: restored");
    }

    private static DispatcherQueue dispatcher => DispatcherQueue.GetForCurrentThread();

    private void ConfigureNativeWindow()
    {
        // Popup + tool window: no frame, no taskbar entry, no Alt+Tab.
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

        if (AppWindow.Presenter is OverlappedPresenter presenter)
        {
            presenter.SetBorderAndTitleBar(false, false);
            presenter.IsResizable = false;
            presenter.IsMaximizable = false;
            presenter.IsMinimizable = false;
            App.Log("bar: presenter configured");
        }
    }

    // MARK: Content

    private void UpdatePill()
    {
        var state = model.MenuBarState;
        string amount, unit;
        if (state?.Snapshot is { } snapshot)
        {
            amount = snapshot.Unlimited ? "不限额" : ApiBalancePet.AmountText.Format(snapshot.Amount);
            unit = snapshot.Unlimited ? "" : snapshot.Unit;
        }
        else
        {
            amount = "—";
            unit = "";
        }
        var low = state?.Snapshot is { Unlimited: false } s && s.Amount < state.Account.Threshold;
        var busy = state?.IsLoading == true;
        var tooltip = state is null
            ? "尚未配置连接"
            : state.HasError ? $"{state.Account.Name}：{state.Error}" : $"{state.Account.Name} · {state.Secondary}";
        pill?.Render(amount, unit, low, busy, tooltip);
        FitSize(amount, unit);
    }

    /// <summary>Width follows the text; digits in the page's monospaced font are about 9 px wide.</summary>
    private void FitSize(string amount, string unit)
    {
        var width = Math.Max(96, 44 + amount.Length * 9 + (unit.Length > 0 ? unit.Length * 8 + 6 : 0) + 12);
        GetWindowRect(hwnd, out var rect);
        var x = placed ? rect.Left : Math.Clamp(workingRight - width - 16, 0, Math.Max(0, workingRight - width));
        var y = placed ? rect.Top : Math.Clamp(workingBottom - PillHeight - 8, 0, Math.Max(0, workingBottom - PillHeight));
        if (rect.Right - rect.Left != width || rect.Bottom - rect.Top != PillHeight)
            MoveWindow(hwnd, x, y, width, PillHeight, true);
    }

    // MARK: Position

    private struct NativeRect { public int Left, Top, Right, Bottom; }
    private struct MonitorInfo { public int Size; public NativeRect Monitor; public NativeRect Work; public uint Flags; }
    private struct NativePoint { public int X, Y; }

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
        var work = PrimaryWorkArea();
        workingRight = work.Right;
        workingBottom = work.Bottom;
        var width = 112;
        var saved = model.Settings.Bar;
        int x, y;
        if (saved is null)
        {
            x = workingRight - width - 16;
            y = workingBottom - PillHeight - 8;
        }
        else
        {
            x = (int)Math.Clamp(Math.Round(saved.X), -32000, 32000);
            y = (int)Math.Clamp(Math.Round(saved.Y), -32000, 32000);
            var near = WorkAreaNear(x, y);
            x = Math.Clamp(x, near.Left, Math.Max(near.Left, near.Right - width));
            y = Math.Clamp(y, near.Top, Math.Max(near.Top, near.Bottom - PillHeight));
        }
        MoveWindow(hwnd, x, y, width, PillHeight, true);
        placed = true;
        GetWindowRect(hwnd, out var rect);
        App.Log($"bar: placed at {rect.Left},{rect.Top} size {width}x{PillHeight}; saved={(saved is null ? "none" : $"{saved.X},{saved.Y}")}");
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

    private void ToggleDetails()
    {
        if (detailsFlyout.IsOpen)
        {
            detailsFlyout.Hide();
            return;
        }
        model.RefreshAll();
        detailsFlyout.ShowAt(PillView);
    }

    /// <summary>Moves the window by the pointer delta reported by the page since the press.</summary>
    private void DragTo(PillHost.Point delta)
    {
        var width = pressRect.Right - pressRect.Left;
        var height = pressRect.Bottom - pressRect.Top;
        MoveWindow(hwnd, pressRect.Left + delta.X, pressRect.Top + delta.Y, width, height, true);
    }

    private void ClampToWorkArea()
    {
        GetCursorPos(out var cursor);
        var info = new MonitorInfo { Size = Marshal.SizeOf<MonitorInfo>() };
        GetMonitorInfo(MonitorFromPoint(cursor, 2 /* nearest */), ref info);
        var work = info.Work;
        if (work.Right <= work.Left || work.Bottom <= work.Top) work = PrimaryWorkArea();
        GetWindowRect(hwnd, out var rect);
        var width = rect.Right - rect.Left;
        var height = rect.Bottom - rect.Top;
        var x = Math.Clamp(rect.Left, work.Left, Math.Max(work.Left, work.Right - width));
        var y = Math.Clamp(rect.Top, work.Top, Math.Max(work.Top, work.Bottom - height));
        MoveWindow(hwnd, x, y, width, height, true);
        model.SaveBarPosition(x, y);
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
        // WebView2 content swallows right-clicks, so the host element's ContextRequested is the
        // only reliable place to show the menu.
    }

    /// <summary>Right-click menu, requested by the page (it swallows native context menus).</summary>
    private void ShowMenu() => menu.ShowAt(PillView);

    // MARK: Window plumbing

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

    [DllImport("user32.dll")]
    private static extern bool GetCursorPos(out NativePoint point);

    [DllImport("user32.dll")]
    private static extern bool GetWindowRect(nint hwnd, out NativeRect rect);

    [DllImport("user32.dll")]
    private static extern bool MoveWindow(nint hwnd, int x, int y, int width, int height, bool repaint);

    [DllImport("user32.dll")]
    private static extern nint MonitorFromPoint(NativePoint point, uint flags);

    [DllImport("user32.dll", EntryPoint = "GetMonitorInfoW")]
    private static extern bool GetMonitorInfo(nint monitor, ref MonitorInfo info);

    [DllImport("user32.dll", EntryPoint = "GetWindowLongPtrW")]
    private static extern nint GetWindowLongPtr(nint hwnd, int index);

    [DllImport("user32.dll", EntryPoint = "SetWindowLongPtrW")]
    private static extern nint SetWindowLongPtr(nint hwnd, int index, nint value);

    [DllImport("user32.dll")]
    private static extern bool SetWindowPos(nint hwnd, nint insertAfter, int x, int y, int cx, int cy, uint flags);

    [DllImport("dwmapi.dll")]
    private static extern int DwmSetWindowAttribute(nint hwnd, int attribute, ref int value, int size);
}
