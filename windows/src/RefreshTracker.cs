namespace ApiBalancePet;

/// <summary>
/// Tracks the newest refresh request of every account. Answers arrive out of order: a refresh of one
/// account must never invalidate the answer another account is still waiting for, so each account has
/// its own counter and only the newest answer for that account is applied.
/// </summary>
public sealed class RefreshTracker
{
    private readonly Dictionary<Guid, int> latest = [];

    /// Issues a new request number for the account.
    public int Begin(Guid account)
    {
        var next = latest.TryGetValue(account, out var current) ? current + 1 : 1;
        latest[account] = next;
        return next;
    }

    public void Invalidate(Guid account) => Begin(account);

    /// True when token is still the newest request issued for the account.
    public bool Accepts(Guid account, int token) => latest.TryGetValue(account, out var current) && current == token;
}

/// UI-independent state transitions. A failed request never advances LastSuccess.
public sealed class RefreshClock
{
    public DateTimeOffset? LastAttempt { get; private set; }
    public DateTimeOffset? LastSuccess { get; private set; }
    public BalanceSnapshot? Snapshot { get; private set; }
    public string? Error { get; private set; }
    public bool Loading { get; private set; }

    public bool IsStale(DateTimeOffset now, int seconds) =>
        Snapshot is { } snapshot && (Error != null || now - snapshot.FetchedAt >= TimeSpan.FromSeconds(seconds));

    public void Begin(DateTimeOffset now)
    {
        LastAttempt = now;
        Loading = true;
    }

    public void Complete(BalanceSnapshot? result, string? error, DateTimeOffset? completedAt = null)
    {
        Loading = false;
        if (result != null)
        {
            Snapshot = result;
            LastSuccess = completedAt ?? result.FetchedAt;
        }
        Error = error;
    }

    public void Cancel() => Loading = false;
}

/// Wall clock deadlines also catch up after the machine resumes from sleep.
public sealed class RefreshSchedule
{
    private int seconds;
    private DateTimeOffset next;
    public void Reset(DateTimeOffset now, int interval)
    {
        seconds = Math.Clamp(interval, 60, 86400);
        next = now.AddSeconds(seconds);
    }

    public bool TakeDue(DateTimeOffset now)
    {
        if (now < next) return false;
        next = now.AddSeconds(seconds);
        return true;
    }
}
