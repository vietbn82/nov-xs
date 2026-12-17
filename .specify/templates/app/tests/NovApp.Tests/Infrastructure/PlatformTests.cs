using System.Collections.Concurrent;
using System.Diagnostics;
using System.Net;
using System.Net.Http.Json;
using AwesomeAssertions;
using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Hosting;
using Microsoft.AspNetCore.Routing;
using Microsoft.AspNetCore.Mvc.Testing;
using Microsoft.AspNetCore.TestHost;
using Microsoft.Extensions.DependencyInjection;
using ModelContextProtocol.Client;
using Microsoft.Data.Sqlite;
using Microsoft.Extensions.AI;
using NovApp.Features.Ai;
using NovApp.Infrastructure;
using Xunit;

namespace NovApp.Tests.Infrastructure;

/// <summary>Cross-cutting behaviour of the app shell: AI endpoints, health, problem details, prod gating, headers.</summary>
public sealed class PlatformTests : IDisposable
{
    private readonly string _tempDb = Path.Combine(Path.GetTempPath(), $"test-platform-{Guid.NewGuid():N}.db");
    private readonly List<IDisposable> _factories = [];
    private static CancellationToken Ct => TestContext.Current.CancellationToken;

    private HttpClient CreateClient(string environment = "Development", int aiPermitsPerMinute = 20, Action<IWebHostBuilder>? configure = null)
    {
        var baseFactory = new WebApplicationFactory<Program>();
        var factory = baseFactory.WithWebHostBuilder(b =>
        {
            b.UseEnvironment(environment)
                .UseSetting("DatabasePath", _tempDb)
                .UseSetting("Ai:RateLimitPerMinute", aiPermitsPerMinute.ToString());
            configure?.Invoke(b);
        });
        _factories.Add(baseFactory);
        _factories.Add(factory);
        return factory.CreateClient();
    }

    [Fact]
    public async Task AiChat_ValidPrompt_RepliesAndRejectsInvalidPrompts()
    {
        using var client = CreateClient();

        var ok = await client.PostAsJsonAsync("/api/ai/chat", new AiPromptRequest("hello"), Ct);
        ok.StatusCode.Should().Be(HttpStatusCode.OK);
        var body = (await ok.Content.ReadFromJsonAsync<AiChatResponse>(Ct))!;
        body.Reply.Should().Contain("hello");
        body.Fallback.Should().BeTrue("no Ai:Model is configured, so the offline client answered");

        foreach (var bad in new[] { "   ", new string('x', 4001) })
        {
            var response = await client.PostAsJsonAsync("/api/ai/chat", new AiPromptRequest(bad), Ct);
            response.StatusCode.Should().Be(HttpStatusCode.BadRequest);
            response.Content.Headers.ContentType!.MediaType.Should().Be("application/problem+json");
        }
    }

    [Fact]
    public async Task AiChat_ListPrompt_RunsTheSliceToolLoopOffline()
    {
        using var client = CreateClient();
        (await client.PostAsJsonAsync("/api/sample", new { title = "tool-visible item" }, Ct)).EnsureSuccessStatusCode();

        // Offline client plans a sample_list call; UseFunctionInvocation runs it; the reply quotes the tool result.
        var chat = await client.PostAsJsonAsync("/api/ai/chat", new AiPromptRequest("list sample"), Ct);
        (await chat.Content.ReadFromJsonAsync<AiChatResponse>(Ct))!.Reply.Should().Contain("tool-visible item");

        var stream = await client.PostAsJsonAsync("/api/ai/stream", new AiPromptRequest("list sample"), Ct);
        (await stream.Content.ReadAsStringAsync(Ct)).Should().Contain("tool-visible").And.Contain("event: fallback");
    }

    [Fact]
    public async Task AiChat_History_IsAcceptedAndValidated()
    {
        using var client = CreateClient();
        var turn = new AiTurn("user", "earlier question");

        (await client.PostAsJsonAsync("/api/ai/chat", new AiPromptRequest("hi", [turn, turn with { Role = "assistant" }]), Ct)).StatusCode.Should().Be(HttpStatusCode.OK);
        (await client.PostAsJsonAsync("/api/ai/chat", new AiPromptRequest("hi", Enumerable.Repeat(turn, 21).ToList()), Ct)).StatusCode.Should().Be(HttpStatusCode.BadRequest);
        (await client.PostAsJsonAsync("/api/ai/chat", new AiPromptRequest("hi", [turn with { Role = "system" }]), Ct)).StatusCode.Should().Be(HttpStatusCode.BadRequest);
    }

