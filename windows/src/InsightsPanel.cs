using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Windows.UI.ViewManagement;

namespace ApiBalancePet;

/// Card-local view. The account state owns the selected range even when the card is rebuilt.
public sealed partial class InsightsPanel : UserControl
{
    public InsightsPanel()
    {
        Loaded += (_, _) => Render();
        ActualThemeChanged += (_, _) => Render();
        DataContextChanged += (_, _) => Render();
    }

    private static TextBlock Label(string text) => new()
    {
        Text = text, FontSize = 12, TextWrapping = TextWrapping.Wrap
    };

    private static Button ActionButton(string title, Action run)
    {
        var button = new Button { Content = title, Padding = new Thickness(10, 5, 10, 5) };
        button.Click += (_, _) => run();
        return button;
    }

    private void Render()
    {
        if (DataContext is not AccountRow { State: { Owner: { } model } state }) return;
        var panel = new StackPanel { Spacing = 8 };
        Content = panel;
        if (model.HistoryError.Length > 0) panel.Children.Add(Label(model.HistoryError));
        var buttons = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
        panel.Children.Add(buttons);
        if (state.HasError)
        {
            var retry = ActionButton("重试", () => _ = model.RefreshAsync(state));
            retry.IsEnabled = !state.IsLoading;
            buttons.Children.Add(retry);
        }
        if (state.Snapshot is not { } snapshot) return;
        if (snapshot.Unlimited)
        {
            panel.Children.Add(Label("不限额 · 消费预测不适用"));
            return;
        }

        buttons.Children.Add(ActionButton(state.Expanded ? "收起趋势与预算" : "趋势与预算", () =>
        {
            state.Expanded = !state.Expanded;
            Render();
        }));
        var date = DateOnly.FromDateTime(DateTime.Today);
        var ledger = state.Ledger ?? new SpendingLedger();
        var limits = state.Account.Budget(snapshot.Unit);
        var daily = ledger.Total(date, false);
        var monthly = ledger.Total(date, true);
        if (!state.IsStale && limits.Enabled)
        {
            if (limits.Daily is > 0 && daily.Amount >= limits.Daily * .8m)
                panel.Children.Add(Label(BudgetStatus("日", daily.Amount, limits.Daily, daily.Estimated)));
            if (limits.Monthly is > 0 && monthly.Amount >= limits.Monthly * .8m)
                panel.Children.Add(Label(BudgetStatus("月", monthly.Amount, limits.Monthly, monthly.Estimated)));
        }
        if (!state.Expanded) return;

        var unit = snapshot.Unit;
        string Amount(decimal? amount, bool estimated) => amount is { } value
            ? (estimated ? "估算 " : "") + AmountText.MenuBar(value, unit) : "暂无数据";
        panel.Children.Add(Label($"今日 {Amount(daily.Amount, daily.Estimated)}"));
        panel.Children.Add(Label($"本月 {Amount(monthly.Amount, monthly.Estimated)} · 已记录 {monthly.Count}/{date.Day} 天"));
        var ranges = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
        foreach (var days in new[] { 7, 30 })
        {
            var button = ActionButton($"近 {days} 天", () =>
            {
                state.ChartDays = days;
                Render();
            });
            button.IsEnabled = days != state.ChartDays;
            ranges.Children.Add(button);
        }
        panel.Children.Add(ranges);
        var dates = Enumerable.Range(1 - state.ChartDays, state.ChartDays).Select(i => date.AddDays(i)).ToArray();
        DrawChart(panel, ledger, dates, unit);
        var report = ledger.Project(date);
        panel.Children.Add(Label($"近 7 日均值 {Amount(report.Average, false)} · {report.Samples} 个可比日"));
        panel.Children.Add(Label($"预计可用 {report.Remaining}"));
        if (!limits.Enabled) panel.Children.Add(Label($"在连接设置中填写 {unit} 日预算或月预算以启用提醒。"));
        else
        {
            AddProgress(panel, "日", daily.Amount, limits.Daily, daily.Estimated, unit);
            AddProgress(panel, "月", monthly.Amount, limits.Monthly, monthly.Estimated, unit);
            if (!model.Notifications.Available) panel.Children.Add(Label("系统通知不可用，提醒会保留在此处。"));
        }

        panel.Children.Add(Label("余额下降按估算显示，区间内余额增加可能抵消消费。跨日差额单列，缺失日不计入均值。保留最近 90 天。"));
        var clear = new Button { Content = "清除此连接的历史…" };
        clear.Click += async (_, _) =>
        {
            var dialog = new ContentDialog
            {
                XamlRoot = XamlRoot,
                Title = "清除消费记录？",
                Content = $"将删除「{state.Account.Name}」所有单位的趋势和提醒记录，保留预算设置。",
                PrimaryButtonText = "清除",
                CloseButtonText = "取消",
                DefaultButton = ContentDialogButton.Close,
            };
            if (await dialog.ShowAsync() == ContentDialogResult.Primary) model.ClearHistory(state);
        };
        panel.Children.Add(clear);
    }

