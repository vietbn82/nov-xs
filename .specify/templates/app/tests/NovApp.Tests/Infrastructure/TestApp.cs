using Microsoft.AspNetCore.Hosting;
using Microsoft.AspNetCore.Mvc.Testing;
using Microsoft.AspNetCore.TestHost;
using Microsoft.Extensions.DependencyInjection;
using Microsoft.Extensions.Logging;
using Microsoft.Extensions.Logging.Testing;

namespace NovApp.Tests.Infrastructure;

/// <summary>
/// The test harness: the real app (Program.cs) in memory on its own throwaway SQLite file, with optional settings,
/// service overrides (fakes) and every log record captured. One per test: <c>await using var app = new TestApp();</c>
/// </summary>
/// <param name="environment">ASPNETCORE environment (Development turns on /mcp, OpenAPI, the dev log format).</param>
/// <param name="settings">Configuration overrides, e.g. <c>["Ai:RateLimitPerMinute"] = "1"</c>.</param>
/// <param name="services">Service overrides applied after the app's own registrations, e.g. a fake IChatClient.</param>
public sealed class TestApp(
    string environment = "Development",
    IReadOnlyDictionary<string, string?>? settings = null,
    Action<IServiceCollection>? services = null) : IAsyncDisposable
{
    private readonly WebApplicationFactory<Program> _root = new();
    private WebApplicationFactory<Program>? _factory;

    public string DatabasePath { get; } = Path.Combine(Path.GetTempPath(), $"novapp-test-{Guid.NewGuid():N}.db");

    /// <summary>The host; built on first use, so a startup failure surfaces where the test touches it.</summary>
    public WebApplicationFactory<Program> Factory => _factory ??= _root.WithWebHostBuilder(b =>
    {
        b.UseEnvironment(environment).UseSetting("DatabasePath", DatabasePath);
        foreach (var (key, value) in settings ?? new Dictionary<string, string?>()) b.UseSetting(key, value);
        b.ConfigureLogging(logging => logging.AddFakeLogging());
        if (services is not null) b.ConfigureTestServices(services);
    });

    public IServiceProvider Services => Factory.Services;

    public HttpClient CreateClient() => Factory.CreateClient();

    /// <summary>Every log record the app wrote so far, after the app's own level filters (appsettings.json).</summary>
    public IReadOnlyList<FakeLogRecord> Logs => Services.GetFakeLogCollector().GetSnapshot();

    public async ValueTask DisposeAsync()
    {
        if (_factory is not null) await _factory.DisposeAsync();
        await _root.DisposeAsync(); // host shutdown: the app's SqliteConnectionFactory closes its pool and checkpoints
        foreach (var suffix in new[] { "", "-wal", "-shm" })
        {
            // Best effort: the app's shutdown checkpoint can hold the file for a moment. Temp files only.
            try { File.Delete(DatabasePath + suffix); } catch (IOException) { }
        }
    }
}
