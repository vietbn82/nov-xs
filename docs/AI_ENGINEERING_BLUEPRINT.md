# State-of-the-Art AI Engineering Blueprint (.NET 10 + Native Web)

> **Philosophy:** *Provider-Agnostic Abstractions – Deterministic Structured Outputs – Real-Time SSE Streaming – SIMD Local Vector Search – 100% Offline/Test Resilience.*  
> Standardized blueprint for building production-grade AI capabilities inside small-to-medium .NET 10 applications without vendor lock-in or brittle prompt parsing.

---

## 1. Reference AI Architecture

```text
┌──────────────────────────────────────────────────────────────────────┐
│  Frontend: <app-ai-assistant> (SSE reader, client-kept history)      │
│  External agents: Claude Code / Copilot / any MCP client ── /mcp     │
└──────────────────────────────────┬───────────────────────────────────┘
                                   │ POST /api/ai/* (JSON or text/event-stream) · MCP tools/call
┌──────────────────────────────────▼───────────────────────────────────┐
│  Minimal API Endpoint: TypedResults.Ok<T> | ServerSentEvents<T>      │
└──────────────────────────────────┬───────────────────────────────────┘
                                   │
┌──────────────────────────────────▼───────────────────────────────────┐
│  Slice AITools (list / search / create) — one definition, two users  │
│  UseFunctionInvocation ➔ UseOpenTelemetry (gen_ai.*) ➔ UseLogging    │
│  OrderedFailoverChatClient (Primary ➔ Deterministic offline agent)   │
│  IEmbeddingGenerator ➔ TensorPrimitives.CosineSimilarity search      │
└──────────────────────────────────┬───────────────────────────────────┘
                                   │ Microsoft.Extensions.AI Pipeline
        ┌──────────────────────────┼──────────────────────────┐
        ▼                          ▼                          ▼
┌───────────────┐          ┌───────────────┐          ┌───────────────┐
│ Cloud Provider│          │ Local Runtime │          │ Deterministic │
│ (Gemini /     │          │ (Ollama /     │          │ Fallback /    │
│  OpenAI)      │          │  ONNX)        │          │ Test Fake     │
└───────────────┘          └───────────────┘          └───────────────┘
```

---

## 2. Core Pattern 1: Unified `IChatClient` Pipeline (`Microsoft.Extensions.AI`)

Never couple domain services to a specific SDK or spawn external CLI processes for LLM inference. The scaffolded `Program.cs` registers one `IChatClient`:

- **No `Ai:Model` configured** (default, tests, CI): `DeterministicFallbackChatClient` only. No network.
- **`Ai:Model` set**: an OpenAI-compatible client (`Microsoft.Extensions.AI.OpenAI`) wrapped in the built-in `OrderedFailoverChatClient`, so a provider error before the first streamed token falls back to the deterministic client. Caller cancellation is never swallowed.

| Provider | `Ai:Endpoint` | `Ai:Model` (example) |
| :--- | :--- | :--- |
| OpenAI | *(empty = `https://api.openai.com/v1`)* | `gpt-4.1-mini` |
| Azure OpenAI | `https://<resource>.openai.azure.com/openai/v1/` | your deployment name |
| Ollama (local) | `http://localhost:11434/v1` | `llama3.2` |

Keep the key out of `appsettings.json`: `dotnet user-secrets set Ai:ApiKey <key>` (Development) or the `Ai__ApiKey` environment variable. `Ai:Model` without a key refuses to start unless `Ai:Endpoint` points at a keyless local server (Ollama).

Fallback answers are marked, never silent: every response and stream update from the deterministic client carries `ModelId == DeterministicFallbackChatClient.ModelId`. `/api/ai/chat` returns `fallback: true`, `/api/ai/stream` ends with a `fallback` SSE event, and the assistant shows "Answered offline".

Add middleware on the returned `ChatClientBuilder` as a slice needs it: `.UseFunctionInvocation()` (tool calling), `.UseDistributedCache()` (replay identical prompts), `.UseOpenTelemetry()` (token/latency spans).

---

## 3. Core Pattern 2: Deterministic Structured Outputs (`GetResponseAsync<T>`)

Prohibit fragile regex or substring extraction on raw LLM markdown. Always request strongly-typed C# `record` schemas via `GetResponseAsync<T>`:

