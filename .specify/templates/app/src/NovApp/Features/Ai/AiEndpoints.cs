using System.ComponentModel.DataAnnotations;
using System.Net.ServerSentEvents;
using System.Runtime.CompilerServices;
using System.Security.Cryptography;
using System.Text.Json;
using Microsoft.AspNetCore.DataProtection;
using Microsoft.AspNetCore.Http.HttpResults;
using Microsoft.Extensions.AI;
using NovApp.Infrastructure;

// ponytail: ApprovalRequiredAIFunction and the tool-approval contents are [Experimental] (MEAI001) in
// Microsoft.Extensions.AI 10.11; the package is pinned, re-check this file when bumping it.
#pragma warning disable MEAI001

namespace NovApp.Features.Ai;

/// <summary>One earlier turn of the conversation; the browser keeps the history, the server stays stateless.</summary>
public sealed record AiTurn([Required, RegularExpression("^(user|assistant)$")] string Role, [Required, StringLength(4000)] string Text);

/// <summary>The user's answer to an <see cref="AiApproval"/>: its token, unchanged, and yes or no.</summary>
public sealed record AiDecision([Required, StringLength(8000)] string Token, bool Approved);

public sealed record AiPromptRequest(
    [Required, StringLength(4000)] string Prompt,
    [MaxLength(20)] IReadOnlyList<AiTurn>? History = null,
    AiDecision? Decision = null);

/// <summary>A data-changing tool call waiting for the user. Token is server-signed: the arguments are for display only.</summary>
public sealed record AiApproval(string Token, string Tool, IDictionary<string, object?>? Arguments);

/// <summary>Fallback: the offline deterministic client answered (no provider configured, or it failed).</summary>
public sealed record AiChatResponse(string Reply, bool Fallback, AiApproval? Approval = null);

/// <summary>
/// AI assistant endpoints: unary chat and SSE token stream, validated, rate limited and timed out per client.
/// The model may call every registered AITool (the slices' tools); UseFunctionInvocation in Program.cs runs the loop.
/// Tools marked with <see cref="WritesData"/> need the user's approval: the loop stops, the client gets an
/// <see cref="AiApproval"/>, and the call runs only when the same prompt comes back with an approving <see cref="AiDecision"/>.
/// </summary>
public static class AiEndpoints
{
    public const string RateLimitPolicy = "ai";
    public const string TimeoutPolicy = "ai";

    /// <summary>AITool.AdditionalProperties key marking a tool that changes data (set it via AIFunctionFactoryOptions).</summary>
    public const string WritesData = "writes";

    private const string Instructions =
        "You are the assistant inside this app. Use the tools to read or add the app's data and never invent items. " +
        "Answer briefly.";

    private static readonly TimeSpan ApprovalLifetime = TimeSpan.FromMinutes(10);

    public static IEndpointRouteBuilder MapAiEndpoints(this IEndpointRouteBuilder app)
    {
        List<AITool> chatTools = [.. app.ServiceProvider.GetServices<AITool>()
            .Select(t => t is AIFunction f && t.AdditionalProperties.ContainsKey(WritesData) ? new ApprovalRequiredAIFunction(f) : t)];
        var needsApproval = chatTools.OfType<ApprovalRequiredAIFunction>().Select(t => t.Name).ToHashSet();
        var protector = app.ServiceProvider.GetRequiredService<IDataProtectionProvider>()
            .CreateProtector("NovApp.AiApproval").ToTimeLimitedDataProtector();

        var group = app.MapGroup("/api/ai")
            .WithTags("AI")
            .RequireAuthorization(Program.ApiPolicy)
            .RequireRateLimiting(RateLimitPolicy)
            .ProducesValidationProblem()
            .ProducesProblem(StatusCodes.Status429TooManyRequests)
            .ProducesProblem(StatusCodes.Status504GatewayTimeout);
        group.WithRequestTimeout(TimeoutPolicy); // returns the non-generic builder, so it can't sit in the chain

        group.MapPost("/chat", async Task<Results<Ok<AiChatResponse>, ValidationProblem>> (AiPromptRequest request, IChatClient chat, CancellationToken ct) =>
        {
            if (Conversation(request, protector, needsApproval) is not { } messages) return InvalidDecision();
            var response = await chat.GetResponseAsync(messages, new ChatOptions { Tools = [.. chatTools] }, ct);
            var pending = response.Messages.SelectMany(m => m.Contents).OfType<ToolApprovalRequestContent>().FirstOrDefault();
            return TypedResults.Ok(new AiChatResponse(
                response.Text, response.ModelId == DeterministicFallbackChatClient.ModelId, pending is null ? null : Approval(pending, protector)));
        });

        group.MapPost("/stream", Results<ServerSentEventsResult<string>, ValidationProblem> (AiPromptRequest request, IChatClient chat, CancellationToken ct) =>
            Conversation(request, protector, needsApproval) is { } messages
                ? TypedResults.ServerSentEvents(StreamAsync(messages, chat, [.. chatTools], protector, ct))
                : InvalidDecision());

        return app;
    }

