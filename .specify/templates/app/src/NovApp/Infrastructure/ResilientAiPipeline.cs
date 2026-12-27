using System.Numerics.Tensors;
using System.Runtime.CompilerServices;
using System.Text.RegularExpressions;
using System.Text.Json;
using System.Text.Json.Nodes;
using Microsoft.Extensions.AI;

namespace NovApp.Infrastructure;

/// <summary>
/// Deterministic offline/test IChatClient fallback that guarantees 100% testability
/// and offline resilience for plain text, streaming, and GetResponseAsync&lt;T&gt;() structured outputs.
/// It is also a tiny deterministic agent: "list ..." / "show ..." calls the matching *_list tool, and a tool
/// result is answered with that result, so the function-invocation loop runs for real in tests and offline.
/// </summary>
public sealed class DeterministicFallbackChatClient : IChatClient
{
    /// <summary>ModelId on every response and update from this client: callers check it to tell a fallback answer
    /// (placeholder text or default-valued structured output) from a real model's.</summary>
    public const string ModelId = "offline-v1";

    private readonly ChatClientMetadata _metadata = new("DeterministicFallback", new Uri("http://localhost"), ModelId);

    public Task<ChatResponse> GetResponseAsync(
        IEnumerable<ChatMessage> messages,
        ChatOptions? options = null,
        CancellationToken cancellationToken = default)
    {
        cancellationToken.ThrowIfCancellationRequested();
        var history = messages as IList<ChatMessage> ?? messages.ToList();
        var lastUserText = history.LastOrDefault(m => m.Role == ChatRole.User)?.Text?.Trim() ?? string.Empty;

        if (history.LastOrDefault()?.Contents.OfType<FunctionResultContent>().FirstOrDefault() is { } toolResult)
        {
            return Task.FromResult(Reply($"[Fallback Agent] Tool result: {toolResult.Result}"));
        }

        if (PlanToolCall(lastUserText, options) is { } call)
        {
            return Task.FromResult(new ChatResponse([new ChatMessage(ChatRole.Assistant, [call])]) { ModelId = ModelId });
        }

        var content = options?.ResponseFormat is ChatResponseFormatJson jsonFormat
            ? BuildStructuredJson(jsonFormat.Schema, lastUserText)
            : $"[Fallback Response] Processed: {lastUserText}";

        return Task.FromResult(Reply(content));
    }

    private static ChatResponse Reply(string text) => new([new ChatMessage(ChatRole.Assistant, text)]) { ModelId = ModelId };

    // "list books" -> *_list; "find banana bread" -> *_search(query: "banana bread"); "add oat milk" ->
    // *_create(title: "oat milk"), which the function-invocation loop holds for approval. The tool whose slice name
    // appears in the prompt wins, else the first one; "add oat milk to groceries" drops the "to groceries". Arguments
    // follow the tool's JSON schema: title/query go where the schema has them (top level or inside a request object),
    // and required fields get schema-valid placeholders, so slices with typed fields work offline too.
    private static FunctionCallContent? PlanToolCall(string prompt, ChatOptions? options)
    {
        if (options?.Tools is not { Count: > 0 } tools) return null;
        var match = Regex.Match(prompt, @"^(?:(?<list>list|show)|(?:find|search)\s+(?<query>.+)|(?:add|create)\s+(?<title>.+))", RegexOptions.IgnoreCase);
        if (!match.Success) return null;
        var suffix = match.Groups["list"].Success ? "_list" : match.Groups["title"].Success ? "_create" : "_search";
        var tool = tools.OfType<AIFunction>()
            .Where(t => t.Name.EndsWith(suffix, StringComparison.Ordinal))
            .OrderByDescending(t => prompt.Contains(t.Name[..^suffix.Length], StringComparison.OrdinalIgnoreCase))
            .FirstOrDefault();
        if (tool is null) return null;
        var known = new Dictionary<string, string>();
        if (suffix == "_search") known["query"] = match.Groups["query"].Value.Trim();
        if (suffix == "_create")
        {
            var title = match.Groups["title"].Value.Trim();
            var target = $" to {tool.Name[..^suffix.Length]}";
            known["title"] = title.EndsWith(target, StringComparison.OrdinalIgnoreCase) && title.Length > target.Length ? title[..^target.Length] : title;
        }

        // Shaped like a real model's parsed arguments: strings as strings, objects as JSON.
        var arguments = FillObject(tool.JsonSchema, known, prompt).ToDictionary(
            p => p.Key, p => p.Value is JsonValue v && v.TryGetValue<string>(out var text) ? text : p.Value is null ? null : (object)JsonSerializer.SerializeToElement(p.Value));
        return new FunctionCallContent(Guid.NewGuid().ToString("N"), tool.Name, arguments);
    }

