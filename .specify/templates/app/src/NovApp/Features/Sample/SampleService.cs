using System.Collections.Concurrent;
using System.Numerics.Tensors;
using Microsoft.Extensions.AI;
using NovApp.Infrastructure;

namespace NovApp.Features.Sample;

public sealed class SampleService(ISliceStore<SampleItem> store, IEmbeddingGenerator<string, Embedding<float>> embeddings)
{
    // Item vectors, cached per (id, version) so only new or edited items are embedded again.
    private readonly ConcurrentDictionary<string, (int Version, float[] Vector)> _vectors = new();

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

    /// <summary>Semantic search over the latest items: embed, then rank by SIMD cosine similarity.</summary>
    // ponytail: brute force over the newest 500 items (fine below ~50K vectors in memory); move to
    // Microsoft.Extensions.VectorData + a sqlite-vec connector when a slice outgrows that.
    public async Task<IReadOnlyList<SampleHit>> SearchAsync(string query, int top, CancellationToken ct = default)
    {
        var items = await store.GetAllAsync(500, ct);
        // This call's own vectors: concurrent searches prune the shared cache, so it is never read after an await.
        var vectors = new Dictionary<string, float[]>(items.Count);
        var stale = new List<SampleItem>();
        foreach (var item in items)
        {
            if (_vectors.TryGetValue(item.Id, out var cached) && cached.Version == item.Version) vectors[item.Id] = cached.Vector;
            else stale.Add(item);
        }

        if (stale.Count > 0)
        {
            var generated = await embeddings.GenerateAsync(stale.Select(i => $"{i.Title}\n{i.Notes}"), cancellationToken: ct);
            for (var i = 0; i < stale.Count; i++)
            {
                var vector = generated[i].Vector.ToArray();
                vectors[stale[i].Id] = vector;
                _vectors[stale[i].Id] = (stale[i].Version, vector);
            }
        }

        foreach (var id in _vectors.Keys.Where(id => !vectors.ContainsKey(id))) _vectors.TryRemove(id, out _);

        var q = await embeddings.GenerateVectorAsync(query, cancellationToken: ct);
        return [.. items
            .Select(i => new SampleHit(i, TensorPrimitives.CosineSimilarity(q.Span, vectors[i.Id])))
            .OrderByDescending(h => h.Score)
            .Take(top)];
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