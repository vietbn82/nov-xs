using NovApp.Infrastructure;

namespace NovApp.Features.Sample;

public sealed class SampleService(ISliceStore<SampleItem> store)
{
    public Task<IReadOnlyList<SampleItem>> GetAllAsync(int limit, CancellationToken ct = default) =>
        store.GetAllAsync(limit, ct);

    public Task<SampleItem?> GetAsync(string id, CancellationToken ct = default) =>
        store.GetByIdAsync(id, ct);

    public Task<SampleItem> CreateAsync(SaveSampleRequest request, CancellationToken ct = default)
    {
        var now = DateTimeOffset.UtcNow;
        var item = new SampleItem(Guid.CreateVersion7().ToString("N"), request.Title.Trim(), request.Notes?.Trim() ?? string.Empty, now, now);
        return store.UpsertAsync(item.Id, item, ct);
    }

    // ponytail: last write wins; add a version/ETag check (If-Match) when concurrent edits matter.
    public async Task<SampleItem?> UpdateAsync(string id, SaveSampleRequest request, CancellationToken ct = default)
    {
        if (await store.GetByIdAsync(id, ct) is not { } existing) return null;
        var updated = existing with { Title = request.Title.Trim(), Notes = request.Notes?.Trim() ?? string.Empty, UpdatedAtUtc = DateTimeOffset.UtcNow };
        return await store.UpsertAsync(id, updated, ct);
    }

    public Task<bool> DeleteAsync(string id, CancellationToken ct = default) =>
        store.DeleteAsync(id, ct);
}