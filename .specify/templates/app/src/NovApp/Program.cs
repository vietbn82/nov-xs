using System.ClientModel;
using System.ClientModel.Primitives;
using System.Security.Cryptography;
using System.Text;
using System.Threading.RateLimiting;
using AGUI.Abstractions;
using AGUI.Server;
using Microsoft.AspNetCore.HttpLogging;
using Microsoft.Extensions.AI;
using ModelContextProtocol.Server;
using OpenAI;
using OpenTelemetry;
using OpenTelemetry.Metrics;
using OpenTelemetry.Resources;
using OpenTelemetry.Trace;
using Scalar.AspNetCore;
using NovApp.Features.Ai;
using NovApp.Features.Sample;
using NovApp.Infrastructure;

var builder = WebApplication.CreateBuilder(args);

// Relative paths resolve against the app folder, absolute paths (tests, containers) are used as-is.
var dbPath = Path.Combine(builder.Environment.ContentRootPath, builder.Configuration["DatabasePath"] ?? "Data/app.db");
var ai = builder.Configuration.GetSection("Ai");
var aiPermitsPerMinute = ai.GetValue("RateLimitPerMinute", 20);
var aiTimeout = TimeSpan.FromSeconds(ai.GetValue("TimeoutSeconds", 60));

builder.Services.AddOpenApi();
builder.Services.AddProblemDetails();
// One log line per request: method, path, status, duration. No query string, headers or bodies, so no user data.
builder.Services.AddHttpLogging(o =>
{
    o.LoggingFields = HttpLoggingFields.RequestMethod | HttpLoggingFields.RequestPath | HttpLoggingFields.ResponseStatusCode | HttpLoggingFields.Duration;
    o.CombineLogs = true;
});
builder.Services.AddValidation();
// AG-UI (Features/Ai): binds RunAgentInput and writes BaseEvent SSE. First in the chain, so the reflection resolver
// never answers for AG-UI's polymorphic types; it claims nothing else.
builder.Services.ConfigureHttpJsonOptions(o => o.SerializerOptions.TypeInfoResolverChain.Insert(0, AGUIJsonUtilities.DefaultTypeInfoResolver));
builder.Services.AddSingleton<ISqliteConnectionFactory>(_ => new SqliteConnectionFactory(dbPath));
builder.Services.AddHealthChecks().AddCheck<SqliteHealthCheck>("sqlite");
// Any OpenAI-compatible provider (OpenAI, Azure OpenAI /openai/v1/, Ollama /v1, ...) via Ai:Endpoint + Ai:Model,
// key in user-secrets or the Ai__ApiKey env var. No Ai:Model = offline deterministic client (tests, CI).
// ponytail: OrderedFailoverChatClient is still [Experimental] (MEAI001) in Microsoft.Extensions.AI 11.1 (tool approvals
// went stable); the package is pinned, re-check this call when bumping it.
// A model without a key would 401 on every call and fail over to the offline client forever: refuse to start instead.
// Keyless is fine only for a custom endpoint (Ollama, LM Studio, ...), which ignores the placeholder credential.
foreach (var setting in new[] { "Model", "EmbeddingModel" })
{
    if (ai[setting] is { Length: > 0 } && string.IsNullOrEmpty(ai["ApiKey"]) && string.IsNullOrEmpty(ai["Endpoint"]))
    {
        throw new InvalidOperationException($"Ai:{setting} is set without Ai:ApiKey: set Ai:ApiKey (user-secrets or Ai__ApiKey), or Ai:Endpoint for a keyless local server such as Ollama.");
    }
}
var openAi = new Lazy<OpenAIClient>(() => new OpenAIClient(
    new ApiKeyCredential(ai["ApiKey"] is { Length: > 0 } key ? key : "keyless"),
    new OpenAIClientOptions
    {
        Endpoint = new Uri(ai["Endpoint"] is { Length: > 0 } url ? url : "https://api.openai.com/v1"),
        RetryPolicy = new ClientRetryPolicy(maxRetries: 1), // the failover is the outage plan; 3 backoff retries cost ~9s first
    }));