    private static string BudgetStatus(string period, decimal? spend, decimal? limit, bool estimated)
    {
        var prefix = estimated ? "（含估算）" : "";
        return $"{period}预算已达 {(spend >= limit ? 100 : 80)}%{prefix}";
    }

    private static void AddProgress(StackPanel panel, string period, decimal? spend, decimal? limit,
        bool estimated, string unit)
    {
        if (limit is not > 0) return;
        var title = $"{period}预算 {AmountText.MenuBar(limit.Value, unit)}";
        if (!spend.HasValue)
        {
            panel.Children.Add(Label(title + " · 暂无数据"));
            return;
        }
        var percent = 100d * (double)spend.Value / (double)limit.Value;
        var text = $"{title} · {percent:0.#}%{(estimated ? "（含估算）" : "")}";
        panel.Children.Add(Label(text));
        var progress = new ProgressBar { Value = Math.Clamp(percent, 0, 100) };
        AutomationProperties.SetName(progress, text);
        panel.Children.Add(progress);
    }

    private static void DrawChart(StackPanel panel, SpendingLedger ledger, DateOnly[] dates, string unit)
    {
        var max = dates.Max(d => ledger.Days.GetValueOrDefault(d)?.Spend) ?? 0;
        var bars = new Grid { ColumnSpacing = 2, Height = 72 };
        var detail = Label("");
        var summary = new List<string>();
        var accent = new SolidColorBrush(new UISettings().GetColorValue(UIColorType.Accent));
        foreach (var date in dates)
        {
            var record = ledger.Days.GetValueOrDefault(date);
            var value = record?.Spend;
            var text = $"{date:MM-dd} " + (value.HasValue
                ? (record!.Actual.HasValue ? "实际 " : "估算 ") + AmountText.MenuBar(value.Value, unit) : "缺失");
            if (record?.Unassigned > 0) text += $" · 跨日未归属 {AmountText.MenuBar(record.Unassigned, unit)}";
            if (record?.Increases > 0) text += $" · 余额增加 {record.Increases} 次";
            summary.Add(text);
            bars.ColumnDefinitions.Add(new ColumnDefinition());
            var column = new Border
            {
                Height = value is > 0 ? Math.Max(3, (double)(value.Value / max) * 68) : 2,
                VerticalAlignment = VerticalAlignment.Bottom,
                Background = accent,
                Opacity = value.HasValue ? 1 : 0,
                CornerRadius = new CornerRadius(2),
            };
            Grid.SetColumn(column, bars.ColumnDefinitions.Count - 1);
            bars.Children.Add(column);
        }
        panel.Children.Add(bars);
        panel.Children.Add(Label($"{dates[0]:MM-dd} 至 {dates[^1]:MM-dd} · 短线为 0，空白为缺失"));
        var picker = new Slider { Minimum = 0, Maximum = dates.Length - 1, StepFrequency = 1,
            Value = dates.Length - 1, IsThumbToolTipEnabled = false };
        void SelectDay()
        {
            detail.Text = summary[(int)picker.Value];
            AutomationProperties.SetName(picker, "按左右键查看日期 · " + detail.Text);
        }
        picker.ValueChanged += (_, _) => SelectDay();
        SelectDay();
        panel.Children.Add(picker);
        panel.Children.Add(detail);
    }
}
