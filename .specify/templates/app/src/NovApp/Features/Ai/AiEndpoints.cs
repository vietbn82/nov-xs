using System.ComponentModel.DataAnnotations;
using System.Net.ServerSentEvents;
using System.Runtime.CompilerServices;
using Microsoft.AspNetCore.Http.HttpResults;
using Microsoft.Extensions.AI;
using NovApp.Infrastructure;

namespace NovApp.Features.Ai;

/// <summary>One earlier turn of the conversation; the browser keeps the history, the server stays stateless.</summary>
public sealed record AiTurn([Required, RegularExpression("^(user|assistant)$")] string Role, [Required, StringLength(4000)] string Text);

public sealed record AiPromptRequest([Required, StringLength(4000)] string Prompt, [MaxLength(20)] IReadOnlyList<AiTurn>? History = null);

/// <summary>Fallback: the offline deterministic client answered (no provider configured, or it failed).</summary>
public sealed record AiChatResponse(string Reply, bool Fallback);

/// <summary>
/// AI assistant endpoints: unary chat and SSE token stream, validated, rate limited and timed out per client.
/// The model may call the registered AITools (the slices' tools); UseFunctionInvocation in Program.cs runs the loop.
/// Tools marked with <see cref="WritesData"/> are left out unless writeTools is on.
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

    public static IEndpointRouteBuilder MapAiEndpoints(this IEndpointRouteBuilder app, bool writeTools)
    {
        List<AITool> chatTools = [.. app.ServiceProvider.GetServices<AITool>()
            .Where(t => writeTools || !t.AdditionalProperties.ContainsKey(WritesData))];
        var group = app.MapGroup("/api/ai")
            .WithTags("AI")
            .RequireAuthorization(Program.ApiPolicy)
            .RequireRateLimiting(RateLimitPolicy)
            .ProducesValidationProblem()
            .ProducesProblem(StatusCodes.Status429TooManyRequests)
            .ProducesProblem(StatusCodes.Status504GatewayTimeout);
        group.WithRequestTimeout(TimeoutPolicy); // returns the non-generic builder, so it can't sit in the chain

        group.MapPost("/chat", async Task<Ok<AiChatResponse>> (AiPromptRequest request, IChatClient chat, CancellationToken ct) =>
        {
            var response = await chat.GetResponseAsync(Conversation(request), new ChatOptions { Tools = [.. chatTools] }, ct);
            return TypedResults.Ok(new AiChatResponse(response.Text, response.ModelId == DeterministicFallbackChatClient.ModelId));
        });

        group.MapPost("/stream", (AiPromptRequest request, IChatClient chat, CancellationToken ct) =>
            TypedResults.ServerSentEvents(StreamTokensAsync(request, chat, [.. chatTools], ct)));

        return app;
    }

    private static List<ChatMessage> Conversation(AiPromptRequest request) =>
    [
        new(ChatRole.System, Instructions),
        .. (request.History ?? []).Select(turn => new ChatMessage(turn.Role == "assistant" ? ChatRole.Assistant : ChatRole.User, turn.Text)),
        new(ChatRole.User, request.Prompt),
    ];

    // "token" events carry text; a final "fallback" event says the offline client answered.
    private static async IAsyncEnumerable<SseItem<string>> StreamTokensAsync(
        AiPromptRequest request,
        IChatClient chat,
        List<AITool> tools,
        [EnumeratorCancellation] CancellationToken ct)
    {
        var fallback = false;
        await foreach (var update in chat.GetStreamingResponseAsync(Conversation(request), new ChatOptions { Tools = tools }, ct))
        {
            fallback |= update.ModelId == DeterministicFallbackChatClient.ModelId;
            if (!string.IsNullOrEmpty(update.Text))
            {
                yield return new SseItem<string>(update.Text, "token");
            }
        }

        if (fallback)
        {
            yield return new SseItem<string>("offline", "fallback");
        }
    }
}
