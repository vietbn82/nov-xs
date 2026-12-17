using System.ComponentModel.DataAnnotations;
using Microsoft.AspNetCore.Http.HttpResults;
using Microsoft.AspNetCore.Mvc;
using System.Text.Json;
using Microsoft.Extensions.AI;
using ModelContextProtocol.Server;
using NovApp.Features.Ai;
using NovApp.Infrastructure;

namespace NovApp.Features.Sample;

public static class SampleEndpoints
{
    /// <summary>
    /// Slice services: a SQLite-backed store (rows tagged "sample"), the slice service, and the slice's AI tools.
    /// The tools are registered once as AITool and used twice: by the in-app assistant (function invocation)
    /// and by external agents over MCP (/mcp).
    /// </summary>
    public static IServiceCollection AddSampleSlice(this IServiceCollection services) => services
        .AddSingleton<ISliceStore<SampleItem>>(sp => new SqliteSliceStore<SampleItem>(sp.GetRequiredService<ISqliteConnectionFactory>(), "sample"))
        .AddSingleton<SampleService>()
        .AddSingleton<AITool>(sp => AIFunctionFactory.Create(
            (int limit = 20, CancellationToken ct = default) => sp.GetRequiredService<SampleService>().GetAllAsync(Math.Clamp(limit, 1, 50), ct),
            "sample_list",
            "Lists the most recently updated Sample items (id, title, notes, version)."))
        .AddSingleton<AITool>(sp => AIFunctionFactory.Create(
            (string query, int top = 5, CancellationToken ct = default) => sp.GetRequiredService<SampleService>().SearchAsync(query, Math.Clamp(top, 1, 20), ct),
            "sample_search",
            "Finds Sample items by meaning (semantic search), best match first, with a similarity score."))
        // ponytail: no delete tool on purpose; wrap one in ApprovalRequiredAIFunction if agents must delete.
        .AddSingleton<AITool>(sp => AIFunctionFactory.Create(
            (string title, string? notes = null, CancellationToken ct = default) =>
            {
                // Tool arguments come from a model: validate exactly like the HTTP endpoint does.
                var request = new SaveSampleRequest(title, notes);
                Validator.ValidateObject(request, new ValidationContext(request), validateAllProperties: true);
                return sp.GetRequiredService<SampleService>().CreateAsync(request, ct);
            },
            new AIFunctionFactoryOptions
            {
                Name = "sample_create",
                Description = "Creates a Sample item. title: up to 200 characters; notes: optional, up to 2000 characters.",
                AdditionalProperties = new Dictionary<string, object?> { [AiEndpoints.WritesData] = true }, // chat asks the user first
            }))
        // MCP extras for external agents: the latest items as a resource, and a ready-made prompt (a slash command in Claude Code).
        .AddSingleton(sp => McpServerResource.Create(
            async (CancellationToken ct) => JsonSerializer.Serialize(await sp.GetRequiredService<SampleService>().GetAllAsync(50, ct), JsonSerializerOptions.Web),
            new McpServerResourceCreateOptions { UriTemplate = "sample://items", Name = "sample_items", MimeType = "application/json", Description = "The 50 most recently updated Sample items." }))
        .AddSingleton(_ => McpServerPrompt.Create(
            () => "Call sample_list, summarise the Sample items in a few bullets, then suggest the next 3 actions.",
            new McpServerPromptCreateOptions { Name = "sample_review", Description = "Review the Sample items and suggest next actions." }));

    public static IEndpointRouteBuilder MapSampleEndpoints(this IEndpointRouteBuilder app)
    {
        var group = app.MapGroup("/api/sample").WithTags("Sample").RequireAuthorization(Program.ApiPolicy).ProducesValidationProblem().ProducesProblem(StatusCodes.Status412PreconditionFailed);

        group.MapGet("/", async (SampleService service, CancellationToken ct, int limit = 50) =>
            TypedResults.Ok(await service.GetAllAsync(Math.Clamp(limit, 1, 200), ct)));

        group.MapGet("/search", async ([Required, StringLength(500)] string q, SampleService service, CancellationToken ct, int top = 5) =>
            TypedResults.Ok(await service.SearchAsync(q, Math.Clamp(top, 1, 20), ct)));

        group.MapGet("/{id:length(32)}", async Task<Results<Ok<SampleItem>, NotFound>> (string id, HttpResponse response, SampleService service, CancellationToken ct) =>
        {
            if (await service.GetAsync(id, ct) is not { } item) return TypedResults.NotFound();
            response.Headers.ETag = ETag(item);
            return TypedResults.Ok(item);
        });

        group.MapPost("/", async (SaveSampleRequest request, SampleService service, CancellationToken ct) =>
        {
            var created = await service.CreateAsync(request, ct);
            return TypedResults.Created("/api/sample/" + created.Id, created);
        });

        // If-Match is optional: send the ETag to get 412 instead of overwriting someone else's change.
        group.MapPut("/{id:length(32)}", async Task<Results<Ok<SampleItem>, NotFound, ProblemHttpResult>> (
            string id, SaveSampleRequest request, [FromHeader(Name = "If-Match")] string? ifMatch, HttpResponse response, SampleService service, CancellationToken ct) =>
        {
            var (item, stale) = await service.UpdateAsync(id, request, ExpectedVersion(ifMatch), ct);
            if (stale) return Stale();
            if (item is null) return TypedResults.NotFound();
            response.Headers.ETag = ETag(item);
            return TypedResults.Ok(item);
        });

        group.MapDelete("/{id:length(32)}", async Task<Results<NoContent, NotFound, ProblemHttpResult>> (
            string id, [FromHeader(Name = "If-Match")] string? ifMatch, SampleService service, CancellationToken ct) =>
        {
            var (deleted, stale) = await service.DeleteAsync(id, ExpectedVersion(ifMatch), ct);
            return stale ? Stale() : deleted ? TypedResults.NoContent() : TypedResults.NotFound();
        });

        return app;
    }

    private static string ETag(SampleItem item) => $"\"{item.Version}\"";

    // "3" -> 3; absent or * -> null (no check); weak W/"3" or anything else -> -1 (never matches, so 412):
    // If-Match uses strong comparison (RFC 9110 13.1.1), so a weak tag can never prove the version.
    private static int? ExpectedVersion(string? ifMatch) => ifMatch?.Trim() switch
    {
        null or "" or "*" => null,
        var tag when tag.StartsWith("W/", StringComparison.Ordinal) => -1,
        var tag => int.TryParse(tag.Trim('"'), out var v) ? v : -1,
    };

    private static ProblemHttpResult Stale() =>
        TypedResults.Problem(statusCode: StatusCodes.Status412PreconditionFailed, title: "Item changed since you loaded it", detail: "Reload it and apply your edit again.");
}