    // Known values by property name, nested objects filled recursively, required properties given placeholders.
    private static JsonObject FillObject(JsonElement schema, Dictionary<string, string> known, string prompt)
    {
        var obj = new JsonObject();
        if (schema.ValueKind != JsonValueKind.Object || !schema.TryGetProperty("properties", out var props) || props.ValueKind != JsonValueKind.Object) return obj;
        var required = schema.TryGetProperty("required", out var r) && r.ValueKind == JsonValueKind.Array
            ? r.EnumerateArray().Select(x => x.GetString()).ToHashSet()
            : [];
        foreach (var prop in props.EnumerateObject())
        {
            if (known.TryGetValue(prop.Name, out var value)) obj[prop.Name] = value;
            else if (prop.Value.ValueKind == JsonValueKind.Object && prop.Value.TryGetProperty("properties", out _)) obj[prop.Name] = FillObject(prop.Value, known, prompt);
            else if (required.Contains(prop.Name)) obj[prop.Name] = CreateDefaultNode(prop.Value, prompt);
        }

        return obj;
    }

    public async IAsyncEnumerable<ChatResponseUpdate> GetStreamingResponseAsync(
        IEnumerable<ChatMessage> messages,
        ChatOptions? options = null,
        [EnumeratorCancellation] CancellationToken cancellationToken = default)
    {
        var response = await GetResponseAsync(messages, options, cancellationToken);
        // One MessageId for every update of a reply, like real providers send: AG-UI (and any UI that groups by
        // message) would otherwise show each word as its own message.
        var messageId = Guid.NewGuid().ToString("N");
        ChatResponseUpdate Update(IList<AIContent> contents) => new(ChatRole.Assistant, contents) { ModelId = ModelId, MessageId = messageId };

        if (response.Messages[0].Contents.OfType<FunctionCallContent>().Any())
        {
            yield return Update(response.Messages[0].Contents); // tool calls stream as one update
        }
        else
        {
            foreach (var word in (response.Text ?? string.Empty).Split(' ', StringSplitOptions.RemoveEmptyEntries))
            {
                cancellationToken.ThrowIfCancellationRequested();
                yield return Update([new TextContent($"{word} ")]);
            }
        }

        // Zero tokens, honestly: the point is the model name, which AG-UI reports as RUN_FINISHED usage[].model.
        yield return Update([new UsageContent(new() { InputTokenCount = 0, OutputTokenCount = 0, TotalTokenCount = 0 })]);
    }

    public object? GetService(Type serviceType, object? serviceKey = null) =>
        serviceType == typeof(ChatClientMetadata) ? _metadata :
        serviceType.IsInstanceOfType(this) ? this : null;

    public void Dispose() { }

    private static string BuildStructuredJson(JsonElement? schema, string prompt) =>
        (schema is { } root ? CreateObject(root, prompt) : new JsonObject()).ToJsonString();

    private static JsonObject CreateObject(JsonElement schema, string prompt)
    {
        var obj = new JsonObject();
        if (schema.ValueKind == JsonValueKind.Object &&
            schema.TryGetProperty("properties", out var props) &&
            props.ValueKind == JsonValueKind.Object)
        {
            foreach (var prop in props.EnumerateObject())
            {
                obj[prop.Name] = CreateDefaultNode(prop.Value, prompt);
            }
        }

        return obj;
    }

