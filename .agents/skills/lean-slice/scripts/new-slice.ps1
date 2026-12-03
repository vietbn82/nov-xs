#!/usr/bin/env pwsh
# Scaffolds a complete Lean SpecKit Vertical Slice backed by SQLite WAL (specs/###-<slice> + Features/<Slice> + <slice-*> Web Component + Program.cs wiring + xUnit Tests)
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string]$SliceName,
    [string]$Description = '',
    [string]$ProjectName = '',
    [string]$TargetRoot = ''
)
$ErrorActionPreference = 'Stop'

$repoRoot = if ($TargetRoot) {
    (Resolve-Path -LiteralPath $TargetRoot).Path
} else {
    (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '../../../..')).Path
}
. (Join-Path $repoRoot '.specify/scripts/powershell/common.ps1')

$SliceName = ConvertTo-PascalIdentifier $SliceName 'Slice'
Assert-SliceName $SliceName
if ($ProjectName) {
    $ProjectName = ConvertTo-PascalIdentifier $ProjectName 'VibeApp'
}

# Fail before writing anything if Program.cs can't be wired automatically.
$existingProgram = Get-ChildItem -Path (Join-Path $repoRoot 'src/*/Program.cs') -File -ErrorAction SilentlyContinue | Select-Object -First 1
if ($existingProgram) {
    $progCheck = [System.IO.File]::ReadAllText($existingProgram.FullName)
    if ($progCheck -notmatch "Map${SliceName}Endpoints" -and ($progCheck -notmatch 'var app = builder\.Build\(\);' -or $progCheck -notmatch 'app\.Run\(\);')) {
        throw "Program.cs anchors ('var app = builder.Build();' / 'app.Run();') not found in $($existingProgram.FullName). Restore them or wire the slice manually."
    }
}

if ([string]::IsNullOrWhiteSpace($Description)) {
    $Description = "$SliceName vertical slice"
}

$shortName = ConvertTo-KebabCase $SliceName
$routeSlug = $shortName

# 1. Generate Lean SpecKit artifacts (spec.md, plan.md, tasks.md) without leaking env vars
$prevInitDir = $env:SPECIFY_INIT_DIR
$prevFeatDir = $env:SPECIFY_FEATURE_DIRECTORY
$prevFeat = $env:SPECIFY_FEATURE
try {
    $env:SPECIFY_INIT_DIR = $repoRoot
    $specJson = & (Join-Path $repoRoot '.specify/scripts/powershell/create-new-feature.ps1') -Json -AllowExistingBranch -ShortName $shortName $Description | ConvertFrom-Json
    $featureDir = Split-Path -Parent $specJson.SPEC_FILE
    $env:SPECIFY_FEATURE_DIRECTORY = $featureDir
    & (Join-Path $repoRoot '.specify/scripts/powershell/setup-plan.ps1') -Json | Out-Null
    & (Join-Path $repoRoot '.specify/scripts/powershell/setup-tasks.ps1') -Json | Out-Null
} finally {
    $env:SPECIFY_INIT_DIR = $prevInitDir
    $env:SPECIFY_FEATURE_DIRECTORY = $prevFeatDir
    $env:SPECIFY_FEATURE = $prevFeat
}

# 2. Auto-detect ProjectName if src/ exists
$srcRoot = Join-Path $repoRoot 'src'
if ([string]::IsNullOrWhiteSpace($ProjectName) -and (Test-Path -LiteralPath $srcRoot -PathType Container)) {
    $firstProj = Get-ChildItem -LiteralPath $srcRoot -Directory | Select-Object -First 1
    if ($firstProj) { $ProjectName = $firstProj.Name }
}

