using Microsoft.Windows.AppNotifications;
using Microsoft.Windows.AppNotifications.Builder;

namespace ApiBalancePet;

/// Unpackaged Windows apps register on opt-in. System policy can still disable notifications.
internal sealed class BudgetNotifications : IDisposable
{
    private AppNotificationManager? manager;
    public event Action? OpenPanel;

    public bool Available
    {
        get
        {
            try { return manager?.Setting == AppNotificationSetting.Enabled; }
            catch (Exception) { return false; }
        }
    }

    public void Configure(bool enabled)
    {
        if (!enabled)
        {
            Dispose();
            return;
        }
        if (manager != null) return;
        try
        {
            manager = AppNotificationManager.Default;
            manager.NotificationInvoked += Invoked;
            manager.Register();
        }
        catch (Exception) { Dispose(); }
    }

    private void Invoked(AppNotificationManager sender, AppNotificationActivatedEventArgs args) =>
        OpenPanel?.Invoke();

    public void Show(string account, string message)
    {
        if (!Available) return;
        try
        {
            var toast = new AppNotificationBuilder().AddText(account).AddText(message).BuildNotification();
            manager!.Show(toast);
        }
        catch (Exception) { Dispose(); } // The balance card keeps the alert visible.
    }

    public void Dispose()
    {
        if (manager == null) return;
        try
        {
            manager.NotificationInvoked -= Invoked;
            manager.Unregister();
        }
        catch (Exception) { /* System notification service can be unavailable. */ }
        manager = null;
    }
}