```csharp
namespace MyApp.Features.Analysis;

public sealed record AnalysisRequest(string Content, string Goal);
public sealed record ActionItem(string Title, string Priority, int EstimatedMinutes);
public sealed record AnalysisResult(string Summary, int ClarityScore, IReadOnlyList<ActionItem> NextActions);
public sealed record Analysis(AnalysisResult Result, bool UsedFallback);

// No try/catch: provider outages are handled once in Program.cs (OrderedFailoverChatClient).
public sealed class AnalysisService(IChatClient chatClient)
{
    public async Task<Analysis> AnalyzeAsync(AnalysisRequest request, CancellationToken ct = default)
    {
        var prompt = $"""
            Analyze the following input toward the goal: "{request.Goal}".
            Input: {request.Content}
            """;

        var response = await chatClient.GetResponseAsync<AnalysisResult>(prompt, cancellationToken: ct);
        // The offline client fills the schema with placeholders (0, "", "[Fallback] ..."): flag them, never store them as real.
        return new Analysis(response.Result, response.ModelId == DeterministicFallbackChatClient.ModelId);
    }
}
```

When placeholder output is not usable for a feature, branch on `UsedFallback` (show "AI unavailable", queue a retry, or apply a slice-specific heuristic) instead of catching exceptions around `IChatClient`.

---

## 4. Core Pattern 3: Real-Time Generative Streaming (.NET 10 Native SSE)

For long-form generation or interactive chat, stream tokens immediately using .NET 10's built-in `TypedResults.ServerSentEvents`:

```csharp
using System.Net.ServerSentEvents;
using System.Runtime.CompilerServices;
using Microsoft.AspNetCore.Http.HttpResults;
using Microsoft.Extensions.AI;

app.MapPost("/api/ai/stream", (
    StreamPromptRequest request,
    IChatClient chatClient,
    CancellationToken ct) =>
{
    return TypedResults.ServerSentEvents(
        StreamTokensAsync(request.Prompt, chatClient, ct),
        eventType: "token");
});

static async IAsyncEnumerable<string> StreamTokensAsync(
    string prompt,
    IChatClient chatClient,
    [EnumeratorCancellation] CancellationToken ct)
{
    await foreach (var update in chatClient.GetStreamingResponseAsync(prompt, cancellationToken: ct))
    {
        if (!string.IsNullOrEmpty(update.Text))
        {
            yield return update.Text;
        }
    }
}
```

The scaffolded `/api/ai/stream` yields `SseItem<string>` instead, so it can end with a `fallback` event when `update.ModelId` shows the offline client answered ([`AiEndpoints.cs`](../.specify/templates/app/src/NovApp/Features/Ai/AiEndpoints.cs)).

---

## 5. Core Pattern 4: Tool Calling & Model Context Protocol (MCP) — scaffolded

Every slice registers its operations **once** as `AITool`s in `Add<Slice>Slice()` ([`SampleEndpoints.cs`](../.specify/templates/app/src/NovApp/Features/Sample/SampleEndpoints.cs)):

```csharp
.AddSingleton<AITool>(sp => AIFunctionFactory.Create(
    (string query, int top = 5, CancellationToken ct = default) => sp.GetRequiredService<SampleService>().SearchAsync(query, top, ct),
    "sample_search",
    "Finds Sample items by meaning (semantic search), best match first."))
```

Two consumers use the same functions:

| Consumer | How |
| :--- | :--- |
| In-app assistant (`/api/ai/chat`, `/api/ai/stream`) | `ChatOptions { Tools = ... }`; `UseFunctionInvocation()` (max 5 iterations) runs the calls. Tools marked `AdditionalProperties[AiEndpoints.WritesData]` are wrapped in `ApprovalRequiredAIFunction`: the loop stops and the user approves or denies (below) |
| External agents over **MCP** (`/mcp`, Streamable HTTP, `ModelContextProtocol.AspNetCore` 2.4) | every `AIFunction` becomes an `McpServerTool` (`ReadOnly` hint unless it writes), plus each slice's `<slice>://items` resource and `<slice>_review` prompt; `claude mcp add --transport http myapp http://localhost:<port>/mcp` |