    // System prompt + history + prompt; with a decision, also the approval request it answers and the answer itself,
    // so UseFunctionInvocation runs (or rejects) exactly the call the server signed. Null = forged or expired token.
    private static List<ChatMessage>? Conversation(AiPromptRequest request, ITimeLimitedDataProtector protector, HashSet<string> needsApproval)
    {
        List<ChatMessage> messages =
        [
            new(ChatRole.System, Instructions),
            .. (request.History ?? []).Select(turn => new ChatMessage(turn.Role == "assistant" ? ChatRole.Assistant : ChatRole.User, turn.Text)),
            new(ChatRole.User, request.Prompt),
        ];
        if (request.Decision is not { } decision) return messages;

        PendingCall? call;
        try { call = JsonSerializer.Deserialize<PendingCall>(protector.Unprotect(decision.Token)); }
        catch (CryptographicException) { return null; }
        if (call is null || !needsApproval.Contains(call.Name)) return null;

        var toolCall = new FunctionCallContent(call.CallId, call.Name, call.Arguments);
        messages.Add(new(ChatRole.Assistant, [new ToolApprovalRequestContent(call.RequestId, toolCall)]));
        messages.Add(new(ChatRole.User, [new ToolApprovalResponseContent(call.RequestId, decision.Approved, toolCall)]));
        return messages;
    }

    // ponytail: one approval per turn (the first); a token replayed within ApprovalLifetime repeats the write.
    // Store used request ids if that matters for a slice.
    private static AiApproval Approval(ToolApprovalRequestContent pending, ITimeLimitedDataProtector protector)
    {
        var call = (FunctionCallContent)pending.ToolCall;
        var token = protector.Protect(JsonSerializer.Serialize(new PendingCall(pending.RequestId, call.CallId, call.Name, call.Arguments)), ApprovalLifetime);
        return new AiApproval(token, call.Name, call.Arguments);
    }

    private static ValidationProblem InvalidDecision() => TypedResults.ValidationProblem(
        new Dictionary<string, string[]> { ["decision"] = ["This approval is invalid or expired. Ask again."] });

    // "token" events carry text; "approval" carries an AiApproval (JSON); a final "fallback" says the offline client answered.
    private static async IAsyncEnumerable<SseItem<string>> StreamAsync(
        List<ChatMessage> messages,
        IChatClient chat,
        List<AITool> tools,
        ITimeLimitedDataProtector protector,
        [EnumeratorCancellation] CancellationToken ct)
    {
        var fallback = false;
        await foreach (var update in chat.GetStreamingResponseAsync(messages, new ChatOptions { Tools = tools }, ct))
        {
            fallback |= update.ModelId == DeterministicFallbackChatClient.ModelId;
            if (!string.IsNullOrEmpty(update.Text))
            {
                yield return new SseItem<string>(update.Text, "token");
            }

            if (update.Contents.OfType<ToolApprovalRequestContent>().FirstOrDefault() is { } pending)
            {
                yield return new SseItem<string>(JsonSerializer.Serialize(Approval(pending, protector), JsonSerializerOptions.Web), "approval");
            }
        }

        if (fallback)
        {
            yield return new SseItem<string>("offline", "fallback");
        }
    }

    private sealed record PendingCall(string RequestId, string CallId, string Name, IDictionary<string, object?>? Arguments);
}
