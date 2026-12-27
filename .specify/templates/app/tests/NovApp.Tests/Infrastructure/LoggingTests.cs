using System.Diagnostics;
using System.Net;
using System.Net.Http.Json;
using System.Text.Json;
using AwesomeAssertions;
using NovApp.Features.Ai;
using Xunit;

namespace NovApp.Tests.Infrastructure;

/// <summary>What the app writes to its logs (captured by the TestApp harness): request lines, the AI audit trail, no user data.</summary>
public sealed class LoggingTests
{
    private const string HttpLogCategory = "Microsoft.AspNetCore.HttpLogging.HttpLoggingMiddleware";
    private static CancellationToken Ct => TestContext.Current.CancellationToken;

    [Fact]
    public async Task Requests_AreLoggedOnce_WithStatusAndDuration_ButNotProbesOrStaticFiles()
    {
        await using var app = new TestApp("Production");
        using var client = app.CreateClient();

        await client.GetAsync("/api/does-not-exist?secret=1", Ct);
        await client.GetAsync("/health", Ct);
        (await client.GetAsync("/js/top-layer.js", Ct)).StatusCode.Should().Be(HttpStatusCode.OK);

        var requests = app.Logs.Where(r => r.Category == HttpLogCategory).ToList();
        var line = requests.Should().ContainSingle("health probes and static files would drown the request log").Subject;
        line.GetStructuredStateValue("Method").Should().Be("GET");
        line.GetStructuredStateValue("Path").Should().Be("/api/does-not-exist");
        line.GetStructuredStateValue("StatusCode").Should().Be("404");
        line.GetStructuredStateValue("Duration").Should().NotBeNullOrEmpty();
        line.Message.Should().NotContain("secret", "query strings can carry user data");
    }

    [Fact]
    public async Task ProblemResponses_CarryTheTraceId_OfTheRequestLogLine()
    {
        await using var app = new TestApp("Production");
        using var client = app.CreateClient();

        var response = await client.GetAsync("/api/sample/does-not-exist", Ct);
        response.StatusCode.Should().Be(HttpStatusCode.NotFound);
        var problem = await response.Content.ReadFromJsonAsync<JsonElement>(Ct);

        // traceId is "00-<trace>-<span>-<flags>"; the request's log lines carry the same trace in their scope.
        var traceId = problem.GetProperty("traceId").GetString()!.Split('-')[1];
        app.Logs.Should().Contain(r => r.Category == HttpLogCategory && r.Scopes.Any(s => s != null && s.ToString()!.Contains(traceId)),
            "a user's error report (traceId) finds the server's log lines");
    }

    [Fact]
    public async Task AiApprovals_AreAuditLogged_WithoutPromptsOrArguments()
    {
        await using var app = new TestApp();
        using var client = app.CreateClient();

        var asked = await AgUiTestClient.RunAsync(client, "add Oat milk", ct: Ct);
        await AgUiTestClient.RunAsync(client, "add Oat milk", resume: [AgUiTestClient.Resume(asked, approved: false)], ct: Ct);
        await AgUiTestClient.RunAsync(client, "add Oat milk", resume: [AgUiTestClient.Resume(asked, approved: true)], ct: Ct);

        var audit = app.Logs.Where(r => r.Category == typeof(AiEndpoints).FullName).ToList();
        audit.Where(r => r.Id.Name == "LogRun").Select(r => r.GetStructuredStateValue("ResumeCount")).Should().Equal("0", "1", "1");
        audit.Where(r => r.Id.Name == "LogDecision").Select(r => (r.GetStructuredStateValue("ToolName"), r.GetStructuredStateValue("Approved")))
            .Should().Equal(("sample_create", "False"), ("sample_create", "True"));
        app.Logs.Should().Contain(r => r.Id.Name == "LogCreated", "the approved call's effect follows its decision in the log");
        app.Logs.Should().NotContain(r => r.Message.Contains("Oat milk"), "prompts and tool arguments are user content");
    }

    [Fact]
    public async Task Harness_CapturesWhatTheAppLogs_AfterItsLevelFilters()
    {
        await using var app = new TestApp();
        using var client = app.CreateClient();

        (await client.GetAsync("/health", Ct)).StatusCode.Should().Be(HttpStatusCode.OK);

        app.Logs.Should().NotBeEmpty("the host logs its startup");
        app.Logs.Should().NotContain(r => r.Level < Microsoft.Extensions.Logging.LogLevel.Information, "appsettings.json sets Information");
        Activity.Current.Should().BeNull("tests don't leak an ambient trace into the app");
    }
}
