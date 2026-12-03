using System.ComponentModel.DataAnnotations;

namespace NovApp.Features.Sample;

/// <summary>Version starts at 1 and increments on every update; it is the item's ETag ("3") for If-Match.</summary>
public sealed record SampleItem(string Id, string Title, string Notes, DateTimeOffset CreatedAtUtc, DateTimeOffset UpdatedAtUtc, int Version = 1);

/// <summary>A semantic search result: cosine similarity in [-1, 1], higher is closer.</summary>
public sealed record SampleHit(SampleItem Item, float Score);

/// <summary>Create/update payload. Validated by AddValidation() before the endpoint runs (400 problem+json).</summary>
public sealed record SaveSampleRequest([Required, StringLength(200)] string Title, [StringLength(2000)] string? Notes = null);