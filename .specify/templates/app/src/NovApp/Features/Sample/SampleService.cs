using System.Collections.Concurrent;
using System.Numerics.Tensors;
using Microsoft.Extensions.AI;
using NovApp.Infrastructure;

namespace NovApp.Features.Sample;

public sealed partial class SampleService(
    ISliceStore<SampleItem> store, IEmbeddingGenerator<string, Embedding<float>> embeddings, ILogger<SampleService> logger)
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

    public async Task<SampleItem> CreateAsync(SaveSampleRequest request, CancellationToken ct = default)
    {
        var now = DateTimeOffset.UtcNow;
        var item = new SampleItem(Guid.CreateVersion7().ToString("N"), request.Title.Trim(), request.Notes?.Trim() ?? string.Empty, now, now);
        var saved = await store.UpsertAsync(item.Id, item, ct);
        LogCreated(logger, saved.Id);
        return saved;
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
            .Select(i => new SampleHit(i, Score(q.Span, vectors[i.Id])))
            .OrderByDescending(h => h.Score)
            .Take(top)];
    }

    // A zero vector (text with no letters or digits, offline) has no direction: cosine would be NaN, which JSON can't carry.
    private static float Score(ReadOnlySpan<float> query, ReadOnlySpan<float> item) =>
        TensorPrimitives.CosineSimilarity(query, item) is var score && float.IsFinite(score) ? score : 0f;

    /// <param name="expectedVersion">From If-Match; null = last write wins.</param>
    public async Task<(SampleItem? Item, bool Stale)> UpdateAsync(string id, SaveSampleRequest request, int? expectedVersion = null, CancellationToken ct = default)
    {
        await _writeLock.WaitAsync(ct);
        try
        {
            if (await store.GetByIdAsync(id, ct) is not { } existing) return (null, false);
            if (expectedVersion is { } v && v != existing.Version)
            {
                LogStale(logger, id, v, existing.Version);
                return (existing, true);
            }

            var updated = existing with
            {
                Title = request.Title.Trim(),
                Notes = request.Notes?.Trim() ?? string.Empty,
                UpdatedAtUtc = DateTimeOffset.UtcNow,
                Version = existing.Version + 1,
            };
            var saved = await store.UpsertAsync(id, updated, ct);
            LogUpdated(logger, id, saved.Version);
            return (saved, false);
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
            if (expectedVersion is { } v && await store.GetByIdAsync(id, ct) is { } existing && existing.Version != v)
            {
                LogStale(logger, id, v, existing.Version);
                return (false, true);
            }

            var deleted = await store.DeleteAsync(id, ct);
            if (deleted) LogDeleted(logger, id);
            return (deleted, false);
        }
        finally
        {
            _writeLock.Release();
        }
    }

    // Ids and versions only: titles and notes are user content and stay out of the logs.
    [LoggerMessage(Level = LogLevel.Information, Message = "Sample item {ItemId} created")]
    private static partial void LogCreated(ILogger logger, string itemId);

    [LoggerMessage(Level = LogLevel.Information, Message = "Sample item {ItemId} updated to version {Version}")]
    private static partial void LogUpdated(ILogger logger, string itemId, int version);

    [LoggerMessage(Level = LogLevel.Information, Message = "Sample item {ItemId} deleted")]
    private static partial void LogDeleted(ILogger logger, string itemId);

    [LoggerMessage(Level = LogLevel.Information, Message = "Sample item {ItemId} write rejected: expected version {Expected}, current {Current}")]
    private static partial void LogStale(ILogger logger, string itemId, int expected, int current);
}