**Human in the loop (stateless).** When the loop stops on a write tool, `/api/ai/chat` returns `approval: { token, tool, arguments }` (`/api/ai/stream` sends an `approval` SSE event). The token is a time-limited `IDataProtector` payload of the exact call, so the browser can show the arguments but not change them. The client re-sends the same prompt with `decision: { token, approved }`; the server rebuilds `ToolApprovalRequestContent` + `ToolApprovalResponseContent` and `UseFunctionInvocation` runs or rejects the call. A forged or expired token is a 400.

Rules:
- Validate tool arguments like HTTP input (`Validator.ValidateObject`): a model is an untrusted caller.
- Mark data-changing tools `WritesData` so they need approval in chat; add delete tools only with that marker.
- `/mcp` is on in Development only; elsewhere it needs `Mcp:Enabled=true` **and** `Mcp:ApiKey` (bearer token, constant-time compare).
- Offline, `DeterministicFallbackChatClient` is a tiny planner ("list …" → `*_list`, "find <q>" → `*_search`, "add <title>" → `*_create`, held for approval), so the tool loop runs for real in tests and CI.

---

## 6. Core Pattern 5: Zero-Ops Local Vector Search (`TensorPrimitives.CosineSimilarity`) — scaffolded

Every slice ships `GET /api/<slice>/search?q=&top=` and a `<slice>_search` tool. `IEmbeddingGenerator` is the provider's model when `Ai:EmbeddingModel` is set, else `DeterministicEmbeddingGenerator` (offline feature hashing, honest lexical similarity). Item vectors are cached per `(id, version)`. There is no failover between the two generators, because vectors from different models don't compare. Past ~50K items, move to `Microsoft.Extensions.VectorData` with a sqlite-vec connector.

For small-to-medium apps (`< 50,000` documents), do **not** deploy an external vector database (Pinecone, Qdrant, pgvector). Store `float[]` embeddings in your local JSON/SQLite store and rank in-memory using hardware-accelerated SIMD `TensorPrimitives.CosineSimilarity` (`System.Numerics.Tensors`):

```csharp
using System.Numerics.Tensors;
using Microsoft.Extensions.AI;

public sealed record EmbeddedRecord<T>(T Item, float[] Vector);

public static IReadOnlyList<T> TopKSimilar<T>(
    ReadOnlySpan<float> queryVector,
    IEnumerable<EmbeddedRecord<T>> corpus,
    int k = 5)
{
    var scored = new List<(T Item, float Score)>();
    foreach (var entry in corpus)
    {
        float score = TensorPrimitives.CosineSimilarity(queryVector, entry.Vector);
        scored.Add((entry.Item, score));
    }

    return scored
        .OrderByDescending(x => x.Score)
        .Take(k)
        .Select(x => x.Item)
        .ToList();
}
```

---

## 7. GenAI Observability (OpenTelemetry) — scaffolded

The chat and embedding pipelines call `.UseOpenTelemetry()`, which emits `gen_ai.*` spans and metrics (model, tokens, `execute_tool <name>`, durations) following the OpenTelemetry GenAI semantic conventions. Prompts are not recorded by default. Export is opt-in: set `OTEL_EXPORTER_OTLP_ENDPOINT` and the app registers OpenTelemetry traces, metrics and logs with `UseOtlpExporter()`. For a local UI:

```powershell
docker run --rm -p 18888:18888 -p 4317:18889 mcr.microsoft.com/dotnet/aspire-dashboard:latest
$env:OTEL_EXPORTER_OTLP_ENDPOINT = 'http://localhost:4317'; ./vibe.ps1 run   # traces at http://localhost:18888
```

---

## 8. Core Pattern 6: Deterministic AI Unit Testing

Use [`.specify/templates/app/src/NovApp/Infrastructure/ResilientAiPipeline.cs`](../.specify/templates/app/src/NovApp/Infrastructure/ResilientAiPipeline.cs) (`DeterministicFallbackChatClient`) or a canned `IChatClient` stub in `xUnit` so `dotnet test` runs in `< 100ms` with zero network calls or API keys:

```csharp
[Fact]
public async Task AnalyzeAsync_WhenFallbackActive_ReturnsDeterministicResult()
{
    var chatClient = new DeterministicFallbackChatClient();
    var service = new AnalysisService(chatClient, NullLogger<AnalysisService>.Instance);

    var result = await service.AnalyzeAsync(new AnalysisRequest("Draft spec", "Ship MVP"));

    result.Summary.Should().NotBeNullOrWhiteSpace();
    result.ClarityScore.Should().BeInRange(0, 100);
}
```
