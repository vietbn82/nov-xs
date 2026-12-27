using System.Text.Json;
using AGUI.Abstractions;
using AGUI.Server;
using Microsoft.AspNetCore.Http.HttpResults;
using Microsoft.AspNetCore.Mvc;
using Microsoft.Extensions.AI;

namespace NovApp.Features.Ai;

/// <summary>
/// The in-app agent over AG-UI (https://docs.ag-ui.com), the open agent-to-UI protocol: POST a RunAgentInput to
/// /api/ai/agui and read Server-Sent Events (RUN_STARTED, TEXT_MESSAGE_*, TOOL_CALL_*, then RUN_FINISHED or RUN_ERROR).
/// The client keeps the thread and sends it back each run, so the server stays stateless. Any AG-UI client works:
/// app-ai-assistant.js, CopilotKit, or AGUI.Client's AGUIChatClient (an IChatClient) from .NET.
/// The model may call every registered AITool (the slices' tools); UseFunctionInvocation in Program.cs runs the loop.
/// Tools marked <see cref="WritesData"/> need the user's approval: the run finishes with an AG-UI interrupt, and the
/// call runs only when the client starts a new run that resumes it with { approved: true }.
/// </summary>
public static partial class AiEndpoints
{
    public const string RateLimitPolicy = "ai";
    public const string TimeoutPolicy = "ai";

    /// <summary>AITool.AdditionalProperties key marking a tool that changes data (set it via AIFunctionFactoryOptions).</summary>
    public const string WritesData = "writes";

    /// <summary>Per-run caps on the thread the client sends back: message count, text per message, and everything
    /// (text, tool calls and results, media) per run, so a client cannot run up a paid provider's bill.</summary>
    public const int MaxMessages = 50, MaxMessageLength = 4000, MaxRunCharacters = 250_000;

    /// <summary>Request body cap for a run (bytes): parsing stops here, long before Kestrel's 30 MB default.</summary>
    public const int MaxRequestBytes = 1024 * 1024;

    private const string Instructions =
        "You are the assistant inside this app. Use the tools to read or add the app's data and never invent items. " +
        "Answer briefly.";

    // AG-UI types first, then Microsoft.Extensions.AI's (tool arguments, approval and interrupt contents).
    private static readonly JsonSerializerOptions AdapterJson = CreateAdapterJson();

    public static IEndpointRouteBuilder MapAiEndpoints(this IEndpointRouteBuilder app)
    {
        AITool[] tools = [.. app.ServiceProvider.GetServices<AITool>()
            .Select(t => t is AIFunction f && t.AdditionalProperties.ContainsKey(WritesData) ? new ApprovalRequiredAIFunction(f) : t)];
        var log = app.ServiceProvider.GetRequiredService<ILoggerFactory>().CreateLogger(typeof(AiEndpoints).FullName!);

        var group = app.MapGroup("/api/ai")
            .WithTags("AI")
            .RequireAuthorization(Program.ApiPolicy)
            .RequireRateLimiting(RateLimitPolicy)
            .ProducesValidationProblem()
            .ProducesProblem(StatusCodes.Status429TooManyRequests)
            .ProducesProblem(StatusCodes.Status504GatewayTimeout);
        group.WithRequestTimeout(TimeoutPolicy); // returns the non-generic builder, so it can't sit in the chain

        // Offline answers carry usage[].model == DeterministicFallbackChatClient.ModelId on RUN_FINISHED.
        group.MapPost("/agui", Results<ServerSentEventsResult<BaseEvent>, ValidationProblem> (RunAgentInput input, IChatClient chat, CancellationToken ct) =>
        {
            // Client (frontend) tools are refused: with any declared, AGUI.Server 1.0.1 may approve the server's held
            // calls by itself as a "continuation", which would override the user's Deny.
            if (input.Tools is { Count: > 0 }) return Rejected("tools", "Client-side tools are not supported; the app's own tools are always available.");

            // Resume entries become ToolApprovalRequest/ResponseContent pairs, so UseFunctionInvocation runs (or
            // rejects) the held call. The client owns the thread: an edited call is one the user could make anyway
            // through the same /api policy, so approval guards against the model acting alone, not against the user.
            ChatRequestContext run;
            try
            {
                run = input.ToChatRequestContext(AdapterJson);
            }
            catch (Exception e) when (e is InvalidOperationException or JsonException or NotSupportedException or FormatException)
            {
                return Rejected("messages", "A message has an unsupported role or malformed tool call arguments.");
            }

            if (Invalid(input, run.Messages) is { } error) return Rejected("messages", error);
            EnforceUserDecisions(input, run.Messages);

            // Audit trail: who decided what about which held call. Ids and tool names only, never prompts or arguments.
            LogRun(log, input.RunId, input.ThreadId, run.Messages.Count, input.Resume?.Count ?? 0);
            if (input.Resume is { Count: > 0 })
            {
                foreach (var decision in run.Messages.SelectMany(m => m.Contents).OfType<ToolApprovalResponseContent>())
                {
                    LogDecision(log, (decision.ToolCall as FunctionCallContent)?.Name ?? "unknown", decision.ToolCall.CallId, decision.Approved);
                }
            }

            // The server's instructions are the only system-level prompt: client system and developer messages go.
            run.Messages.RemoveAll(m => m.Role != ChatRole.User && m.Role != ChatRole.Assistant && m.Role != ChatRole.Tool);
            run.Messages.Insert(0, new(ChatRole.System, Instructions));
            run.ChatOptions.Tools = tools;
            var events = chat.GetStreamingResponseAsync(run.Messages, run.ChatOptions, ct).AsAGUIEventStreamAsync(run, ct)
                .Select(e => { e.RawEvent = null; return e; }); // the adapter echoes each whole update; ~3x the bytes
            return TypedResults.ServerSentEvents(events);
        }).WithMetadata(new RequestSizeLimitAttribute(MaxRequestBytes));

        return app;
    }