#pragma warning disable MEAI001
builder.Services.AddChatClient(sp => ai["Model"] is not { Length: > 0 } model
    ? new DeterministicFallbackChatClient()
    : new OrderedFailoverChatClient( // fails over before the first streamed token; cancellation is never swallowed
    [
        openAi.Value.GetChatClient(model).AsIChatClient()
            .AsBuilder().UseLogging(sp.GetRequiredService<ILoggerFactory>()).Build(), // logs the provider error behind a failover
        new DeterministicFallbackChatClient(),
    ], leaveOpen: false))
    .UseFunctionInvocation(configure: f => f.MaximumIterationsPerRequest = 5) // runs the model's tool calls (slice AITools)
    .UseOpenTelemetry() // gen_ai.* spans + metrics per model call and tool call; prompts are not recorded by default
    .UseLogging();
#pragma warning restore MEAI001
// Embeddings for semantic search: the provider's model when Ai:EmbeddingModel is set, else offline hashing vectors.
// No failover between them on purpose: vectors from two models live in different spaces and don't compare.
builder.Services.AddEmbeddingGenerator(_ => ai["EmbeddingModel"] is { Length: > 0 } embeddingModel
    ? openAi.Value.GetEmbeddingClient(embeddingModel).AsIEmbeddingGenerator()
    : new DeterministicEmbeddingGenerator())
    .UseOpenTelemetry();

// GenAI observability: exported only when OTEL_EXPORTER_OTLP_ENDPOINT is set (Aspire dashboard, Jaeger, Grafana, ...),
// so the default app pays nothing. Traces: HTTP + agui.run + gen_ai spans; metrics: token usage + durations; logs.
if (!string.IsNullOrEmpty(builder.Configuration["OTEL_EXPORTER_OTLP_ENDPOINT"]))
{
    const string AiTelemetry = "Experimental.Microsoft.Extensions.AI";
    builder.Services.AddOpenTelemetry()
        .ConfigureResource(r => r.AddService(builder.Environment.ApplicationName))
        .WithTracing(t => t.AddAspNetCoreInstrumentation().AddSource(AiTelemetry, AGUIServerInstrumentation.ActivitySourceName))
        .WithMetrics(m => m.AddAspNetCoreInstrumentation().AddMeter(AiTelemetry))
        .WithLogging()
        .UseOtlpExporter();
}
// A hung provider must not hold a connection forever: 504 problem+json after Ai:TimeoutSeconds (also caps SSE streams).
builder.Services.AddRequestTimeouts(options => options.AddPolicy(AiEndpoints.TimeoutPolicy,
    new Microsoft.AspNetCore.Http.Timeouts.RequestTimeoutPolicy { Timeout = aiTimeout, TimeoutStatusCode = StatusCodes.Status504GatewayTimeout }));
// MCP (Model Context Protocol): external agents (Claude Code, Copilot, ...) call the same slice AITools at /mcp.
// Trust boundary: the tools can write data, so outside Development /mcp is off unless Mcp:Enabled + Mcp:ApiKey.
var mcp = builder.Configuration.GetSection("Mcp");
var mcpEnabled = builder.Environment.IsDevelopment() || mcp.GetValue("Enabled", false);
var mcpKey = mcp["ApiKey"];
if (mcpEnabled && !builder.Environment.IsDevelopment() && string.IsNullOrEmpty(mcpKey))
{
    throw new InvalidOperationException("Mcp:Enabled outside Development requires Mcp:ApiKey (the bearer token clients send to /mcp).");
}
builder.Services.AddMcpServer().WithHttpTransport(o => o.Stateless = true);
builder.Services.AddOptions<McpServerOptions>().Configure<IEnumerable<AITool>>((options, tools) =>
{
    options.ToolCollection ??= new();
    // ReadOnly hint for tools that don't change data, so MCP clients can auto-approve reads and confirm writes.
    // Structured content: each tool advertises an outputSchema and returns typed JSON next to the text result.
    foreach (var tool in tools.OfType<AIFunction>())
    {
        options.ToolCollection.Add(McpServerTool.Create(tool, new McpServerToolCreateOptions
        {
            ReadOnly = !tool.AdditionalProperties.ContainsKey(AiEndpoints.WritesData),
            UseStructuredContent = true,
        }));
    }
});
// Auth seam: every /api endpoint (slices + AI) requires this one policy, so switching on real auth is one line.
// ponytail: open by default because auth is app-specific; replace the assertion with p.RequireAuthenticatedUser()
// after builder.Services.AddAuthentication(...) (cookies, JWT bearer, Entra ID, ...).
builder.Services.AddAuthorization(options => options.AddPolicy(Program.ApiPolicy, p => p.RequireAssertion(_ => true)));
builder.Services.AddRateLimiter(options =>
{
    options.RejectionStatusCode = StatusCodes.Status429TooManyRequests;
    options.AddPolicy(AiEndpoints.RateLimitPolicy, ctx => RateLimitPartition.GetFixedWindowLimiter(
        ctx.Connection.RemoteIpAddress?.ToString() ?? "local",
        _ => new FixedWindowRateLimiterOptions { PermitLimit = aiPermitsPerMinute, Window = TimeSpan.FromMinutes(1) }));
});

