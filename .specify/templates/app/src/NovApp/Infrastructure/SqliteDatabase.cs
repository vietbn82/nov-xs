using System.Text.Json;
using Microsoft.Data.Sqlite;
using Microsoft.Extensions.Diagnostics.HealthChecks;

namespace NovApp.Infrastructure;

public interface ISqliteConnectionFactory : IDisposable
{
    Task<SqliteConnection> OpenConnectionAsync(CancellationToken ct = default);
}

/// <summary>
/// Zero-Ops SQLite WAL Engine. Configures busy_timeout and foreign_keys on every connection
/// and initializes WAL mode + the hybrid document/relational schema once inside a thread-safe lock.
/// </summary>
public sealed class SqliteConnectionFactory : ISqliteConnectionFactory
{
    private readonly string _connectionString;
    private readonly SemaphoreSlim _initLock = new(1, 1);
    private volatile bool _initialized;

    public SqliteConnectionFactory(string databaseFilePath)
    {
        var dir = Path.GetDirectoryName(databaseFilePath);
        if (!string.IsNullOrEmpty(dir))
        {
            Directory.CreateDirectory(dir);
        }

        _connectionString = new SqliteConnectionStringBuilder
        {
            DataSource = databaseFilePath,
            Mode = SqliteOpenMode.ReadWriteCreate,
            Pooling = true,
            DefaultTimeout = 5,
            ForeignKeys = true
        }.ToString();
    }

    public async Task<SqliteConnection> OpenConnectionAsync(CancellationToken ct = default)
    {
        var connection = new SqliteConnection(_connectionString);
        try
        {
            await connection.OpenAsync(ct);

            await using (var pragmaCmd = connection.CreateCommand())
            {
                pragmaCmd.CommandText = """
                    PRAGMA busy_timeout = 5000;
                    PRAGMA synchronous = NORMAL;
                    """;
                await pragmaCmd.ExecuteNonQueryAsync(ct);
            }

            if (!_initialized)
            {
                await _initLock.WaitAsync(ct);
                try
                {
                    if (!_initialized)
                    {
                        await using var schemaCmd = connection.CreateCommand();
                        schemaCmd.CommandText = """
                            PRAGMA journal_mode = WAL;
                            CREATE TABLE IF NOT EXISTS slice_items (
                                slice TEXT NOT NULL,
                                id TEXT NOT NULL,
                                payload_json TEXT NOT NULL,
                                updated_at_utc TEXT NOT NULL,
                                PRIMARY KEY (slice, id)
                            );
                            CREATE INDEX IF NOT EXISTS idx_slice_items_updated
                                ON slice_items (slice, updated_at_utc DESC);
                            """;
                        await schemaCmd.ExecuteNonQueryAsync(ct);
                        _initialized = true;
                    }
                }
                finally
                {
                    _initLock.Release();
                }
            }
        }
        catch
        {
            await connection.DisposeAsync();
            throw;
        }

        return connection;
    }

    // Runs at host shutdown (DI disposes the singleton): closes this database's idle pooled connections (they would
    // keep the file open after shutdown), then folds the WAL into the main file so a stopped app's .db alone is a
    // complete backup/copy. Best effort: a failed checkpoint only leaves the -wal file behind.
    public void Dispose()
    {
        using (var pooled = new SqliteConnection(_connectionString)) SqliteConnection.ClearPool(pooled);
        if (_initialized)
        {
            try
            {
                using var connection = new SqliteConnection(_connectionString + ";Pooling=False"); // shutdown: nothing to return to
                connection.Open();
                using var cmd = connection.CreateCommand();
                cmd.CommandText = "PRAGMA wal_checkpoint(TRUNCATE);";
                cmd.ExecuteNonQuery();
            }
            catch (SqliteException)
            {
            }
        }

        _initLock.Dispose();
    }
}

/// <summary>Health probe for /health: the database file can be opened and the schema is initialized.</summary>
public sealed class SqliteHealthCheck(ISqliteConnectionFactory db) : IHealthCheck
{
    public async Task<HealthCheckResult> CheckHealthAsync(HealthCheckContext context, CancellationToken cancellationToken = default)
    {
        try
        {
            await using var conn = await db.OpenConnectionAsync(cancellationToken);
            return HealthCheckResult.Healthy();
        }
        catch (SqliteException ex)
        {
            return HealthCheckResult.Unhealthy("SQLite unavailable", ex);
        }
    }
}