    // Produces a schema-valid placeholder so GetResponseAsync<T>() deserializes enums, Guids, dates and nested records.
    private static JsonNode? CreateDefaultNode(JsonElement propSchema, string prompt)
    {
        if (propSchema.ValueKind != JsonValueKind.Object) return JsonValue.Create($"[Fallback] {prompt}");
        if (propSchema.TryGetProperty("$ref", out _)) return null; // a recursive type (Node.Children): stop here

        if (propSchema.TryGetProperty("enum", out var values) &&
            values.ValueKind == JsonValueKind.Array &&
            values.GetArrayLength() > 0)
        {
            return JsonNode.Parse(values[0].GetRawText());
        }

        var typeName = "string";
        if (propSchema.TryGetProperty("type", out var t))
        {
            typeName = t.ValueKind == JsonValueKind.Array
                ? t.EnumerateArray().Select(x => x.GetString()).FirstOrDefault(x => x is not null and not "null") ?? "null"
                : t.GetString() ?? "string";
        }

        var format = propSchema.TryGetProperty("format", out var f) ? f.GetString() : null;

        return typeName switch
        {
            "null" => null,
            "integer" or "number" => JsonValue.Create(Number(propSchema, typeName == "integer")),
            "boolean" => JsonValue.Create(false),
            "array" => new JsonArray(),
            "object" => CreateObject(propSchema, prompt),
            _ => format switch
            {
                "date-time" => JsonValue.Create(DateTimeOffset.UnixEpoch),
                "date" => JsonValue.Create("1970-01-01"),
                "time" => JsonValue.Create("00:00:00"),
                "uuid" => JsonValue.Create(Guid.Empty),
                "uri" => JsonValue.Create("http://localhost/"),
                "email" => JsonValue.Create("user@example.com"),
                _ => JsonValue.Create(FallbackString(propSchema, prompt))
            }
        };
    }

    // Zero unless the schema's range excludes it ([Range(1, 5)] -> 1).
    private static decimal Number(JsonElement propSchema, bool integer)
    {
        var min = propSchema.TryGetProperty("minimum", out var lo) && lo.TryGetDecimal(out var a) ? a : (decimal?)null;
        var max = propSchema.TryGetProperty("maximum", out var hi) && hi.TryGetDecimal(out var b) ? b : (decimal?)null;
        var value = min > 0 ? min.Value : max < 0 ? max.Value : 0m;
        return integer ? Math.Ceiling(value) : value;
    }

    // Honours "pattern" (TimeSpan and other formatted strings) and "maxLength" (char is a one-character string).
    private static string FallbackString(JsonElement propSchema, string prompt)
    {
        if (propSchema.TryGetProperty("pattern", out var pattern) && pattern.GetString() is { } regex)
        {
            string[] candidates = ["00:00:00", "0", "a", "A", "00000000-0000-0000-0000-000000000000", "1970-01-01", "x"];
            return candidates.FirstOrDefault(c => System.Text.RegularExpressions.Regex.IsMatch(c, regex)) ?? "0";
        }

        var text = $"[Fallback] {prompt}";
        return propSchema.TryGetProperty("maxLength", out var max) && max.TryGetInt32(out var n) && n < text.Length ? text[..n] : text;
    }
}

/// <summary>
/// Offline embeddings: feature-hashed words and word bigrams (256 dims, L2-normalised). Honest lexical similarity,
/// no network, stable across processes; set Ai:EmbeddingModel for real semantic vectors.
/// </summary>
public sealed class DeterministicEmbeddingGenerator : IEmbeddingGenerator<string, Embedding<float>>
{
    public const int Dimensions = 256;
    private readonly EmbeddingGeneratorMetadata _metadata = new("DeterministicHashing", new Uri("http://localhost"), "hash-256", Dimensions);

    public Task<GeneratedEmbeddings<Embedding<float>>> GenerateAsync(
        IEnumerable<string> values,
        EmbeddingGenerationOptions? options = null,
        CancellationToken cancellationToken = default)
    {
        cancellationToken.ThrowIfCancellationRequested();
        return Task.FromResult(new GeneratedEmbeddings<Embedding<float>>(values.Select(v => new Embedding<float>(Embed(v)))));
    }

    public object? GetService(Type serviceType, object? serviceKey = null) =>
        serviceType == typeof(EmbeddingGeneratorMetadata) ? _metadata :
        serviceType.IsInstanceOfType(this) ? this : null;

    public void Dispose() { }

    private static float[] Embed(string text)
    {
        var vector = new float[Dimensions];
        var words = Regex.Matches(text.ToLowerInvariant(), @"\p{L}[\p{L}\p{N}]*|\p{N}+").Select(m => m.Value).ToArray();
        for (var i = 0; i < words.Length; i++)
        {
            Add(vector, words[i]);
            if (i > 0) Add(vector, $"{words[i - 1]} {words[i]}");
        }

        var norm = TensorPrimitives.Norm(vector);
        if (norm > 0) TensorPrimitives.Divide(vector, norm, vector);
        return vector;
    }

    // FNV-1a: string.GetHashCode is randomised per process, which would scramble cached vectors.
    private static void Add(float[] vector, string feature)
    {
        var hash = 2166136261u;
        foreach (var c in feature) hash = (hash ^ c) * 16777619u;
        vector[hash % Dimensions] += (hash & 0x80000000) == 0 ? 1f : -1f;
    }
}
