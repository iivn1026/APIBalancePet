// Shared fixtures for both clients. Loaded by the Swift tests (repository path) and by the
// C# tests (explicit copy in ApiBalancePet.Tests.csproj). Every value here is synthetic.
namespace ApiBalancePet.Tests;

/// <summary>Where the fixture files live on disk while tests run (bin directory, copied by the test project).</summary>
public static class Fixtures
{
    public static string Directory => Path.Combine(AppContext.BaseDirectory, "Fixtures");

    public static string Read(string name) => File.ReadAllText(Path.Combine(Directory, name));

    public static System.Text.Json.JsonElement Json(string name)
    {
        using var document = System.Text.Json.JsonDocument.Parse(Read(name));
        return document.RootElement.Clone();
    }
}
