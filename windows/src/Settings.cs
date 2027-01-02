using System.Text.Json;
using System.Text.Json.Serialization;

namespace ApiBalancePet;

public sealed class Account
{
    [JsonExtensionData] public Dictionary<string, JsonElement>? Extra { get; set; }
    public Guid? SourceRevision { get; set; }
    [JsonIgnore] public Guid Source => SourceRevision ?? Id;
    public Dictionary<string, BudgetLimits> Budgets { get; set; } = [];
    public BudgetLimits Budget(string unit) => Budgets.GetValueOrDefault(unit.Trim().ToUpperInvariant()) ?? new();

    public bool SameSource(Account other)
    {
        if (Id != other.Id) return false;
        try
        {
            return Endpoint.Build(Address, ApiPath) == Endpoint.Build(other.Address, other.ApiPath)
                && (ProtectedKey == other.ProtectedKey || Key == other.Key);
        }
        catch (BalanceException) { return false; }
    }

    public Guid Id { get; set; } = Guid.NewGuid();
    public string Name { get; set; } = "";
    public string Address { get; set; } = "";
    public string ApiPath { get; set; } = "/v1/usage";
    public decimal Threshold { get; set; } = 5;
    public bool Enabled { get; set; } = true;
    /// DPAPI ciphertext (base64); never the plaintext key.
    public string ProtectedKey { get; set; } = "";

    [JsonIgnore]
    public string Key
    {
        get => Credentials.Unprotect(ProtectedKey);
        set => ProtectedKey = Credentials.Protect(value);
    }

    public Account Clone()
    {
        var copy = (Account)MemberwiseClone();
        copy.Budgets = new(Budgets);
        return copy;
    }

    /// True when this connection queries DeepSeek's own /user/balance endpoint (it reports balance only, no per-model usage).
    [JsonIgnore]
    public bool IsDeepSeek => DeepSeek.IsBalanceRequest(Address, ApiPath);
}

/// <summary>Connections offered as ready-made presets in the settings window.</summary>
public static class AccountPresets
{
    public static Account OpenRouter(string name) => new()
    {
        Name = name,
        Address = "https://openrouter.ai",
        ApiPath = OpenRouterProvider.Path,
    };

    /// A DeepSeek connection: address, path, and name; the API Key is left for the user, threshold defaults to 5.
    public static Account DeepSeek(string name) => new()
    {
        Name = name,
        Address = ApiBalancePet.DeepSeek.Address,
        ApiPath = ApiBalancePet.DeepSeek.BalancePath,
    };
}

public sealed class AppSettings
{
    [JsonExtensionData] public Dictionary<string, JsonElement>? Extra { get; set; }
    public int Version { get; set; } = 4;
    public List<Account> Accounts { get; set; } = [];
    public int IntervalSeconds { get; set; } = 300;
    public bool ShowsUsage { get; set; } = true;
    public UsagePeriod UsagePeriod { get; set; } = UsagePeriod.Day;
    public Guid? MenuBarAccountId { get; set; }
    /// Position of the floating bar, remembered across launches.
    public BarPosition? Bar { get; set; }

    public static string Folder => Path.Combine(
        Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "APIBalancePet");

    public static string FilePath => Path.Combine(Folder, "settings.json");

    [JsonIgnore]
    public Account? MenuBarAccount =>
        Accounts.FirstOrDefault(a => a.Id == MenuBarAccountId) ?? Accounts.FirstOrDefault();
}

public sealed class BarPosition
{
    public double X { get; set; }
    public double Y { get; set; }
}

/// Atomic, permission-scoped storage for settings.json.
public sealed class SettingsStore(string? path = null)
{
    private static readonly JsonSerializerOptions Options = new()
    {
        WriteIndented = true,
        Converters = { new JsonStringEnumConverter() },
    };

    public string Path { get; } = path ?? AppSettings.FilePath;

    public AppSettings Load()
    {
        try
        {
            var json = File.ReadAllText(Path);
            var loaded = JsonSerializer.Deserialize<AppSettings>(json, Options) ?? new AppSettings();
            return Validate(loaded);
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or JsonException)
        {
            return new AppSettings();
        }
    }

    private static AppSettings Validate(AppSettings settings)
    {
        var result = new AppSettings
        {
            Version = settings.Version,
            Extra = settings.Extra,
            IntervalSeconds = settings.IntervalSeconds is >= 60 and <= 86400 ? settings.IntervalSeconds : 300,
            ShowsUsage = settings.ShowsUsage,
            UsagePeriod = Enum.IsDefined(settings.UsagePeriod) ? settings.UsagePeriod : UsagePeriod.Day,
            Bar = settings.Bar,
            Accounts = (settings.Accounts ?? [])
                .Where(a => a != null && !string.IsNullOrWhiteSpace(a.Name) && !string.IsNullOrWhiteSpace(a.Address))
                .DistinctBy(a => a.Id)
                .ToList(),
        };
        foreach (var account in result.Accounts)
        {
            account.Budgets ??= [];
            foreach (var pair in account.Budgets.Where(p => p.Value == null).ToList())
                account.Budgets.Remove(pair.Key);
            account.ApiPath ??= "/v1/usage";
        }
        result.MenuBarAccountId = result.Accounts.Any(a => a.Id == settings.MenuBarAccountId)
            ? settings.MenuBarAccountId
            : result.Accounts.FirstOrDefault(a => a.Enabled)?.Id;
        return result;
    }

    public void Save(AppSettings settings)
    {
        Directory.CreateDirectory(System.IO.Path.GetDirectoryName(Path)!);
        var temporary = $"{Path}.{Guid.NewGuid():N}.tmp";
        try
        {
            File.WriteAllText(temporary, JsonSerializer.Serialize(settings, Options));
            File.Move(temporary, Path, overwrite: true);
        }
        catch
        {
            File.Delete(temporary);
            throw;
        }
    }
}

public static class SettingsValidator
{
    public static List<string> Errors(IReadOnlyList<Account> accounts, int intervalSeconds, Guid? menuBarId)
    {
        var errors = new List<string>();
        if (intervalSeconds is < 60 or > 86400) errors.Add("刷新间隔需为 60～86400 秒。");
        if (accounts.Count(a => a.Id == menuBarId) > 1) errors.Add("菜单栏一次只显示一个连接。");
        var names = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        foreach (var account in accounts)
        {
            var label = string.IsNullOrWhiteSpace(account.Name) ? "未命名连接" : $"“{account.Name.Trim()}”";
            if (string.IsNullOrWhiteSpace(account.Name)) errors.Add("请为每个连接填写名称。");
            try { Endpoint.Build(account.Address, account.ApiPath); }
            catch (BalanceException e) { errors.Add($"{label}：{e.Message}"); }
            if (account.Key.Any(char.IsWhiteSpace)) errors.Add($"{label}：API Key 不能含空格或换行。");
            foreach (var (unit, limits) in account.Budgets)
                if (limits.Daily is <= 0 || limits.Monthly is <= 0)
                    errors.Add($"{label}：{unit} 预算需大于 0，不启用请留空。");
            if (account.Threshold < 0) errors.Add($"{label}：低余额阈值不能小于 0。");
            var name = account.Name.Trim();
            if (name.Length > 0 && !names.Add(name)) errors.Add($"连接名称不能重复：{name}");
        }
        return errors;
    }
}
