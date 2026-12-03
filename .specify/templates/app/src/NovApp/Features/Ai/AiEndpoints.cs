using System.ComponentModel.DataAnnotations;
using System.Runtime.CompilerServices;
using Microsoft.AspNetCore.Http.HttpResults;
using Microsoft.Extensions.AI;

namespace NovApp.Features.Ai;

/// <summary>One earlier turn of the conversation; the browser keeps the history, the server stays stateless.</summary>
public sealed record AiTurn([Required, RegularExpression("^(user|assistant)$")] string Role, [Required, StringLength(4000)] string Text);

public sealed record AiPromptRequest([Required, StringLength(4000)] string Prompt, [MaxLength(20)] IReadOnlyList<AiTurn>? History = null);

public sealed record AiChatResponse(string Reply);

/// <summary>
/// AI assistant endpoints: unary chat and SSE token stream, validated, rate limited and timed out per client.
/// The model may call every registered AITool (the slices' tools); UseFunctionInvocation in Program.cs runs the loop.
/// </summary>
public static class AiEndpoints
{
    public const string RateLimitPolicy = "ai";
    public const string TimeoutPolicy = "ai";

    private const string Instructions =
        "You are the assistant inside this app. Use the tools to read or add the app's data and never invent items. " +
        "Answer briefly.";

    public static IEndpointRouteBuilder MapAiEndpoints(this IEndpointRouteBuilder app)
    {
        var group = app.MapGroup("/api/ai")
            .WithTags("AI")
            .RequireRateLimiting(RateLimitPolicy)
            .ProducesValidationProblem()
            .ProducesProblem(StatusCodes.Status429TooManyRequests)
            .ProducesProblem(StatusCodes.Status504GatewayTimeout);
        group.WithRequestTimeout(TimeoutPolicy); // returns the non-generic builder, so it can't sit in the chain

        group.MapPost("/chat", async Task<Ok<AiChatResponse>> (AiPromptRequest request, IChatClient chat, IEnumerable<AITool> tools, CancellationToken ct) =>
        {
            var response = await chat.GetResponseAsync(Conversation(request), new ChatOptions { Tools = [.. tools] }, ct);
            return TypedResults.Ok(new AiChatResponse(response.Text));
        });

        group.MapPost("/stream", (AiPromptRequest request, IChatClient chat, IEnumerable<AITool> tools, CancellationToken ct) =>
            TypedResults.ServerSentEvents(StreamTokensAsync(request, chat, [.. tools], ct), eventType: "token"));

        return app;
    }

    private static List<ChatMessage> Conversation(AiPromptRequest request) =>
    [
        new(ChatRole.System, Instructions),
        .. (request.History ?? []).Select(turn => new ChatMessage(turn.Role == "assistant" ? ChatRole.Assistant : ChatRole.User, turn.Text)),
        new(ChatRole.User, request.Prompt),
    ];

    private static async IAsyncEnumerable<string> StreamTokensAsync(
        AiPromptRequest request,
        IChatClient chat,
        List<AITool> tools,
        [EnumeratorCancellation] CancellationToken ct)
    {
        await foreach (var update in chat.GetStreamingResponseAsync(Conversation(request), new ChatOptions { Tools = tools }, ct))
        {
            if (!string.IsNullOrEmpty(update.Text))
            {
                yield return update.Text;
            }
        }
    }
}
