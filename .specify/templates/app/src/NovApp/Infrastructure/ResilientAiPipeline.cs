using System.Runtime.CompilerServices;
using System.Text.Json;
using System.Text.Json.Nodes;
using Microsoft.Extensions.AI;

namespace NovApp.Infrastructure;

/// <summary>
/// Deterministic offline/test IChatClient fallback that guarantees 100% testability
/// and offline resilience for plain text, streaming, and GetResponseAsync&lt;T&gt;() structured outputs.
/// </summary>
public sealed class DeterministicFallbackChatClient : IChatClient
{
    private readonly ChatClientMetadata _metadata = new("DeterministicFallback", new Uri("http://localhost"), "offline-v1");

    public Task<ChatResponse> GetResponseAsync(
        IEnumerable<ChatMessage> messages,
        ChatOptions? options = null,
        CancellationToken cancellationToken = default)
    {
        cancellationToken.ThrowIfCancellationRequested();
        var lastUserText = messages.LastOrDefault(m => m.Role == ChatRole.User)?.Text?.Trim() ?? string.Empty;

        var content = options?.ResponseFormat is ChatResponseFormatJson jsonFormat
            ? BuildStructuredJson(jsonFormat.Schema, lastUserText)
            : $"[Fallback Response] Processed: {lastUserText}";

        var reply = new ChatMessage(ChatRole.Assistant, content);
        return Task.FromResult(new ChatResponse([reply]) { ModelId = "offline-v1" });
    }

    public async IAsyncEnumerable<ChatResponseUpdate> GetStreamingResponseAsync(
        IEnumerable<ChatMessage> messages,
        ChatOptions? options = null,
        [EnumeratorCancellation] CancellationToken cancellationToken = default)
    {
        var response = await GetResponseAsync(messages, options, cancellationToken);
        foreach (var word in (response.Text ?? string.Empty).Split(' ', StringSplitOptions.RemoveEmptyEntries))
        {
            cancellationToken.ThrowIfCancellationRequested();
            yield return new ChatResponseUpdate(ChatRole.Assistant, $"{word} ");
        }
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
            "integer" or "number" => JsonValue.Create(0),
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
                _ => JsonValue.Create($"[Fallback] {prompt}")
            }
        };
    }
}
