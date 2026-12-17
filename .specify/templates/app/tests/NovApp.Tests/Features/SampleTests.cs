using System.Net;
using System.Net.Http.Headers;
using System.Net.Http.Json;
using AwesomeAssertions;
using Microsoft.AspNetCore.Mvc.Testing;
using Microsoft.Data.Sqlite;
using Microsoft.Extensions.AI;
using NovApp.Features.Sample;
using NovApp.Infrastructure;
using Xunit;

namespace NovApp.Tests.Features;

public sealed class SampleTests : IDisposable
{
    private readonly string _tempDb = Path.Combine(Path.GetTempPath(), $"test-sample-{Guid.NewGuid():N}.db");
    private static CancellationToken Ct => TestContext.Current.CancellationToken;

    [Fact]
    public async Task Service_CreateUpdateDelete_PersistsInSqliteWal()
    {
        using var factory = new SqliteConnectionFactory(_tempDb);
        var service = new SampleService(new SqliteSliceStore<SampleItem>(factory, "sample"), new DeterministicEmbeddingGenerator());

        var created = await service.CreateAsync(new SaveSampleRequest("SQLite WAL Item", "Verified via TDD"), Ct);
        created.Id.Should().HaveLength(32);

        (await service.UpdateAsync(created.Id, new SaveSampleRequest("Renamed"), ct: Ct)).Item!.Title.Should().Be("Renamed");
        (await service.GetAllAsync(10, Ct)).Should().ContainSingle(x => x.Title == "Renamed");

        (await service.DeleteAsync(created.Id, ct: Ct)).Deleted.Should().BeTrue();
        (await service.GetAllAsync(10, Ct)).Should().BeEmpty();
    }

    [Fact]
    public async Task Api_RoundTrip_CreateReadUpdateListDelete()
    {
        await using var baseFactory = new WebApplicationFactory<Program>();
        await using var appFactory = baseFactory.WithWebHostBuilder(b => b.UseSetting("DatabasePath", _tempDb));
        using var client = appFactory.CreateClient();

        var create = await client.PostAsJsonAsync("/api/sample", new SaveSampleRequest("First", "note"), Ct);
        create.StatusCode.Should().Be(HttpStatusCode.Created);
        var created = (await create.Content.ReadFromJsonAsync<SampleItem>(Ct))!;

        (await client.GetAsync(create.Headers.Location, Ct)).StatusCode.Should().Be(HttpStatusCode.OK);

        var update = await client.PutAsJsonAsync($"/api/sample/{created.Id}", new SaveSampleRequest("Renamed"), Ct);
        (await update.Content.ReadFromJsonAsync<SampleItem>(Ct))!.Title.Should().Be("Renamed");

        var list = await client.GetFromJsonAsync<List<SampleItem>>("/api/sample?limit=10", Ct);
        list.Should().ContainSingle(x => x.Id == created.Id);

        (await client.DeleteAsync($"/api/sample/{created.Id}", Ct)).StatusCode.Should().Be(HttpStatusCode.NoContent);
        (await client.GetAsync($"/api/sample/{created.Id}", Ct)).StatusCode.Should().Be(HttpStatusCode.NotFound);
    }

    [Fact]
    public async Task Api_Search_RanksTheClosestItemFirst_AndTheAgentCanSearch()
    {
        await using var baseFactory = new WebApplicationFactory<Program>();
        await using var appFactory = baseFactory.WithWebHostBuilder(b => b.UseSetting("DatabasePath", _tempDb));
        using var client = appFactory.CreateClient();
        foreach (var title in new[] { "Rust borrow checker notes", "Banana bread recipe", "Quarterly tax filing" })
        {
            (await client.PostAsJsonAsync("/api/sample", new SaveSampleRequest(title), Ct)).EnsureSuccessStatusCode();
        }

        var hits = await client.GetFromJsonAsync<List<SampleHit>>("/api/sample/search?q=bread%20recipe&top=2", Ct);
        hits!.First().Item.Title.Should().Be("Banana bread recipe");
        hits.Should().HaveCount(2);

        (await client.GetAsync("/api/sample/search?q=", Ct)).StatusCode.Should().Be(HttpStatusCode.BadRequest);

        // Offline agent: "find ... in <slice>" plans that slice's search tool call; the reply carries the hits.
        var chat = await client.PostAsJsonAsync("/api/ai/chat", new { prompt = "find banana bread in sample" }, Ct);
        (await chat.Content.ReadAsStringAsync(Ct)).Should().Contain("Banana bread recipe");
    }