    [LoggerMessage(Level = LogLevel.Information, Message = "AG-UI run {RunId} on thread {ThreadId}: {MessageCount} messages, {ResumeCount} resumed interrupts")]
    private static partial void LogRun(ILogger logger, string runId, string threadId, int messageCount, int resumeCount);

    [LoggerMessage(Level = LogLevel.Information, Message = "Tool call {ToolName} ({CallId}) approved by the user: {Approved}")]
    private static partial void LogDecision(ILogger logger, string toolName, string callId, bool approved);

    private static ValidationProblem Rejected(string field, string error) =>
        TypedResults.ValidationProblem(new Dictionary<string, string[]> { [field] = [error] });

    /// <summary>
    /// A held call runs only if this run's resume entries approve that call id; any other approval in the thread
    /// (sent by the client or added by the adapter) becomes a denial.
    /// </summary>
    public static void EnforceUserDecisions(RunAgentInput input, List<ChatMessage> messages)
    {
        var approved = (input.Resume ?? [])
            .Select(r => r.Payload is { ValueKind: JsonValueKind.Object } p && p.TryGetProperty("approved", out var a) && a.ValueKind == JsonValueKind.True
                && p.TryGetProperty("toolCall", out var call) && call.ValueKind == JsonValueKind.Object
                && call.TryGetProperty("callId", out var id) && id.ValueKind == JsonValueKind.String ? id.GetString() : null)
            .OfType<string>()
            .ToHashSet(StringComparer.Ordinal);
        foreach (var contents in messages.Select(m => m.Contents))
        {
            for (var i = 0; i < contents.Count; i++)
            {
                if (contents[i] is ToolApprovalResponseContent { Approved: true } answer && !approved.Contains(answer.ToolCall.CallId))
                {
                    contents[i] = new ToolApprovalResponseContent(answer.RequestId, approved: false, answer.ToolCall) { Reason = "The user did not approve this call." };
                }
            }
        }
    }

    private static string? Invalid(RunAgentInput input, List<ChatMessage> messages)
    {
        if (messages.Count is 0 or > MaxMessages) return $"Send 1 to {MaxMessages} messages.";
        if (messages.Any(m => m.Text.Length > MaxMessageLength)) return $"Each message must be at most {MaxMessageLength} characters.";
        if (messages.Sum(m => (long)JsonSerializer.Serialize(m.Contents, AdapterJson).Length) > MaxRunCharacters)
        {
            return $"The thread is too long: at most {MaxRunCharacters} characters per run, tool calls and results included.";
        }

        // A new run ends with the user's prompt; a resume run ends with the approval pair the adapter appended.
        if (input.Resume is { Count: > 0 }) return null;
        return messages[^1].Role == ChatRole.User && !string.IsNullOrWhiteSpace(messages[^1].Text)
            ? null
            : "The last message must be the user's prompt.";
    }

    private static JsonSerializerOptions CreateAdapterJson()
    {
        var options = new JsonSerializerOptions(JsonSerializerDefaults.Web);
        options.TypeInfoResolverChain.Add(AGUIJsonUtilities.DefaultTypeInfoResolver);
        options.TypeInfoResolverChain.Add(AIJsonUtilities.DefaultOptions.TypeInfoResolver!);
        AGUIJsonUtilities.RegisterInterruptContentTypes(options);
        options.MakeReadOnly();
        return options;
    }
}
