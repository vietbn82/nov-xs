# State-of-the-Art AI Engineering Blueprint (.NET 10 LTS + Native Web)

> **Philosophy:** *Provider-Agnostic Abstractions – Open Protocols (AG-UI to the user, MCP to other agents) – Deterministic Structured Outputs – SIMD Local Vector Search – 100% Offline/Test Resilience.*  
> Standardized blueprint for building production-grade AI capabilities inside small-to-medium .NET 10 applications without vendor lock-in or brittle prompt parsing.

---

## 1. Reference AI Architecture

```text
┌──────────────────────────────────────────────────────────────────────┐
│  Users: <app-ai-assistant> or any AG-UI client (CopilotKit, .NET)    │
│  External agents: Claude Code / Copilot / any MCP client ── /mcp     │
└──────────────────────────────────┬───────────────────────────────────┘
                                   │ POST /api/ai/agui (AG-UI events over SSE) · MCP tools/call
┌──────────────────────────────────▼───────────────────────────────────┐
│  AGUI.Server adapter ➔ ServerSentEvents<BaseEvent> | MCP server      │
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
| OpenAI | *(empty = `https://api.openai.com/v1`)* | `gpt-5-mini` |
| Microsoft Foundry / Azure OpenAI | `https://<resource>.openai.azure.com/openai/v1/` | your deployment name |
| Ollama (local) | `http://localhost:11434/v1` | `gpt-oss:20b` |

`Microsoft.Extensions.AI` 11.x targets .NET 10, so the app stays on the .NET 10 LTS runtime while taking the current AI libraries. Tool approvals are stable in 11.x; `OrderedFailoverChatClient` is still experimental (`MEAI001`, suppressed at its one call site in `Program.cs`).

Keep the key out of `appsettings.json`: `dotnet user-secrets set Ai:ApiKey <key>` (Development) or the `Ai__ApiKey` environment variable. `Ai:Model` without a key refuses to start unless `Ai:Endpoint` points at a keyless local server (Ollama).

Fallback answers are marked, never silent: every response and stream update from the deterministic client carries `ModelId == DeterministicFallbackChatClient.ModelId`. It also reports zero-token usage, so the AG-UI endpoint ends the run with `RUN_FINISHED.usage[].model == "offline-v1"`, and the assistant shows "Answered offline".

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

## 4. Core Pattern 3: The Agent Speaks AG-UI (open agent-to-UI protocol) — scaffolded

The in-app agent is one endpoint, `POST /api/ai/agui`, that speaks [AG-UI](https://docs.ag-ui.com): the client posts a `RunAgentInput` (`threadId`, `runId`, `messages`, optional `tools` and `resume`) and reads Server-Sent Events. Any AG-UI client works: the scaffold's `<app-ai-assistant>` (about 60 lines of SSE parsing), CopilotKit, or `AGUIChatClient` from `AGUI.Client`, which is an `IChatClient`, from .NET. The [`AGUI.Server`](https://www.nuget.org/packages/AGUI.Server) adapter maps Microsoft.Extensions.AI to AG-UI in both directions ([`AiEndpoints.cs`](../.specify/templates/app/src/NovApp/Features/Ai/AiEndpoints.cs)):

```csharp
group.MapPost("/agui", Results<ServerSentEventsResult<BaseEvent>, ValidationProblem> (RunAgentInput input, IChatClient chat, CancellationToken ct) =>
{
    var run = input.ToChatRequestContext(AdapterJson);           // AG-UI messages + resume -> ChatMessage list
    if (Invalid(input, run.Messages) is { } error) return TypedResults.ValidationProblem(...);
    run.Messages.Insert(0, new(ChatRole.System, Instructions));  // client system messages are dropped first
    run.ChatOptions.Tools = [.. run.ChatOptions.Tools ?? [], .. tools];
    var events = chat.GetStreamingResponseAsync(run.Messages, run.ChatOptions, ct).AsAGUIEventStreamAsync(run, ct);
    return TypedResults.ServerSentEvents(events);
});
```

| Event | Meaning |
| :--- | :--- |
| `RUN_STARTED` → `RUN_FINISHED` | one run; `RUN_FINISHED.outcome` is `success` or `interrupt`, and `usage[]` names the model per token count |
| `TEXT_MESSAGE_START` / `_CONTENT` / `_END` | the reply, streamed as `delta`s under one `messageId` |
| `TOOL_CALL_START` / `_ARGS` / `_END` / `_RESULT` | tool calls the server ran (or holds for approval) |
| `RUN_ERROR` | the run failed after streaming started (HTTP errors such as 400, 429 and 504 come before any event) |

Validation: 1 to `AiEndpoints.MaxMessages` (50) messages of at most 4000 characters each, and a new run must end with the user's prompt. Client `system` messages are dropped, so the server's instructions stay the only system prompt. For non-agent progress streams, plain `TypedResults.ServerSentEvents(...)` is still the right tool.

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
| In-app agent (`/api/ai/agui`, AG-UI) | `ChatOptions { Tools = ... }`; `UseFunctionInvocation()` (max 5 iterations) runs the calls. Tools marked `AdditionalProperties[AiEndpoints.WritesData]` are wrapped in `ApprovalRequiredAIFunction`: the run ends with an interrupt and the user approves or denies (below) |
| External agents over **MCP** (`/mcp`, stateless Streamable HTTP, spec 2026-07-28, `ModelContextProtocol.AspNetCore` 2.5) | every `AIFunction` becomes an `McpServerTool` with an `outputSchema` and structured results (`UseStructuredContent`) and a `ReadOnly` hint unless it writes, plus each slice's `<slice>://items` resource and `<slice>_review` prompt; `claude mcp add --transport http myapp http://localhost:<port>/mcp` |

**Human in the loop (AG-UI interrupts).** When the loop stops on a write tool, the run streams the proposed call (`TOOL_CALL_START/ARGS/END`) and finishes with `RUN_FINISHED { outcome: { type: "interrupt", interrupts: [{ id, reason: "tool_call", toolCallId }] } }`. The client answers with a new run on the same thread: the same messages plus `resume: [{ interruptId, status: "resolved", payload: { approved, toolCall: { callId, name, arguments } } }]`. The adapter turns that into `ToolApprovalRequestContent` + `ToolApprovalResponseContent`, and `UseFunctionInvocation` runs or rejects the call. One answer must cover every open interrupt. Trust model: the client owns the thread, so an edited call is one the user could make anyway through the same `/api` policy. Approval stops the model from acting alone; it is not a boundary against the user.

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