    [Fact]
    public async Task Api_IfMatch_StaleVersionIs412_CurrentVersionSaves()
    {
        await using var baseFactory = new WebApplicationFactory<Program>();
        await using var appFactory = baseFactory.WithWebHostBuilder(b => b.UseSetting("DatabasePath", _tempDb));
        using var client = appFactory.CreateClient();
        var created = (await (await client.PostAsJsonAsync("/api/sample", new SaveSampleRequest("v1"), Ct)).Content.ReadFromJsonAsync<SampleItem>(Ct))!;
        var url = $"/api/sample/{created.Id}";

        (await client.GetAsync(url, Ct)).Headers.ETag!.Tag.Should().Be("\"1\"");

        var save = await client.SendAsync(WithIfMatch(new HttpRequestMessage(HttpMethod.Put, url) { Content = JsonContent.Create(new SaveSampleRequest("v2")) }, "\"1\""), Ct);
        save.StatusCode.Should().Be(HttpStatusCode.OK);
        save.Headers.ETag!.Tag.Should().Be("\"2\"");

        var stale = await client.SendAsync(WithIfMatch(new HttpRequestMessage(HttpMethod.Put, url) { Content = JsonContent.Create(new SaveSampleRequest("lost update")) }, "\"1\""), Ct);
        stale.StatusCode.Should().Be(HttpStatusCode.PreconditionFailed);
        stale.Content.Headers.ContentType!.MediaType.Should().Be("application/problem+json");

        (await client.SendAsync(WithIfMatch(new HttpRequestMessage(HttpMethod.Delete, url), "\"1\""), Ct)).StatusCode.Should().Be(HttpStatusCode.PreconditionFailed);
        // Strong comparison: a weak tag for the current version still cannot prove it.
        (await client.SendAsync(new HttpRequestMessage(HttpMethod.Delete, url) { Headers = { { "If-Match", "W/\"2\"" } } }, Ct)).StatusCode.Should().Be(HttpStatusCode.PreconditionFailed);
        (await client.SendAsync(WithIfMatch(new HttpRequestMessage(HttpMethod.Delete, url), "\"2\""), Ct)).StatusCode.Should().Be(HttpStatusCode.NoContent);
    }

    [Fact]
    public async Task Service_Search_SurvivesDeleteWhileQueryEmbeds()
    {
        using var factory = new SqliteConnectionFactory(_tempDb);
        var gated = new GatedEmbeddings();
        var service = new SampleService(new SqliteSliceStore<SampleItem>(factory, "sample"), gated);
        var doomed = await service.CreateAsync(new SaveSampleRequest("Doomed item"), Ct);
        await service.CreateAsync(new SaveSampleRequest("Kept item"), Ct);

        var slow = service.SearchAsync("gate", 5, Ct); // parks on the query embedding, as a remote provider would
        await gated.Reached.Task.WaitAsync(Ct);
        await service.DeleteAsync(doomed.Id, ct: Ct);
        await service.SearchAsync("kept", 5, Ct); // prunes the deleted item's cached vector meanwhile
        gated.Release.SetResult();

        (await slow).Should().HaveCount(2, "the slow search ranks the items it read, not the shared cache");
    }

    private sealed class GatedEmbeddings : IEmbeddingGenerator<string, Embedding<float>>
    {
        private readonly DeterministicEmbeddingGenerator _inner = new();
        public TaskCompletionSource Reached { get; } = new(TaskCreationOptions.RunContinuationsAsynchronously);
        public TaskCompletionSource Release { get; } = new(TaskCreationOptions.RunContinuationsAsynchronously);

        public async Task<GeneratedEmbeddings<Embedding<float>>> GenerateAsync(IEnumerable<string> values, EmbeddingGenerationOptions? options = null, CancellationToken cancellationToken = default)
        {
            var list = values.ToList();
            if (list is ["gate"])
            {
                Reached.SetResult();
                await Release.Task.WaitAsync(cancellationToken);
            }
            return await _inner.GenerateAsync(list, options, cancellationToken);
        }

        public object? GetService(Type serviceType, object? serviceKey = null) => null;
        public void Dispose() { }
    }

    private static HttpRequestMessage WithIfMatch(HttpRequestMessage request, string etag)
    {
        request.Headers.IfMatch.Add(new EntityTagHeaderValue(etag));
        return request;
    }

    [Theory]
    [InlineData("   ")]
    [InlineData("This title is far too long for the slice and must be rejected by DataAnnotations validation before it ever reaches the service layer, because the limit is two hundred characters in total, which this sentence clearly exceeds.")]
    public async Task Api_InvalidTitle_ReturnsValidationProblem(string title)
    {
        await using var baseFactory = new WebApplicationFactory<Program>();
        await using var appFactory = baseFactory.WithWebHostBuilder(b => b.UseSetting("DatabasePath", _tempDb));
        using var client = appFactory.CreateClient();

        var response = await client.PostAsJsonAsync("/api/sample", new SaveSampleRequest(title), Ct);

        response.StatusCode.Should().Be(HttpStatusCode.BadRequest);
        response.Content.Headers.ContentType!.MediaType.Should().Be("application/problem+json");
    }

    public void Dispose()
    {
        SqliteConnection.ClearAllPools();
        foreach (var suffix in new[] { "", "-wal", "-shm" })
        {
            // Best effort: WebApplicationFactory disposes a minimal-hosting app on its entry thread, so the
            // app's shutdown WAL checkpoint can still hold the file for a moment. Temp files only.
            try { File.Delete(_tempDb + suffix); } catch (IOException) { }
        }
    }
}