    [Fact]
    public async Task Mcp_ExposesSliceTools_AndCreatesThroughThem()
    {
        using var http = CreateClient();
        await using var mcp = await McpClient.CreateAsync(McpTransport(http), cancellationToken: Ct);

        var tools = await mcp.ListToolsAsync(cancellationToken: Ct);
        tools.Select(t => t.Name).Should().Contain(["sample_list", "sample_create"]);
        tools.Single(t => t.Name == "sample_list").ProtocolTool.Annotations?.ReadOnlyHint.Should().BeTrue();
        tools.Single(t => t.Name == "sample_create").ProtocolTool.Annotations?.ReadOnlyHint.Should().BeFalse();
        (await mcp.ListPromptsAsync(cancellationToken: Ct)).Select(p => p.Name).Should().Contain("sample_review");
        (await mcp.ListResourcesAsync(cancellationToken: Ct)).Select(r => r.Uri).Should().Contain("sample://items");

        var result = await mcp.CallToolAsync("sample_create", new Dictionary<string, object?> { ["title"] = "created over MCP" }, cancellationToken: Ct);
        result.IsError.Should().NotBe(true);
        (await http.GetStringAsync("/api/sample", Ct)).Should().Contain("created over MCP");
        var resource = await mcp.ReadResourceAsync("sample://items", cancellationToken: Ct);
        resource.Contents.OfType<ModelContextProtocol.Protocol.TextResourceContents>().Single().Text.Should().Contain("created over MCP");
    }

    [Fact]
    public async Task Mcp_OutsideDevelopment_RequiresTheBearerKey()
    {
        using var http = CreateClient("Production", configure: b => b.UseSetting("Mcp:Enabled", "true").UseSetting("Mcp:ApiKey", "s3cret"));

        (await http.PostAsync("/mcp", new StringContent("{}"), Ct)).StatusCode.Should().Be(HttpStatusCode.Unauthorized);

        await using var mcp = await McpClient.CreateAsync(McpTransport(http, "Bearer s3cret"), cancellationToken: Ct);
        (await mcp.ListToolsAsync(cancellationToken: Ct)).Should().NotBeEmpty();

        var noKey = () => CreateClient("Production", configure: b => b.UseSetting("Mcp:Enabled", "true"));
        noKey.Should().Throw<InvalidOperationException>().WithMessage("*Mcp:ApiKey*");
    }

    private static HttpClientTransport McpTransport(HttpClient http, string? authorization = null) =>
        new(new HttpClientTransportOptions
        {
            Endpoint = new Uri(http.BaseAddress!, "/mcp"),
            AdditionalHeaders = authorization is null ? null : new Dictionary<string, string> { ["Authorization"] = authorization },
        }, http, loggerFactory: null, ownsHttpClient: false);

    [Fact]
    public async Task AiChat_EmitsGenAiTelemetry()
    {
        var spans = new ConcurrentBag<Activity>();
        using var listener = new ActivityListener
        {
            ShouldListenTo = source => source.Name == "Experimental.Microsoft.Extensions.AI",
            // Escaped on purpose: `vibe new` renames the literal slice token everywhere (CLAUDE.md), which would
            // rewrite this ActivityListener property name. C# reads \u0061 as 'a'.
            S\u0061mple = (ref ActivityCreationOptions<ActivityContext> _) => ActivitySamplingResult.AllDataAndRecorded,
            ActivityStopped = spans.Add,
        };
        ActivitySource.AddActivityListener(listener);
        using var client = CreateClient();

        (await client.PostAsJsonAsync("/api/ai/chat", new AiPromptRequest("telemetry probe"), Ct)).EnsureSuccessStatusCode();

        spans.Should().Contain(a => (a.GetTagItem("gen_ai.operation.name") as string) == "chat");
    }

