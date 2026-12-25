namespace ApiBalancePet;

public static class Branding
{
    /// Icon shown in the taskbar notification area and on windows.
    public static string IconPath
    {
        get
        {
            var candidate = Path.Combine(AppContext.BaseDirectory, "Assets", "app.ico");
            return File.Exists(candidate) ? candidate : "";
        }
    }
}
