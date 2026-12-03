using System.ComponentModel.DataAnnotations;

namespace NovApp.Features.Sample;

public sealed record SampleItem(string Id, string Title, string Notes, DateTimeOffset CreatedAtUtc, DateTimeOffset UpdatedAtUtc);

/// <summary>Create/update payload. Validated by AddValidation() before the endpoint runs (400 problem+json).</summary>
public sealed record SaveSampleRequest([Required, StringLength(200)] string Title, [StringLength(2000)] string? Notes = null);