    [Fact]
    public async Task AiEndpoints_AreRateLimitedPerClient()
    {
        using var client = CreateClient(aiPermitsPerMinute: 2);
        for (var i = 0; i < 2; i++)
        {
            (await client.PostAsJsonAsync("/api/ai/chat", new AiPromptRequest("hi"), Ct)).StatusCode.Should().Be(HttpStatusCode.OK);
        }

        (await client.PostAsJsonAsync("/api/ai/chat", new AiPromptRequest("hi"), Ct)).StatusCode.Should().Be(HttpStatusCode.TooManyRequests);
    }

    [Fact]
    public async Task AiRateLimit_BehindAProxy_PartitionsByForwardedClient()
    {
        // ASPNETCORE_FORWARDEDHEADERS_ENABLED=true turns on the framework's forwarded-headers middleware; without it
        // every client behind a reverse proxy shares the proxy's address and one rate-limit bucket.
        using var client = CreateClient(aiPermitsPerMinute: 1, configure: b => b.UseSetting("FORWARDEDHEADERS_ENABLED", "true"));
        async Task<HttpStatusCode> ChatAs(string ip)
        {
            using var request = new HttpRequestMessage(HttpMethod.Post, "/api/ai/chat") { Content = JsonContent.Create(new AiPromptRequest("hi")) };
            request.Headers.Add("X-Forwarded-For", ip);
            return (await client.SendAsync(request, Ct)).StatusCode;
        }

        (await ChatAs("203.0.113.1")).Should().Be(HttpStatusCode.OK);
        (await ChatAs("203.0.113.2")).Should().Be(HttpStatusCode.OK, "a different client behind the same proxy has its own bucket");
        (await ChatAs("203.0.113.1")).Should().Be(HttpStatusCode.TooManyRequests);
    }

    [Fact]
    public async Task Health_ReportsHealthy()
    {
        using var client = CreateClient();
        (await client.GetStringAsync("/health", Ct)).Should().Be("Healthy");
    }

    [Theory]
    [InlineData("Development", HttpStatusCode.OK)]
    [InlineData("Production", HttpStatusCode.NotFound)]
    public async Task OpenApi_IsOnlyExposedInDevelopment(string environment, HttpStatusCode expected)
    {
        using var client = CreateClient(environment);
        (await client.GetAsync("/openapi/v1.json", Ct)).StatusCode.Should().Be(expected);
    }

    [Fact]
    public async Task UnknownRoute_ReturnsProblemDetailsWithSecurityHeaders()
    {
        using var client = CreateClient("Production");
        var response = await client.GetAsync("/api/does-not-exist", Ct);

        response.StatusCode.Should().Be(HttpStatusCode.NotFound);
        response.Content.Headers.ContentType!.MediaType.Should().Be("application/problem+json");
        response.Headers.GetValues("X-Content-Type-Options").Should().ContainSingle("nosniff");
        response.Headers.GetValues("Content-Security-Policy").Should().ContainSingle().Which.Should().NotContain("unsafe-inline");
    }

    [Fact]
    public async Task FallbackChatClient_StructuredOutput_HonoursSchemaTypes()
    {
        using var chatClient = new DeterministicFallbackChatClient();
        var probe = await chatClient.GetResponseAsync<FallbackProbe>("Probe", cancellationToken: Ct);

        probe.Result.Title.Should().Contain("Fallback");
        probe.Result.Id.Should().Be(Guid.Empty);
        probe.Result.Level.Should().Be(ProbeLevel.Low);
    }

    [Fact]
    public async Task AiProvider_Unreachable_FailsOverToDeterministicClient()
    {
        // .invalid never resolves (RFC 6761): the configured provider fails and the offline client answers.
        using var client = CreateClient(configure: b => b
            .UseSetting("Ai:Model", "any-model")
            .UseSetting("Ai:Endpoint", "http://provider.invalid/v1"));

        var chat = await client.PostAsJsonAsync("/api/ai/chat", new AiPromptRequest("ping"), Ct);
        chat.StatusCode.Should().Be(HttpStatusCode.OK);
        var reply = (await chat.Content.ReadFromJsonAsync<AiChatResponse>(Ct))!;
        reply.Reply.Should().StartWith("[Fallback Response]");
        reply.Fallback.Should().BeTrue("the failover answered, and the caller must be able to tell");

        var stream = await client.PostAsJsonAsync("/api/ai/stream", new AiPromptRequest("ping"), Ct);
        (await stream.Content.ReadAsStringAsync(Ct)).Should().Contain("event: token").And.Contain("ping").And.Contain("event: fallback");
    }

