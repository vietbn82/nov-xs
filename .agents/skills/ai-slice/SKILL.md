---
name: ai-slice
description: >-
  Implements or upgrades an AI-powered vertical slice using Microsoft.Extensions.AI
  (IChatClient, Structured Outputs via GetResponseAsync<T>, the AG-UI agent endpoint,
  AIFunction tool calling exposed over MCP, or SIMD CosineSimilarity local vector search)
  with 100% deterministic offline fallback. Use when building LLM, chat, extraction,
  or semantic search features.
---

# AI-Slice: State-of-the-Art .NET 10 AI Feature Builder

Follow this workflow whenever adding AI capabilities to a Vertical Slice. Reference [docs/AI_ENGINEERING_BLUEPRINT.md](../../../docs/AI_ENGINEERING_BLUEPRINT.md) for code patterns.

## 1. Choose the Right AI Primitive

| Use Case | Required Pattern |
| :--- | :--- |
| **Classification, Scoring, Extraction** | `await chatClient.GetResponseAsync<TResponse>(prompt, ct)` with immutable `record` DTOs |
| **Interactive Chat / Agent** | The scaffolded AG-UI endpoint `POST /api/ai/agui` (`AGUI.Server`): add the slice's tools, don't add a new chat endpoint |
| **Non-agent progress / long-form stream** | `TypedResults.ServerSentEvents(...)` |
| **Querying Local App State from LLM** | `ChatOptions { Tools = [AIFunctionFactory.Create(...)] }` + `.UseFunctionInvocation()` |
| **Semantic Search (< 50K records)** | `IEmbeddingGenerator<string, Embedding<float>>` + `TensorPrimitives.CosineSimilarity` |

## 2. Enforce the 3 Non-Negotiable AI Guardrails

1. **Zero CLI Spawning**: Never call `Process.Start` to invoke external CLI tools for AI inference; always inject `IChatClient` or `IEmbeddingGenerator`.
2. **Mandatory Offline/Test Fallback**: Provider outages are handled once in `Program.cs` (`OrderedFailoverChatClient` falls back to `DeterministicFallbackChatClient` from [`.specify/templates/app/src/NovApp/Infrastructure/ResilientAiPipeline.cs`](../../../.specify/templates/app/src/NovApp/Infrastructure/ResilientAiPipeline.cs)); don't add per-slice `try`/`catch` around `IChatClient`. Detect a fallback answer with `response.ModelId == DeterministicFallbackChatClient.ModelId` and never store its placeholder output as real data; a slice only adds its own heuristic when that output isn't usable for the feature.
3. **Cancellation & Timeout Hygiene**: Forward `CancellationToken ct` from every Minimal API endpoint to `IChatClient`.

## 3. Connect a Real Model (optional)

The scaffold already wires failover: with `Ai:Model` empty every slice runs on `DeterministicFallbackChatClient`; set `Ai:Endpoint` + `Ai:Model` (key via `dotnet user-secrets set Ai:ApiKey <key>` or `Ai__ApiKey`) and the OpenAI-compatible provider answers first. Provider table: [AI blueprint §2](../../../docs/AI_ENGINEERING_BLUEPRINT.md). Never hardcode a key or commit it to `appsettings*.json`.

## 4. Expose the Feature as Tools (agent + MCP)

Register new operations as `AITool`s in the slice's `Add<Slice>Slice()` (see `SampleEndpoints.cs` in the golden app). That one registration serves the in-app assistant (function invocation) and external agents over MCP (`/mcp`). Name tools `<slice>_<verb>`, validate arguments with `Validator.ValidateObject`, mark every tool that changes data with `AdditionalProperties = { [AiEndpoints.WritesData] = true }` (the in-app agent then ends the run with an AG-UI interrupt for the user's Approve/Deny, and MCP clients see it as not read-only). MCP tools advertise an `outputSchema` and return structured content, so return `record`s, not preformatted strings. For external agents, also register an `McpServerResource` (`<slice>://items`) and an `McpServerPrompt` (`<slice>_review`) as the golden slice does. Slice endpoint groups call `.RequireAuthorization(Program.ApiPolicy)`. Semantic search (`<slice>_search`) and `gen_ai.*` OpenTelemetry are already wired.

## 5. Write Deterministic xUnit Tests

In `tests/<Project>.Tests/Features/<Slice>Tests.cs`:
- Test the structured output path using `DeterministicFallbackChatClient` or a canned `IChatClient` test double.
- Test the fallback path when the primary `IChatClient` throws an `HttpRequestException` or returns empty output.
