using System.ComponentModel.DataAnnotations;
using System.Runtime.CompilerServices;
using Microsoft.AspNetCore.Http.HttpResults;
using Microsoft.Extensions.AI;

namespace NovApp.Features.Ai;

public sealed record AiPromptRequest([Required, StringLength(4000)] string Prompt);

public sealed record AiChatResponse(string Reply);

/// <summary>AI assistant endpoints: unary chat and SSE token stream, validated and rate limited per client.</summary>
public static class AiEndpoints
{
    public const string RateLimitPolicy = "ai";
    public const string TimeoutPolicy = "ai";

    public static IEndpointRouteBuilder MapAiEndpoints(this IEndpointRouteBuilder app)
    {
        var group = app.MapGroup("/api/ai")
            .WithTags("AI")
            .RequireRateLimiting(RateLimitPolicy)
            .ProducesValidationProblem()
            .ProducesProblem(StatusCodes.Status429TooManyRequests)
            .ProducesProblem(StatusCodes.Status504GatewayTimeout);
        group.WithRequestTimeout(TimeoutPolicy); // returns the non-generic builder, so it can't sit in the chain

        group.MapPost("/chat", async Task<Ok<AiChatResponse>> (AiPromptRequest request, IChatClient chat, CancellationToken ct) =>
        {
            var response = await chat.GetResponseAsync(request.Prompt, cancellationToken: ct);
            return TypedResults.Ok(new AiChatResponse(response.Text));
        });

        group.MapPost("/stream", (AiPromptRequest request, IChatClient chat, CancellationToken ct) =>
            TypedResults.ServerSentEvents(StreamTokensAsync(request.Prompt, chat, ct), eventType: "token"));

        return app;
    }

    private static async IAsyncEnumerable<string> StreamTokensAsync(
        string prompt,
        IChatClient chat,
        [EnumeratorCancellation] CancellationToken ct)
    {
        await foreach (var update in chat.GetStreamingResponseAsync(prompt, cancellationToken: ct))
        {
            if (!string.IsNullOrEmpty(update.Text))
            {
                yield return update.Text;
            }
        }
    }
}