    [Fact]
    public void AiModel_WithoutKeyOrEndpoint_RefusesToStart()
    {
        // Otherwise every call 401s and silently fails over to the offline client forever.
        var start = () => CreateClient(configure: b => b.UseSetting("Ai:Model", "any-model"));
        start.Should().Throw<InvalidOperationException>().WithMessage("*Ai:ApiKey*");
    }

    [Fact]
    public async Task AiProvider_Hung_TimesOutWith504()
    {
        using var client = CreateClient(configure: b => b
            .UseSetting("Ai:TimeoutSeconds", "1")
            .ConfigureTestServices(s => s.AddSingleton<IChatClient>(new HungChatClient())));

        var response = await client.PostAsJsonAsync("/api/ai/chat", new AiPromptRequest("ping"), Ct);

        response.StatusCode.Should().Be(HttpStatusCode.GatewayTimeout);
        response.Content.Headers.ContentType!.MediaType.Should().Be("application/problem+json");
    }

    [Theory]
    [InlineData("Development")]
    [InlineData("Production")]
    public async Task AiChat_WriteTools_AlwaysNeedApproval(string environment)
    {
        var provider = new CapturingChatClient();
        using var client = CreateClient(environment, configure: b => b.ConfigureTestServices(s => s.AddSingleton<IChatClient>(provider)));

        var reply = await (await client.PostAsJsonAsync("/api/ai/chat", new AiPromptRequest("hi"), Ct)).Content.ReadFromJsonAsync<AiChatResponse>(Ct);

        reply!.Fallback.Should().BeFalse("a real provider answered");
#pragma warning disable MEAI001 // ApprovalRequiredAIFunction is [Experimental] in Microsoft.Extensions.AI 10.11
        provider.Tools.Single(t => t.Name == "sample_list").Should().NotBeAssignableTo<ApprovalRequiredAIFunction>();
        provider.Tools.Single(t => t.Name == "sample_create").Should().BeAssignableTo<ApprovalRequiredAIFunction>("writes wait for the user in every environment");
#pragma warning restore MEAI001
    }

    [Fact]
    public async Task AiChat_WriteToolCall_RunsOnlyAfterTheUserApproves()
    {
        using var client = CreateClient();
        async Task<AiChatResponse> Chat(AiPromptRequest request)
        {
            var response = await client.PostAsJsonAsync("/api/ai/chat", request, Ct);
            response.EnsureSuccessStatusCode();
            return (await response.Content.ReadFromJsonAsync<AiChatResponse>(Ct))!;
        }

        // The offline agent plans sample_create; the loop stops and hands the call to the user instead of running it.
        var asked = await Chat(new AiPromptRequest("add Oat milk"));
        asked.Approval.Should().NotBeNull();
        asked.Approval!.Tool.Should().Be("sample_create");
        asked.Approval.Arguments!["title"]!.ToString().Should().Be("Oat milk");
        (await client.GetStringAsync("/api/sample", Ct)).Should().NotContain("Oat milk", "nothing runs before approval");

        var denied = await Chat(new AiPromptRequest("add Oat milk", Decision: new AiDecision(asked.Approval.Token, Approved: false)));
        denied.Approval.Should().BeNull();
        (await client.GetStringAsync("/api/sample", Ct)).Should().NotContain("Oat milk");

        var approved = await Chat(new AiPromptRequest("add Oat milk", Decision: new AiDecision(asked.Approval.Token, Approved: true)));
        approved.Reply.Should().Contain("Oat milk");
        (await client.GetStringAsync("/api/sample", Ct)).Should().Contain("Oat milk");

        var forged = await client.PostAsJsonAsync("/api/ai/chat", new AiPromptRequest("add x", Decision: new AiDecision(asked.Approval.Token + "x", true)), Ct);
        forged.StatusCode.Should().Be(HttpStatusCode.BadRequest, "the token is server-signed, so edited arguments can't be smuggled in");

        var stream = await client.PostAsJsonAsync("/api/ai/stream", new AiPromptRequest("add Soy milk"), Ct);
        (await stream.Content.ReadAsStringAsync(Ct)).Should().Contain("event: approval").And.Contain("sample_create");
    }

