using System.Text.Json;
using AGUI.Abstractions;
using AGUI.Server;
using Microsoft.AspNetCore.Http.HttpResults;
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
public static class AiEndpoints
{
    public const string RateLimitPolicy = "ai";
    public const string TimeoutPolicy = "ai";

    /// <summary>AITool.AdditionalProperties key marking a tool that changes data (set it via AIFunctionFactoryOptions).</summary>
    public const string WritesData = "writes";

    /// <summary>Per-run caps on the thread the client sends back.</summary>
    public const int MaxMessages = 50, MaxMessageLength = 4000;

    private const string Instructions =
        "You are the assistant inside this app. Use the tools to read or add the app's data and never invent items. " +
        "Answer briefly.";

    // AG-UI types first, then Microsoft.Extensions.AI's (tool arguments, approval and interrupt contents).
    private static readonly JsonSerializerOptions AdapterJson = CreateAdapterJson();

    public static IEndpointRouteBuilder MapAiEndpoints(this IEndpointRouteBuilder app)
    {
        AITool[] tools = [.. app.ServiceProvider.GetServices<AITool>()
            .Select(t => t is AIFunction f && t.AdditionalProperties.ContainsKey(WritesData) ? new ApprovalRequiredAIFunction(f) : t)];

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
            // Resume entries become ToolApprovalRequest/ResponseContent pairs, so UseFunctionInvocation runs (or
            // rejects) the held call. The client owns the thread: an edited call is one the user could make anyway
            // through the same /api policy, so approval guards against the model acting alone, not against the user.
            var run = input.ToChatRequestContext(AdapterJson);
            if (Invalid(input, run.Messages) is { } error)
            {
                return TypedResults.ValidationProblem(new Dictionary<string, string[]> { ["messages"] = [error] });
            }

            run.Messages.RemoveAll(m => m.Role == ChatRole.System); // the server's instructions are the only system prompt
            run.Messages.Insert(0, new(ChatRole.System, Instructions));
            run.ChatOptions.Tools = [.. run.ChatOptions.Tools ?? [], .. tools]; // plus any client (frontend) tools
            var events = chat.GetStreamingResponseAsync(run.Messages, run.ChatOptions, ct).AsAGUIEventStreamAsync(run, ct)
                .Select(e => { e.RawEvent = null; return e; }); // the adapter echoes each whole update; ~3x the bytes
            return TypedResults.ServerSentEvents(events);
        });

        return app;
    }

    private static string? Invalid(RunAgentInput input, List<ChatMessage> messages)
    {
        if (messages.Count is 0 or > MaxMessages) return $"Send 1 to {MaxMessages} messages.";
        if (messages.Any(m => m.Text.Length > MaxMessageLength)) return $"Each message must be at most {MaxMessageLength} characters.";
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