// Feature slices register themselves; `vibe slice <Name>` adds its Add<Name>Slice() / Map<Name>Endpoints() lines here.
builder.Services.AddSampleSlice();

var app = builder.Build();

app.UseExceptionHandler();
app.UseStatusCodePages();

if (app.Environment.IsDevelopment())
{
    app.MapOpenApi();
    app.MapScalarApiReference();
}
else
{
    app.UseHsts();
    app.UseHttpsRedirection();
}

app.Use(async (context, next) =>
{
    // Set as the response starts, not now: the exception handler clears headers before writing its 500.
    context.Response.OnStarting(() =>
    {
        var headers = context.Response.Headers;
        headers.XContentTypeOptions = "nosniff";
        headers["Referrer-Policy"] = "strict-origin-when-cross-origin";
        // Scalar's UI ships inline scripts, so the dev-only API reference is exempt; the Design Studio gallery injects
        // theme <style> text. Everything else gets no inline script or style. browser-audit.mjs reads both policies from here.
        var path = context.Request.Path;
        if (!path.StartsWithSegments("/scalar"))
        {
            headers.ContentSecurityPolicy = path.Equals("/theme-gallery.html") ? GalleryCsp : StrictCsp;
        }
        return Task.CompletedTask;
    });
    await next();
});

if (mcpEnabled && mcpKey is { Length: > 0 })
{
    // Middleware, not an endpoint filter: MapMcp endpoints are RequestDelegates, which skip endpoint filters.
    var expected = Encoding.UTF8.GetBytes($"Bearer {mcpKey}");
    app.Use(async (context, next) =>
    {
        if (context.Request.Path.StartsWithSegments("/mcp") &&
            !CryptographicOperations.FixedTimeEquals(Encoding.UTF8.GetBytes(context.Request.Headers.Authorization.ToString()), expected))
        {
            context.Response.StatusCode = StatusCodes.Status401Unauthorized;
            return;
        }
        await next();
    });
}

app.UseDefaultFiles();
app.UseRouting(); // after UseDefaultFiles so "/" is rewritten to /index.html before endpoint matching
app.UseHttpLogging(); // after routing, so endpoints can opt out (static files, health probes)
app.UseAuthorization(); // explicit: with an explicit UseRouting the implicit one would run before endpoint matching
app.UseRateLimiter();
app.UseRequestTimeouts();
app.MapStaticAssets().WithHttpLogging(HttpLoggingFields.None); // None = not logged
app.MapHealthChecks("/health").WithHttpLogging(HttpLoggingFields.None);
// In-app agent (AG-UI): data-changing tools (e.g. *_create) run only after the user approves them in the assistant.
app.MapAiEndpoints();
if (mcpEnabled)
{
    app.MapMcp("/mcp").RequireRateLimiting(AiEndpoints.RateLimitPolicy);
}

app.MapSampleEndpoints();

app.Run();

public partial class Program
{
    public const string ApiPolicy = "api";
    const string StrictCsp = "default-src 'self'; img-src 'self' data:; base-uri 'self'; form-action 'self'; frame-ancestors 'none'";
    const string GalleryCsp = "default-src 'self'; style-src 'self' 'unsafe-inline'; img-src 'self' data:; frame-ancestors 'none'";
}