public interface ISliceStore<T> where T : class
{
    Task<IReadOnlyList<T>> GetAllAsync(int limit = 100, CancellationToken ct = default);
    Task<T?> GetByIdAsync(string id, CancellationToken ct = default);
    Task<T> UpsertAsync(string id, T item, CancellationToken ct = default);
    Task<bool> DeleteAsync(string id, CancellationToken ct = default);
}

/// <summary>
/// Schema-agnostic Vertical Slice store backed by SQLite WAL + JSON serialization.
/// Eliminates EF Core migration friction while preserving ACID transactions and SQL queryability.
/// ponytail: Microsoft.Data.Sqlite's async methods complete synchronously; fine for an embedded DB.
/// ponytail: newest-first LIMIT only; add keyset paging on (updated_at_utc, id) when lists outgrow one page.
/// </summary>
public sealed class SqliteSliceStore<T>(
    ISqliteConnectionFactory db,
    string sliceName,
    JsonSerializerOptions? jsonOptions = null) : ISliceStore<T>
    where T : class
{
    private readonly JsonSerializerOptions _options = jsonOptions ?? new(JsonSerializerDefaults.Web);

    public async Task<IReadOnlyList<T>> GetAllAsync(int limit = 100, CancellationToken ct = default)
    {
        await using var conn = await db.OpenConnectionAsync(ct);
        await using var cmd = conn.CreateCommand();
        cmd.CommandText = """
            SELECT payload_json
            FROM slice_items
            WHERE slice = $slice
            ORDER BY updated_at_utc DESC
            LIMIT $limit;
            """;
        cmd.Parameters.AddWithValue("$slice", sliceName);
        cmd.Parameters.AddWithValue("$limit", limit);

        var results = new List<T>();
        await using var reader = await cmd.ExecuteReaderAsync(ct);
        while (await reader.ReadAsync(ct))
        {
            var json = reader.GetString(0);
            if (JsonSerializer.Deserialize<T>(json, _options) is { } item)
            {
                results.Add(item);
            }
        }

        return results;
    }

    public async Task<T?> GetByIdAsync(string id, CancellationToken ct = default)
    {
        await using var conn = await db.OpenConnectionAsync(ct);
        await using var cmd = conn.CreateCommand();
        cmd.CommandText = """
            SELECT payload_json
            FROM slice_items
            WHERE slice = $slice AND id = $id
            LIMIT 1;
            """;
        cmd.Parameters.AddWithValue("$slice", sliceName);
        cmd.Parameters.AddWithValue("$id", id);

        var raw = await cmd.ExecuteScalarAsync(ct) as string;
        return raw is null ? null : JsonSerializer.Deserialize<T>(raw, _options);
    }

    public async Task<T> UpsertAsync(string id, T item, CancellationToken ct = default)
    {
        var json = JsonSerializer.Serialize(item, _options);
        var now = DateTimeOffset.UtcNow.ToString("O");

        await using var conn = await db.OpenConnectionAsync(ct);
        await using var cmd = conn.CreateCommand();
        cmd.CommandText = """
            INSERT INTO slice_items (slice, id, payload_json, updated_at_utc)
            VALUES ($slice, $id, $json, $now)
            ON CONFLICT(slice, id) DO UPDATE SET
                payload_json = excluded.payload_json,
                updated_at_utc = excluded.updated_at_utc;
            """;
        cmd.Parameters.AddWithValue("$slice", sliceName);
        cmd.Parameters.AddWithValue("$id", id);
        cmd.Parameters.AddWithValue("$json", json);
        cmd.Parameters.AddWithValue("$now", now);

        await cmd.ExecuteNonQueryAsync(ct);
        return item;
    }

    public async Task<bool> DeleteAsync(string id, CancellationToken ct = default)
    {
        await using var conn = await db.OpenConnectionAsync(ct);
        await using var cmd = conn.CreateCommand();
        cmd.CommandText = """
            DELETE FROM slice_items
            WHERE slice = $slice AND id = $id;
            """;
        cmd.Parameters.AddWithValue("$slice", sliceName);
        cmd.Parameters.AddWithValue("$id", id);

        var rows = await cmd.ExecuteNonQueryAsync(ct);
        return rows > 0;
    }
}
