using System.Text.Json;
using Microsoft.UI.Xaml.Controls;
using Microsoft.Web.WebView2.Core;

namespace ApiBalancePet;

/// <summary>
/// Hosts the bar's pill as an HTML element inside a WebView2. WinUI always paints an opaque
/// surface behind its content, which showed as a white frame around the rounded pill; the
/// WebView2 graph is composited by DWM and keeps the transparency the HTML defines.
/// Mouse events from the page are forwarded to managed code: left click, right click and drag.
/// </summary>
public sealed class PillHost
{
    private readonly WebView2 view;
    private readonly Action clicked;
    private readonly Action pressed;
    private readonly Action<Point> moved;
    private readonly Action released;
    private readonly Action? menuRequested;

    public PillHost(WebView2 view, Action clicked, Action pressed, Action<Point> moved, Action released,
                    Action? menuRequested = null)
    {
        this.view = view;
        this.clicked = clicked;
        this.pressed = pressed;
        this.moved = moved;
        this.released = released;
        this.menuRequested = menuRequested;
        view.DefaultBackgroundColor = Windows.UI.Color.FromArgb(0, 0, 0, 0);
        _ = InitializeAsync();
    }

    /// <summary>Offset of the pointer from where it went down, in screen pixels.</summary>
    public readonly record struct Point(int X, int Y);

    private async Task InitializeAsync()
    {
        try
        {
            var environment = await CoreWebView2Environment.CreateWithOptionsAsync(null, null, null);
            await view.EnsureCoreWebView2Async(environment);
            var core = view.CoreWebView2;
            core.Settings.AreDefaultContextMenusEnabled = false;
            core.Settings.AreBrowserAcceleratorKeysEnabled = false;
            core.Settings.IsStatusBarEnabled = false;
            core.Settings.IsZoomControlEnabled = false;
            core.Settings.AreDevToolsEnabled = false;
            core.WebMessageReceived += (_, e) => Handle(e.TryGetWebMessageAsString());
            var page = Path.Combine(AppContext.BaseDirectory, "pill.html");
            if (!File.Exists(page))
            {
                App.Log("pill: missing " + page);
                return;
            }
            core.NavigateToString(File.ReadAllText(page));
            App.Log("pill: web view ready");
        }
        catch (Exception error)
        {
            App.Log("pill: web view failed: " + error);
        }
    }

    private void Handle(string message)
    {
        try
        {
            using var doc = JsonDocument.Parse(message);
            var root = doc.RootElement;
            var kind = root.TryGetProperty("kind", out var k) ? k.GetString() : "";
            switch (kind)
            {
                case "click": clicked(); break;
                case "rightclick": menuRequested?.Invoke(); break;
                case "press": pressed(); break;
                case "move":
                    moved(new Point(Number(root, "dx"), Number(root, "dy")));
                    break;
                case "release": released(); break;
                case "ready": App.Log("pill: page ready"); break;
            }
        }
        catch (Exception error)
        {
            App.Log("pill: bad message " + message + ": " + error.Message);
        }
    }

    private static int Number(JsonElement root, string name) =>
        root.TryGetProperty(name, out var value) && value.ValueKind == JsonValueKind.Number
            ? (int)value.GetDouble()
            : 0;

    /// <summary>Sends the current amount and status to the page.</summary>
    public void Render(string amount, string unit, bool low, bool busy, string tooltip)
    {
        var core = view.CoreWebView2;
        if (core is null) return;
        var payload = JsonSerializer.Serialize(new { amount, unit, low, busy, tooltip });
        view.DispatcherQueue.TryEnqueue(() =>
            core.PostWebMessageAsJson(JsonSerializer.Serialize(new { kind = "render", data = payload })));
    }
}
