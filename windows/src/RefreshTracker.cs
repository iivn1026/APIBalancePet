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

    /// True when token is still the newest request issued for the account.
    public bool Accepts(Guid account, int token) => latest.TryGetValue(account, out var current) && current == token;
}
