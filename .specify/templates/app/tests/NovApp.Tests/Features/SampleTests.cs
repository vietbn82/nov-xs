using System.ComponentModel.DataAnnotations;
using System.Globalization;
using System.Net;
using System.Net.Http.Headers;
using System.Net.Http.Json;
using System.Reflection;
using System.Text.Json;
using System.Text.Json.Nodes;
using AwesomeAssertions;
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

        var created = await service.CreateAsync(SampleTestData.Valid("SQLite WAL Item", "Verified via TDD"), Ct);
        created.Id.Should().HaveLength(32);

        (await service.UpdateAsync(created.Id, SampleTestData.Valid("Renamed"), ct: Ct)).Item!.Title.Should().Be("Renamed");
        (await service.GetAllAsync(10, Ct)).Should().ContainSingle(x => x.Title == "Renamed");

        (await service.DeleteAsync(created.Id, ct: Ct)).Deleted.Should().BeTrue();
        (await service.GetAllAsync(10, Ct)).Should().BeEmpty();
    }

    [Fact]
    public async Task Api_RoundTrip_CreateReadUpdateListDelete()
    {
        await using var app = new TestApp();
        using var client = app.CreateClient();

        var create = await client.PostAsJsonAsync("/api/sample", SampleTestData.Valid("First", "note"), Ct);
        create.StatusCode.Should().Be(HttpStatusCode.Created);
        var created = (await create.Content.ReadFromJsonAsync<SampleItem>(Ct))!;

        (await client.GetAsync(create.Headers.Location, Ct)).StatusCode.Should().Be(HttpStatusCode.OK);

        var update = await client.PutAsJsonAsync($"/api/sample/{created.Id}", SampleTestData.Valid("Renamed"), Ct);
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
            (await client.PostAsJsonAsync("/api/sample", SampleTestData.Valid(title), Ct)).EnsureSuccessStatusCode();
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
        var created = (await (await client.PostAsJsonAsync("/api/sample", SampleTestData.Valid("v1"), Ct)).Content.ReadFromJsonAsync<SampleItem>(Ct))!;
        var url = $"/api/sample/{created.Id}";

        (await client.GetAsync(url, Ct)).Headers.ETag!.Tag.Should().Be("\"1\"");

        var save = await client.SendAsync(WithIfMatch(new HttpRequestMessage(HttpMethod.Put, url) { Content = JsonContent.Create(SampleTestData.Valid("v2")) }, "\"1\""), Ct);
        save.StatusCode.Should().Be(HttpStatusCode.OK);
        save.Headers.ETag!.Tag.Should().Be("\"2\"");

        var stale = await client.SendAsync(WithIfMatch(new HttpRequestMessage(HttpMethod.Put, url) { Content = JsonContent.Create(SampleTestData.Valid("lost update")) }, "\"1\""), Ct);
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
        var doomed = await service.CreateAsync(SampleTestData.Valid("Doomed item"), Ct);
        await service.CreateAsync(SampleTestData.Valid("Kept item"), Ct);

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

        var response = await client.PostAsJsonAsync("/api/sample", SampleTestData.Valid(title), Ct);

        response.StatusCode.Should().Be(HttpStatusCode.BadRequest);
        response.Content.Headers.ContentType!.MediaType.Should().Be("application/problem+json");
    }

    [Fact]
    public async Task Api_Search_SurvivesTextWithoutLettersOrDigits()
    {
        // Such text embeds (offline) to a zero vector; its cosine is NaN, which JSON cannot carry.
        await using var app = new TestApp();
        using var client = app.CreateClient();
        (await client.PostAsJsonAsync("/api/sample", SampleTestData.Valid("!!!"), Ct)).EnsureSuccessStatusCode();
        (await client.PostAsJsonAsync("/api/sample", SampleTestData.Valid("Banana bread"), Ct)).EnsureSuccessStatusCode();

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

        var call = () => create.InvokeAsync(new AIFunctionArguments { ["request"] = JsonSerializer.SerializeToElement(SampleTestData.Valid(title), JsonSerializerOptions.Web) }, Ct).AsTask();

        await call.Should().ThrowAsync<ValidationException>();
        (await app.Services.GetRequiredService<SampleService>().GetAllAsync(10, Ct)).Should().BeEmpty();
    }

    [Fact]
    public async Task Api_TypedFields_RoundTrip_AndAreValidated()
    {
        // Every field beyond Title and Notes (vibe slice -Fields, or added by hand): valid values round-trip through the
        // API, and each field's validation rejects a bad value. Reads SaveSampleRequest, so it follows the fields you add.
        var fields = SampleTestData.Fields;
        await using var app = new TestApp();
        var client = app.CreateClient();
        var body = new JsonObject { ["title"] = "Typed fields" };
        foreach (var field in fields) body[SampleTestData.JsonName(field)] = SampleTestData.Valid(field);

        var created = await client.PostAsJsonAsync("/api/sample", body, Ct);
        created.StatusCode.Should().Be(HttpStatusCode.Created, await created.Content.ReadAsStringAsync(Ct));
        var id = (await created.Content.ReadFromJsonAsync<JsonObject>(Ct))!["id"]!.GetValue<string>();
        var stored = (await client.GetFromJsonAsync<JsonObject>($"/api/sample/{id}", Ct))!;
        foreach (var name in fields.Select(SampleTestData.JsonName))
        {
            JsonNode.DeepEquals(stored[name], body[name]).Should().BeTrue($"{name}: sent {body[name]}, stored {stored[name]}");
        }

        foreach (var field in fields)
        {
            foreach (var (bad, why) in SampleTestData.Invalid(field))
            {
                var invalid = body.DeepClone().AsObject();
                invalid[SampleTestData.JsonName(field)] = bad;
                (await client.PostAsJsonAsync("/api/sample", invalid, Ct)).StatusCode.Should().Be(HttpStatusCode.BadRequest, $"{field.Name} {why}");
            }
        }
    }

    [Fact]
    public async Task Api_Writes_AreLogged_ByIdNeverByContent()
    {
        await using var app = new TestApp();
        using var client = app.CreateClient();
        var created = (await (await client.PostAsJsonAsync("/api/sample", SampleTestData.Valid("Secret title", "private note"), Ct)).Content.ReadFromJsonAsync<SampleItem>(Ct))!;
        await client.PutAsJsonAsync($"/api/sample/{created.Id}", SampleTestData.Valid("Secret title 2"), Ct);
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

/// <summary>
/// Test data for the Sample slice's typed fields (beyond Title and Notes), read from SaveSampleRequest's validation
/// attributes, so tests keep passing when fields are added (`vibe slice -Fields`, or by hand).
/// </summary>
public static class SampleTestData
{
    public static IReadOnlyList<ParameterInfo> Fields { get; } =
        [.. typeof(SaveSampleRequest).GetConstructors().Single().GetParameters().Where(p => p.Name is not ("Title" or "Notes"))];

    /// <summary>A request with this title and notes, and a valid value in every other field.</summary>
    public static SaveSampleRequest Valid(string title, string? notes = null)
    {
        var body = new JsonObject { ["title"] = title, ["notes"] = notes };
        foreach (var field in Fields) body[JsonName(field)] = Valid(field);
        return body.Deserialize<SaveSampleRequest>(JsonSerializerOptions.Web)!;
    }

    public static string JsonName(ParameterInfo field) => JsonNamingPolicy.CamelCase.ConvertName(field.Name!);

    private static decimal Dec(object bound) => Convert.ToDecimal(bound, CultureInfo.InvariantCulture);

    public static JsonNode? Valid(ParameterInfo field)
    {
        var type = Nullable.GetUnderlyingType(field.ParameterType) ?? field.ParameterType;
        if (field.GetCustomAttribute<AllowedValuesAttribute>() is { } allowed) return allowed.Values.OfType<string>().First();
        if (field.GetCustomAttribute<RangeAttribute>() is { } range)
        {
            var middle = (Dec(range.Minimum) + Dec(range.Maximum)) / 2;
            return type == typeof(int) ? (int)Math.Ceiling(middle) : middle;
        }

        if (type == typeof(int)) return 3;
        if (type == typeof(decimal)) return 2.5m;
        if (type == typeof(bool)) return true;
        if (type == typeof(DateOnly)) return "2026-01-31";
        if (field.GetCustomAttribute<EmailAddressAttribute>() is not null) return "user@example.com";
        if (field.GetCustomAttribute<UrlAttribute>() is not null) return "https://example.com/";
        const string text = "example"; // not the slice's name: vibe slice renames that token in copied files
        return text[..Math.Min(text.Length, field.GetCustomAttribute<StringLengthAttribute>()?.MaximumLength ?? 200)];
    }

    public static IEnumerable<(JsonNode? Value, string Why)> Invalid(ParameterInfo field)
    {
        if (field.GetCustomAttribute<RequiredAttribute>() is not null) yield return (null, "is required");
        if (field.GetCustomAttribute<RangeAttribute>() is { } range)
        {
            yield return (Dec(range.Maximum) + 1, "above its range");
            yield return (Dec(range.Minimum) - 1, "below its range");
        }

        if (field.GetCustomAttribute<StringLengthAttribute>() is { } length) yield return (new string('x', length.MaximumLength + 1), "too long");
        if (field.GetCustomAttribute<AllowedValuesAttribute>() is not null) yield return ("not-an-option", "not an allowed value");
        if (field.GetCustomAttribute<EmailAddressAttribute>() is not null) yield return ("not-an-email", "not an email address");
        if (field.GetCustomAttribute<UrlAttribute>() is not null) yield return ("not a url", "not a URL");
    }
}
