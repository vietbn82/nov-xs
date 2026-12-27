using System.ComponentModel.DataAnnotations;

namespace NovApp.Features.Sample;

/// <summary>Version starts at 1 and increments on every update; it is the item's ETag ("3") for If-Match.</summary>
/// <remarks>
/// To add a field: a nullable property here with a null default (rows saved before it load it as null), the same in
/// SaveSampleRequest with its validation, a line in Apply, and an entry in FIELDS in slice-sample.js. The API, the AI
/// and MCP tools, the UI and the field tests follow. `vibe slice &lt;Name&gt; -Fields "..."` writes all four.
/// </remarks>
public sealed record SampleItem(string Id, string Title, string Notes, DateTimeOffset CreatedAtUtc, DateTimeOffset UpdatedAtUtc, int Version = 1)
{
    /// <summary>Copies a create/update payload onto the item, trimmed: the one place that maps request fields.</summary>
    public SampleItem Apply(SaveSampleRequest request, DateTimeOffset now) => this with
    {
        Title = request.Title.Trim(),
        Notes = request.Notes?.Trim() ?? string.Empty,
        UpdatedAtUtc = now,
    };
}

/// <summary>A semantic search result: cosine similarity in [-1, 1], higher is closer.</summary>
public sealed record SampleHit(SampleItem Item, float Score);

/// <summary>Create/update payload. Validated by AddValidation() before the endpoint runs (400 problem+json), and by
/// RecordValidation in the AI/MCP create tool, whose JSON schema (types, limits, required) comes from this record.</summary>
public sealed record SaveSampleRequest([Required, StringLength(200)] string Title, [StringLength(2000)] string? Notes = null);