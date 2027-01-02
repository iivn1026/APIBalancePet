using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI;

namespace ApiBalancePet;

// Row types behind the item templates in App.xaml. The XAML compiler only resolves
// x:DataType from files that are part of the main project, so they live here rather
// than next to the windows that build the rows.

/// One account card: thrown away and rebuilt whenever the account or its state changes.
public sealed record AccountRow(Account Account, AccountState? State, bool IsMenuBar)
{
    public string Primary => State?.Primary ?? "—";
    public string Secondary => State?.Secondary ?? "尚未刷新";
    public string ErrorText => State?.ErrorText ?? "";
    public Visibility ErrorBadge => State?.ErrorBadge ?? Visibility.Collapsed;
    public Visibility LowBadge => State?.LowBadge ?? Visibility.Collapsed;
    public Visibility MenuBarBadge => IsMenuBar ? Visibility.Visible : Visibility.Collapsed;
    public Visibility LoadingBadge => State?.LoadingBadge ?? Visibility.Collapsed;
    public IReadOnlyList<ModelRow> Models => State?.Models ?? [];
    public string UsageNote => State?.Snapshot switch
    {
        { Provider: "deepseek" } => "DeepSeek 仅返回余额，不提供模型用量。",
        { Provider: "openrouter" } => "OpenRouter 额度接口仅提供账户余额，赠送额度可能有使用限制。",
        { WindowStart: { } start, WindowEnd: { } end } => $"模型统计请求范围 {start:MM-dd} 至 {end:MM-dd}",
        _ => "",
    };
    public Visibility NoUsageNote => UsageNote.Length > 0 ? Visibility.Visible : Visibility.Collapsed;
    public Brush AmountBrush => Low ? new SolidColorBrush(Microsoft.UI.Colors.HotPink) : State?.AmountBrush ?? new SolidColorBrush(Microsoft.UI.Colors.White);
    private bool Low => State is { Low: true };
}

public sealed record SelectionItem(Account Account, AccountRow Row);

public sealed record ErrorItem(string Text);
