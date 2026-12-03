using NovApp.Infrastructure;

namespace NovApp.Features.Sample;

public sealed class SampleService(ISliceStore<SampleItem> store)
{
    // ponytail: one writer at a time makes the version check + write atomic; fine for one embedded-SQLite process.
    // Several app instances on one DB would need a conditional UPDATE (WHERE version = @expected) instead.
    private readonly SemaphoreSlim _writeLock = new(1, 1);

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

    /// <param name="expectedVersion">From If-Match; null = last write wins.</param>
    public async Task<(SampleItem? Item, bool Stale)> UpdateAsync(string id, SaveSampleRequest request, int? expectedVersion = null, CancellationToken ct = default)
    {
        await _writeLock.WaitAsync(ct);
        try
        {
            if (await store.GetByIdAsync(id, ct) is not { } existing) return (null, false);
            if (expectedVersion is { } v && v != existing.Version) return (existing, true);
            var updated = existing with
            {
                Title = request.Title.Trim(),
                Notes = request.Notes?.Trim() ?? string.Empty,
                UpdatedAtUtc = DateTimeOffset.UtcNow,
                Version = existing.Version + 1,
            };
            return (await store.UpsertAsync(id, updated, ct), false);
        }
        finally
        {
            _writeLock.Release();
        }
    }

    public async Task<(bool Deleted, bool Stale)> DeleteAsync(string id, int? expectedVersion = null, CancellationToken ct = default)
    {
        await _writeLock.WaitAsync(ct);
        try
        {
            if (expectedVersion is { } v && await store.GetByIdAsync(id, ct) is { } existing && existing.Version != v) return (false, true);
            return (await store.DeleteAsync(id, ct), false);
        }
        finally
        {
            _writeLock.Release();
        }
    }
}