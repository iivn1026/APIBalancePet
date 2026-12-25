namespace ApiBalancePet;

// Row types behind the item templates in App.xaml. The XAML compiler only resolves
// x:DataType from files that are part of the main project, so they live here rather
// than next to the windows that build the rows.

public sealed record DraftRow(Account Account, bool IsMenuBar, AccountState? State)
{
    public string Name => string.IsNullOrWhiteSpace(Account.Name) ? "未命名连接" : Account.Name;
    public string Summary => State?.Snapshot is { } snapshot
        ? (State.HasError ? AmountText.MenuBar(snapshot.Amount, snapshot.Unit) + " · 刷新失败"
            : snapshot.Unlimited ? "不限额" : AmountText.MenuBar(snapshot.Amount, snapshot.Unit))
        : State?.Error ?? (string.IsNullOrWhiteSpace(Account.Address) ? "尚未配置地址" : Account.Address);
    public Visibility MenuBarBadge => IsMenuBar ? Visibility.Visible : Visibility.Collapsed;
}

public sealed record ErrorItem(string Text);
