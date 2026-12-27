using System.Net;
using System.Net.Http.Headers;
using System.Net.Http.Json;
using AwesomeAssertions;
using System.ComponentModel.DataAnnotations;
using Microsoft.Extensions.AI;
using Microsoft.Extensions.DependencyInjection;
using Microsoft.Extensions.Logging;
using Microsoft.Extensions.Logging.Abstractions;
using NovApp.Features.Sample;
using NovApp.Infrastructure;
using NovApp.Tests.Infrastructure;
using Xunit;

namespace NovApp.Tests.Features;

/// <summary>The Sample slice: service rules on SQLite, then the HTTP API and the agent through the TestApp harness.</summary>
public sealed class SampleTests : IDisposable
{
    private readonly string _tempDb = Path.Combine(Path.GetTempPath(), $"test-sample-{Guid.NewGuid():N}.db");
    private static CancellationToken Ct => TestContext.Current.CancellationToken;

    private SampleService NewService(SqliteConnectionFactory factory, IEmbeddingGenerator<string, Embedding<float>>? embeddings = null) =>
        new(new SqliteSliceStore<SampleItem>(factory, "sample"), embeddings ?? new DeterministicEmbeddingGenerator(), NullLogger<SampleService>.Instance);

    [Fact]
    public async Task Service_CreateUpdateDelete_PersistsInSqliteWal()
    {
        using var factory = new SqliteConnectionFactory(_tempDb);
        var service = NewService(factory);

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
        await using var app = new TestApp();
        using var client = app.CreateClient();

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
        await using var app = new TestApp();
        using var client = app.CreateClient();
        foreach (var title in new[] { "Rust borrow checker notes", "Banana bread recipe", "Quarterly tax filing" })
        {
            (await client.PostAsJsonAsync("/api/sample", new SaveSampleRequest(title), Ct)).EnsureSuccessStatusCode();
        }

        var hits = await client.GetFromJsonAsync<List<SampleHit>>("/api/sample/search?q=bread%20recipe&top=2", Ct);
        hits!.First().Item.Title.Should().Be("Banana bread recipe");
        hits.Should().HaveCount(2);

        (await client.GetAsync("/api/sample/search?q=", Ct)).StatusCode.Should().Be(HttpStatusCode.BadRequest);

        // Offline agent: "find ... in <slice>" plans that slice's search tool call; the reply carries the hits.
        var run = await AgUiTestClient.RunAsync(client, "find banana bread in sample", ct: Ct);
        run.Text.Should().Contain("Banana bread recipe");
    }

    [Fact]
    public async Task Api_IfMatch_StaleVersionIs412_CurrentVersionSaves()
    {
        await using var app = new TestApp();
        using var client = app.CreateClient();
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
        var service = NewService(factory, gated);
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
        await using var app = new TestApp();
        using var client = app.CreateClient();

        var response = await client.PostAsJsonAsync("/api/sample", new SaveSampleRequest(title), Ct);

        response.StatusCode.Should().Be(HttpStatusCode.BadRequest);
        response.Content.Headers.ContentType!.MediaType.Should().Be("application/problem+json");
    }

    [Fact]
    public async Task Api_Search_SurvivesTextWithoutLettersOrDigits()
    {
        // Such text embeds (offline) to a zero vector; its cosine is NaN, which JSON cannot carry.
        await using var app = new TestApp();
        using var client = app.CreateClient();
        (await client.PostAsJsonAsync("/api/sample", new SaveSampleRequest("!!!"), Ct)).EnsureSuccessStatusCode();
        (await client.PostAsJsonAsync("/api/sample", new SaveSampleRequest("Banana bread"), Ct)).EnsureSuccessStatusCode();

        foreach (var q in new[] { "bread", "???" })
        {
            var hits = await client.GetFromJsonAsync<List<SampleHit>>($"/api/sample/search?q={Uri.EscapeDataString(q)}", Ct);
            hits.Should().HaveCount(2).And.OnlyContain(h => float.IsFinite(h.Score));
        }
    }

    [Theory]
    [InlineData("   ")]
    [InlineData("This title is far too long for the slice and must be rejected by the create tool exactly as the HTTP endpoint rejects it, because the limit is two hundred characters in total, which this sentence clearly exceeds.")]
    public async Task CreateTool_ValidatesLikeTheApi(string title)
    {
        // The same AITool serves the in-app agent and MCP clients; both skip the HTTP validation pipeline.
        await using var app = new TestApp();
        var create = app.Services.GetServices<AITool>().OfType<AIFunction>().Single(t => t.Name == "sample_create");

        var call = () => create.InvokeAsync(new AIFunctionArguments { ["title"] = title }, Ct).AsTask();

        await call.Should().ThrowAsync<ValidationException>();
        (await app.Services.GetRequiredService<SampleService>().GetAllAsync(10, Ct)).Should().BeEmpty();
    }

    [Fact]
    public async Task Api_Writes_AreLogged_ByIdNeverByContent()
    {
        await using var app = new TestApp();
        using var client = app.CreateClient();
        var created = (await (await client.PostAsJsonAsync("/api/sample", new SaveSampleRequest("Secret title", "private note"), Ct)).Content.ReadFromJsonAsync<SampleItem>(Ct))!;
        await client.PutAsJsonAsync($"/api/sample/{created.Id}", new SaveSampleRequest("Secret title 2"), Ct);
        await client.DeleteAsync($"/api/sample/{created.Id}", Ct);

        var events = app.Logs.Where(r => r.Category == typeof(SampleService).FullName).ToList();
        events.Select(r => r.Id.Name).Should().Equal("LogCreated", "LogUpdated", "LogDeleted");
        events.Should().OnlyContain(r => r.GetStructuredStateValue("ItemId") == created.Id && r.Level == LogLevel.Information);
        app.Logs.Should().NotContain(r => r.Message.Contains("Secret") || r.Message.Contains("private"), "titles and notes are user content");
    }

    public void Dispose()
    {
        foreach (var suffix in new[] { "", "-wal", "-shm" })
        {
            // Best effort: the service tests' factories close their pools on Dispose. Temp files only.
            try { File.Delete(_tempDb + suffix); } catch (IOException) { }
        }
    }
}