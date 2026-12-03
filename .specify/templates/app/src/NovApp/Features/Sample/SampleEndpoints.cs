using Microsoft.AspNetCore.Http.HttpResults;
using NovApp.Infrastructure;

namespace NovApp.Features.Sample;

public static class SampleEndpoints
{
    /// <summary>Slice services: a SQLite-backed store (rows tagged "sample") and the slice service.</summary>
    public static IServiceCollection AddSampleSlice(this IServiceCollection services) => services
        .AddSingleton<ISliceStore<SampleItem>>(sp => new SqliteSliceStore<SampleItem>(sp.GetRequiredService<ISqliteConnectionFactory>(), "sample"))
        .AddSingleton<SampleService>();

    public static IEndpointRouteBuilder MapSampleEndpoints(this IEndpointRouteBuilder app)
    {
        var group = app.MapGroup("/api/sample").WithTags("Sample").ProducesValidationProblem();

        group.MapGet("/", async (SampleService service, CancellationToken ct, int limit = 50) =>
            TypedResults.Ok(await service.GetAllAsync(Math.Clamp(limit, 1, 200), ct)));

        group.MapGet("/{id:length(32)}", async Task<Results<Ok<SampleItem>, NotFound>> (string id, SampleService service, CancellationToken ct) =>
            await service.GetAsync(id, ct) is { } item ? TypedResults.Ok(item) : TypedResults.NotFound());

        group.MapPost("/", async (SaveSampleRequest request, SampleService service, CancellationToken ct) =>
        {
            var created = await service.CreateAsync(request, ct);
            return TypedResults.Created("/api/sample/" + created.Id, created);
        });

        group.MapPut("/{id:length(32)}", async Task<Results<Ok<SampleItem>, NotFound>> (string id, SaveSampleRequest request, SampleService service, CancellationToken ct) =>
            await service.UpdateAsync(id, request, ct) is { } item ? TypedResults.Ok(item) : TypedResults.NotFound());

        group.MapDelete("/{id:length(32)}", async Task<Results<NoContent, NotFound>> (string id, SampleService service, CancellationToken ct) =>
            await service.DeleteAsync(id, ct) ? TypedResults.NoContent() : TypedResults.NotFound());

        return app;
    }
}