    [Fact]
    public void ApiEndpoints_AllRequireTheApiPolicy()
    {
        var baseFactory = new WebApplicationFactory<Program>();
        var factory = baseFactory.WithWebHostBuilder(b => b.UseSetting("DatabasePath", _tempDb));
        _factories.Add(baseFactory);
        _factories.Add(factory);

        var api = factory.Services.GetRequiredService<EndpointDataSource>().Endpoints.OfType<RouteEndpoint>()
            .Where(e => e.RoutePattern.RawText?.StartsWith("/api/", StringComparison.Ordinal) == true)
            .ToList();

        api.Should().NotBeEmpty();
        api.Should().OnlyContain(e => e.Metadata.GetOrderedMetadata<IAuthorizeData>().Any(a => a.Policy == Program.ApiPolicy),
            "the auth seam only works if every /api endpoint goes through it");
    }

    /// <summary>A provider that records the tools it was offered and answers as a real model would.</summary>
    private sealed class CapturingChatClient : IChatClient
    {
        public List<AITool> Tools { get; } = [];

        public Task<ChatResponse> GetResponseAsync(IEnumerable<ChatMessage> messages, ChatOptions? options = null, CancellationToken cancellationToken = default)
        {
            Tools.AddRange(options?.Tools ?? []);
            return Task.FromResult(new ChatResponse(new ChatMessage(ChatRole.Assistant, "ok")) { ModelId = "test-model" });
        }

        public IAsyncEnumerable<ChatResponseUpdate> GetStreamingResponseAsync(IEnumerable<ChatMessage> messages, ChatOptions? options = null, CancellationToken cancellationToken = default) =>
            throw new NotSupportedException();

        public object? GetService(Type serviceType, object? serviceKey = null) => null;

        public void Dispose() { }
    }

    /// <summary>A provider that never answers; only cancellation ends the call.</summary>
    private sealed class HungChatClient : IChatClient
    {
        public async Task<ChatResponse> GetResponseAsync(IEnumerable<ChatMessage> messages, ChatOptions? options = null, CancellationToken cancellationToken = default)
        {
            await Task.Delay(Timeout.Infinite, cancellationToken);
            throw new UnreachableException();
        }

        public IAsyncEnumerable<ChatResponseUpdate> GetStreamingResponseAsync(IEnumerable<ChatMessage> messages, ChatOptions? options = null, CancellationToken cancellationToken = default) =>
            throw new NotSupportedException();

        public object? GetService(Type serviceType, object? serviceKey = null) => null;

        public void Dispose() { }
    }

    [Fact]
    public async Task SqliteFactory_Dispose_CheckpointsWalIntoMainFile()
    {
        var factory = new SqliteConnectionFactory(_tempDb);
        var store = new SqliteSliceStore<ProbeRow>(factory, "probe");
        await store.UpsertAsync("1", new ProbeRow("1"), Ct);
        // Parallel test classes call SqliteConnection.ClearAllPools(); if that closes the last connection, SQLite
        // checkpoints and deletes the WAL itself. A pinned unpooled connection keeps the WAL in place for this test.
        using var pin = new SqliteConnection($"Data Source={_tempDb};Pooling=False");
        pin.Open();
        await store.UpsertAsync("2", new ProbeRow("2"), Ct);
        new FileInfo(_tempDb + "-wal").Length.Should().BeGreaterThan(0, "writes land in the WAL first");

        factory.Dispose();

        new FileInfo(_tempDb + "-wal").Length.Should().Be(0, "shutdown truncates the WAL after checkpointing");
    }

    public sealed record ProbeRow(string Id);

    public enum ProbeLevel { Low, High }

    public sealed record FallbackProbe(string Title, ProbeLevel Level, Guid Id, DateTimeOffset At, int? Count);

    public void Dispose()
    {
        _factories.ForEach(f => f.Dispose());
        SqliteConnection.ClearAllPools();
        foreach (var suffix in new[] { "", "-wal", "-shm" })
        {
            // Best effort: WebApplicationFactory disposes a minimal-hosting app on its entry thread, so the
            // app's shutdown WAL checkpoint can still hold the file for a moment. Temp files only.
            try { File.Delete(_tempDb + suffix); } catch (IOException) { }
        }
    }
}
