using System.Net;
using System.Net.Http.Json;
using System.Text.Json;

namespace NovApp.Tests.Infrastructure;

/// <summary>
/// A minimal AG-UI client for tests: POSTs a RunAgentInput to /api/ai/agui and parses the SSE `data:` lines into
/// events. Raw JSON on purpose, so the tests pin the wire format the browser and other AG-UI clients rely on.
/// </summary>
public static class AgUiTestClient
{
    public const string Endpoint = "/api/ai/agui";

    /// <summary>One user prompt after earlier (role, text) turns; resume answers a previous run's interrupts.</summary>
    public static Task<AgUiRun> RunAsync(
        HttpClient client, string prompt, IEnumerable<(string Role, string Text)>? history = null, object[]? resume = null,
        string? forwardedFor = null, CancellationToken ct = default) =>
        PostAsync(client, new
        {
            threadId = "thread-1",
            runId = Guid.NewGuid().ToString("N"),
            messages = (history ?? []).Append(("user", prompt))
                .Select((m, i) => new { id = $"m{i}", role = m.Item1, content = m.Item2 }),
            resume,
        }, forwardedFor, ct);

    public static async Task<AgUiRun> PostAsync(HttpClient client, object input, string? forwardedFor = null, CancellationToken ct = default)
    {
        using var request = new HttpRequestMessage(HttpMethod.Post, Endpoint) { Content = JsonContent.Create(input) };
        if (forwardedFor is not null) request.Headers.Add("X-Forwarded-For", forwardedFor);
        using var response = await client.SendAsync(request, ct);
        var body = await response.Content.ReadAsStringAsync(ct);
        var events = response.Content.Headers.ContentType?.MediaType == "text/event-stream"
            ? body.Replace("\r\n", "\n").Split("\n\n", StringSplitOptions.RemoveEmptyEntries)
                .Select(block => string.Join('\n', block.Split('\n').Where(l => l.StartsWith("data:")).Select(l => l[5..].TrimStart())))
                .Where(data => data.Length > 0)
                .Select(data => JsonDocument.Parse(data).RootElement.Clone())
                .ToList()
            : [];
        return new AgUiRun(response.StatusCode, response.Content.Headers.ContentType?.MediaType, events);
    }

    /// <summary>The resume entry that approves (or denies) an interrupted tool call.</summary>
    public static object Resume(AgUiRun interrupted, bool approved)
    {
        var interrupt = interrupted.Interrupts.Single();
        var toolCallId = interrupt.GetProperty("toolCallId").GetString();
        return new
        {
            interruptId = interrupt.GetProperty("id").GetString(),
            status = "resolved",
            payload = new
            {
                approved,
                toolCall = new
                {
                    callId = toolCallId,
                    name = interrupted.ToolCallName(toolCallId!),
                    arguments = interrupted.ToolCallArguments(toolCallId!),
                },
            },
        };
    }
}

public sealed record AgUiRun(HttpStatusCode Status, string? MediaType, List<JsonElement> Events)
{
    public IEnumerable<string> Types => Events.Select(e => e.GetProperty("type").GetString()!);

    public string Text => string.Concat(Of("TEXT_MESSAGE_CONTENT").Select(e => e.GetProperty("delta").GetString()));

    public IEnumerable<JsonElement> Of(string type) => Events.Where(e => e.GetProperty("type").GetString() == type);

    /// <summary>RUN_FINISHED outcome.interrupts, empty when the run finished normally.</summary>
    public IReadOnlyList<JsonElement> Interrupts =>
        Of("RUN_FINISHED").SingleOrDefault() is { ValueKind: JsonValueKind.Object } finished
        && finished.TryGetProperty("outcome", out var outcome)
        && outcome.TryGetProperty("interrupts", out var interrupts)
            ? [.. interrupts.EnumerateArray()]
            : [];

    /// <summary>usage[].model on RUN_FINISHED: the offline client reports DeterministicFallbackChatClient.ModelId.</summary>
    public IEnumerable<string> Models =>
        Of("RUN_FINISHED").SingleOrDefault() is { ValueKind: JsonValueKind.Object } finished && finished.TryGetProperty("usage", out var usage)
            ? usage.EnumerateArray().Select(u => u.TryGetProperty("model", out var m) ? m.GetString() ?? "" : "")
            : [];

    public string? ToolCallName(string toolCallId) =>
        Of("TOOL_CALL_START").FirstOrDefault(e => e.GetProperty("toolCallId").GetString() == toolCallId) is { ValueKind: JsonValueKind.Object } start
            ? start.GetProperty("toolCallName").GetString()
            : null;

    public JsonElement ToolCallArguments(string toolCallId) => JsonDocument.Parse(string.Concat(
        Of("TOOL_CALL_ARGS").Where(e => e.GetProperty("toolCallId").GetString() == toolCallId).Select(e => e.GetProperty("delta").GetString()))).RootElement.Clone();
}