if (-not [string]::IsNullOrWhiteSpace($ProjectName)) {
    foreach ($docFile in @(
        (Join-Path $featureDir 'plan.md'),
        (Join-Path $featureDir 'tasks.md')
    )) {
        if (Test-Path -LiteralPath $docFile -PathType Leaf) {
            $raw = [System.IO.File]::ReadAllText($docFile, [System.Text.Encoding]::UTF8)
            $raw = $raw.Replace('[ProjectName]', $ProjectName).Replace('[SliceName]', $SliceName).Replace('[Slice]', $SliceName).Replace('[slice]', $routeSlug).Replace('[FEATURE NAME]', $Description)
            [System.IO.File]::WriteAllText($docFile, $raw, [System.Text.UTF8Encoding]::new($false))
        }
    }

    $projectDir = Join-Path $srcRoot $ProjectName
    if (Test-Path -LiteralPath $projectDir -PathType Container) {
        $sliceDir = Join-Path $projectDir "Features/$SliceName"
        New-Item -ItemType Directory -Path $sliceDir -Force | Out-Null
        $utf8NoBom = [System.Text.UTF8Encoding]::new($false)

        $modelsPath = Join-Path $sliceDir "${SliceName}Models.cs"
        if (-not (Test-Path -LiteralPath $modelsPath -PathType Leaf)) {
            $modelsCode = @"
using System.ComponentModel.DataAnnotations;

namespace $ProjectName.Features.$SliceName;

public sealed record ${SliceName}Item(string Id, string Title, string Notes, DateTimeOffset CreatedAtUtc, DateTimeOffset UpdatedAtUtc);

/// <summary>Create/update payload. Validated by AddValidation() before the endpoint runs (400 problem+json).</summary>
public sealed record Save${SliceName}Request([Required, StringLength(200)] string Title, [StringLength(2000)] string? Notes = null);
"@
            [System.IO.File]::WriteAllText($modelsPath, $modelsCode, $utf8NoBom)
        }

        $servicePath = Join-Path $sliceDir "${SliceName}Service.cs"
        if (-not (Test-Path -LiteralPath $servicePath -PathType Leaf)) {
            $serviceCode = @"
using $ProjectName.Infrastructure;

namespace $ProjectName.Features.$SliceName;

public sealed class ${SliceName}Service(ISliceStore<${SliceName}Item> store)
{
    public Task<IReadOnlyList<${SliceName}Item>> GetAllAsync(int limit, CancellationToken ct = default) =>
        store.GetAllAsync(limit, ct);

    public Task<${SliceName}Item?> GetAsync(string id, CancellationToken ct = default) =>
        store.GetByIdAsync(id, ct);

    public Task<${SliceName}Item> CreateAsync(Save${SliceName}Request request, CancellationToken ct = default)
    {
        var now = DateTimeOffset.UtcNow;
        var item = new ${SliceName}Item(Guid.CreateVersion7().ToString("N"), request.Title.Trim(), request.Notes?.Trim() ?? string.Empty, now, now);
        return store.UpsertAsync(item.Id, item, ct);
    }

    // ponytail: last write wins; add a version/ETag check (If-Match) when concurrent edits matter.
    public async Task<${SliceName}Item?> UpdateAsync(string id, Save${SliceName}Request request, CancellationToken ct = default)
    {
        if (await store.GetByIdAsync(id, ct) is not { } existing) return null;
        var updated = existing with { Title = request.Title.Trim(), Notes = request.Notes?.Trim() ?? string.Empty, UpdatedAtUtc = DateTimeOffset.UtcNow };
        return await store.UpsertAsync(id, updated, ct);
    }

    public Task<bool> DeleteAsync(string id, CancellationToken ct = default) =>
        store.DeleteAsync(id, ct);
}
"@
            [System.IO.File]::WriteAllText($servicePath, $serviceCode, $utf8NoBom)
        }

        $endpointsPath = Join-Path $sliceDir "${SliceName}Endpoints.cs"
        if (-not (Test-Path -LiteralPath $endpointsPath -PathType Leaf)) {
            $endpointsCode = @"
using Microsoft.AspNetCore.Http.HttpResults;

namespace $ProjectName.Features.$SliceName;

public static class ${SliceName}Endpoints
{
    public static IEndpointRouteBuilder Map${SliceName}Endpoints(this IEndpointRouteBuilder app)
    {
        var group = app.MapGroup("/api/$routeSlug").WithTags("$SliceName").ProducesValidationProblem();

        group.MapGet("/", async (${SliceName}Service service, CancellationToken ct, int limit = 50) =>
            TypedResults.Ok(await service.GetAllAsync(Math.Clamp(limit, 1, 200), ct)));

        group.MapGet("/{id:length(32)}", async Task<Results<Ok<${SliceName}Item>, NotFound>> (string id, ${SliceName}Service service, CancellationToken ct) =>
            await service.GetAsync(id, ct) is { } item ? TypedResults.Ok(item) : TypedResults.NotFound());

        group.MapPost("/", async (Save${SliceName}Request request, ${SliceName}Service service, CancellationToken ct) =>
        {
            var created = await service.CreateAsync(request, ct);
            return TypedResults.Created("/api/$routeSlug/" + created.Id, created);
        });

        group.MapPut("/{id:length(32)}", async Task<Results<Ok<${SliceName}Item>, NotFound>> (string id, Save${SliceName}Request request, ${SliceName}Service service, CancellationToken ct) =>
            await service.UpdateAsync(id, request, ct) is { } item ? TypedResults.Ok(item) : TypedResults.NotFound());

        group.MapDelete("/{id:length(32)}", async Task<Results<NoContent, NotFound>> (string id, ${SliceName}Service service, CancellationToken ct) =>
            await service.DeleteAsync(id, ct) ? TypedResults.NoContent() : TypedResults.NotFound());

        return app;
    }
}
"@
            [System.IO.File]::WriteAllText($endpointsPath, $endpointsCode, $utf8NoBom)
        }

        # 3. Scaffold Isolated Native Web Component (wwwroot/components/slice-<routeSlug>.js)
        $compDir = Join-Path $projectDir 'wwwroot/components'
        $sliceTplPath = Join-Path $repoRoot '.specify/templates/web/slice-component.js.template'
        if ((Test-Path -LiteralPath $compDir -PathType Container) -and (Test-Path -LiteralPath $sliceTplPath -PathType Leaf)) {
            $compFile = Join-Path $compDir "slice-$routeSlug.js"
            if (-not (Test-Path -LiteralPath $compFile -PathType Leaf)) {
                $safeDesc = $Description.Replace('&', '&amp;').Replace('\', '&#92;').Replace('<', '&lt;').Replace('>', '&gt;').Replace('"', '&quot;').Replace("'", '&#39;').Replace('`', '').Replace('$', '')
                $compJs = [System.IO.File]::ReadAllText($sliceTplPath, [System.Text.Encoding]::UTF8)
                $compJs = $compJs.Replace('__SLICE_NAME__', $SliceName).Replace('__ROUTE_SLUG__', $routeSlug).Replace('__SLICE_DESCRIPTION__', $safeDesc)
                [System.IO.File]::WriteAllText($compFile, $compJs, $utf8NoBom)
            }

            $indexPath = Join-Path $projectDir 'wwwroot/index.html'
            if (Test-Path -LiteralPath $indexPath -PathType Leaf) {
                $indexRaw = [System.IO.File]::ReadAllText($indexPath, [System.Text.Encoding]::UTF8)
                $scriptTag = "<script type=`"module`" src=`"/components/slice-$routeSlug.js`"></script>"
                $elementTag = "<slice-$routeSlug></slice-$routeSlug>"
                if ($indexRaw -notmatch "slice-$routeSlug\.js") {
                    $indexRaw = $indexRaw.Replace('</head>', "  $scriptTag`n</head>")
                }
                if ($indexRaw -notmatch "<slice-$routeSlug>") {
                    $indexRaw = $indexRaw.Replace('</main>', "    $elementTag`n  </main>")
                }
                [System.IO.File]::WriteAllText($indexPath, $indexRaw, $utf8NoBom)
            }
        }

        # 4. Auto-register SQLite SliceStore & Service in Program.cs
        $programPath = Join-Path $projectDir 'Program.cs'
        if (Test-Path -LiteralPath $programPath -PathType Leaf) {
            $progRaw = [System.IO.File]::ReadAllText($programPath, [System.Text.Encoding]::UTF8)
            if ($progRaw -notmatch "Map${SliceName}Endpoints") {
                $usingLine = "using $ProjectName.Features.$SliceName;`n"
                $diBlock = @"
builder.Services.AddSingleton<ISliceStore<${SliceName}Item>>(sp =>
    new SqliteSliceStore<${SliceName}Item>(sp.GetRequiredService<ISqliteConnectionFactory>(), "$routeSlug"));
builder.Services.AddSingleton<${SliceName}Service>();

var app = builder.Build();
"@
                $progRaw = $usingLine + $progRaw
                $progRaw = $progRaw.Replace('var app = builder.Build();', $diBlock)
                $progRaw = $progRaw.Replace('app.Run();', "app.Map${SliceName}Endpoints();`n`napp.Run();")
                [System.IO.File]::WriteAllText($programPath, $progRaw, $utf8NoBom)
            }
        }

        # 5. Scaffold xUnit + FluentAssertions Test Suite (Testing SQLite WAL + Minimal API Endpoints + OpenAPI)
        $testDir = Join-Path $repoRoot "tests/$ProjectName.Tests/Features"
        if (Test-Path -LiteralPath (Join-Path $repoRoot "tests/$ProjectName.Tests") -PathType Container) {
            New-Item -ItemType Directory -Path $testDir -Force | Out-Null
            $testPath = Join-Path $testDir "${SliceName}Tests.cs"
            if (-not (Test-Path -LiteralPath $testPath -PathType Leaf)) {
                $testCode = @"
using System.Net;
using System.Net.Http.Json;
using FluentAssertions;
using Microsoft.AspNetCore.Mvc.Testing;
using Microsoft.Data.Sqlite;
using $ProjectName.Features.$SliceName;
using $ProjectName.Infrastructure;
using Xunit;

namespace $ProjectName.Tests.Features;

public sealed class ${SliceName}Tests : IDisposable
{
    private readonly string _tempDb = Path.Combine(Path.GetTempPath(), `$"test-$routeSlug-{Guid.NewGuid():N}.db");
    private static CancellationToken Ct => TestContext.Current.CancellationToken;

    [Fact]
    public async Task Service_CreateUpdateDelete_PersistsInSqliteWal()
    {
        using var factory = new SqliteConnectionFactory(_tempDb);
        var service = new ${SliceName}Service(new SqliteSliceStore<${SliceName}Item>(factory, "$routeSlug"));

        var created = await service.CreateAsync(new Save${SliceName}Request("SQLite WAL Item", "Verified via TDD"), Ct);
        created.Id.Should().HaveLength(32);

        (await service.UpdateAsync(created.Id, new Save${SliceName}Request("Renamed"), Ct))!.Title.Should().Be("Renamed");
        (await service.GetAllAsync(10, Ct)).Should().ContainSingle(x => x.Title == "Renamed");

        (await service.DeleteAsync(created.Id, Ct)).Should().BeTrue();
        (await service.GetAllAsync(10, Ct)).Should().BeEmpty();
    }

    [Fact]
    public async Task Api_RoundTrip_CreateReadUpdateListDelete()
    {
        await using var baseFactory = new WebApplicationFactory<Program>();
        await using var appFactory = baseFactory.WithWebHostBuilder(b => b.UseSetting("DatabasePath", _tempDb));
        using var client = appFactory.CreateClient();

        var create = await client.PostAsJsonAsync("/api/$routeSlug", new Save${SliceName}Request("First", "note"), Ct);
        create.StatusCode.Should().Be(HttpStatusCode.Created);
        var created = (await create.Content.ReadFromJsonAsync<${SliceName}Item>(Ct))!;

        (await client.GetAsync(create.Headers.Location, Ct)).StatusCode.Should().Be(HttpStatusCode.OK);

        var update = await client.PutAsJsonAsync(`$"/api/$routeSlug/{created.Id}", new Save${SliceName}Request("Renamed"), Ct);
        (await update.Content.ReadFromJsonAsync<${SliceName}Item>(Ct))!.Title.Should().Be("Renamed");

        var list = await client.GetFromJsonAsync<List<${SliceName}Item>>("/api/${routeSlug}?limit=10", Ct);
        list.Should().ContainSingle(x => x.Id == created.Id);

        (await client.DeleteAsync(`$"/api/$routeSlug/{created.Id}", Ct)).StatusCode.Should().Be(HttpStatusCode.NoContent);
        (await client.GetAsync(`$"/api/$routeSlug/{created.Id}", Ct)).StatusCode.Should().Be(HttpStatusCode.NotFound);
    }

    [Theory]
    [InlineData("   ")]
    [InlineData("This title is far too long for the slice and must be rejected by DataAnnotations validation before it ever reaches the service layer, because the limit is two hundred characters in total, which this sentence clearly exceeds.")]
    public async Task Api_InvalidTitle_ReturnsValidationProblem(string title)
    {
        await using var baseFactory = new WebApplicationFactory<Program>();
        await using var appFactory = baseFactory.WithWebHostBuilder(b => b.UseSetting("DatabasePath", _tempDb));
        using var client = appFactory.CreateClient();

        var response = await client.PostAsJsonAsync("/api/$routeSlug", new Save${SliceName}Request(title), Ct);

        response.StatusCode.Should().Be(HttpStatusCode.BadRequest);
        response.Content.Headers.ContentType!.MediaType.Should().Be("application/problem+json");
    }

    public void Dispose()
    {
        SqliteConnection.ClearAllPools();
        foreach (var suffix in new[] { "", "-wal", "-shm" })
        {
            File.Delete(_tempDb + suffix);
        }
    }
}
"@
                [System.IO.File]::WriteAllText($testPath, $testCode, $utf8NoBom)
            }
        }
    }
}

[PSCustomObject]@{
    Branch      = $specJson.BRANCH_NAME
    SpecFile    = $specJson.SPEC_FILE
    SliceName   = $SliceName
    ProjectName = $ProjectName
} | ConvertTo-Json -Compress
