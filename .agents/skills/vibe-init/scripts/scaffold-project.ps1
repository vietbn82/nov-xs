#!/usr/bin/env pwsh
# 1-Command Project Bootstrapper for Nov-XS: copies the golden app (.specify/templates/app) under the new name.
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string]$ProjectName,
    [string]$FirstSlice = 'Workspace',
    [string]$Mission = 'Deliver focused user outcomes with zero architectural bloat.',
    [string]$TargetRoot = '',
    [string]$Theme = 'deep-space',
    [string]$Layout = 'bento-grid',
    [string]$Fields = '',
    [switch]$InitGit
)
$ErrorActionPreference = 'Stop'


$templateRoot = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '../../../..')).Path
. (Join-Path $templateRoot '.specify/scripts/powershell/common.ps1')

$ProjectName = ConvertTo-PascalIdentifier $ProjectName 'VibeApp'
$FirstSlice = ConvertTo-PascalIdentifier $FirstSlice 'Workspace'
Assert-SliceName $ProjectName $templateRoot 'App'
Assert-SliceName $FirstSlice $templateRoot
if ($Fields) { ConvertFrom-FieldSpec $Fields $FirstSlice | Out-Null } # fail on a typo before writing anything

# Fail fast on typos instead of silently falling back to defaults.
$validThemes = Get-CatalogIds (Join-Path $templateRoot '.specify/themes')
$validLayouts = Get-CatalogIds (Join-Path $templateRoot '.specify/layouts') 'layout-'
if ($Theme -notin $validThemes) { throw "Unknown theme '$Theme'. Valid: $($validThemes -join ', ')" }
if ($Layout -notin $validLayouts) { throw "Unknown layout '$Layout'. Valid: $($validLayouts -join ', ')" }
# -notin ignores case, file names and CSS class names don't (Linux paths, .app-shell--<layout>): use the catalog's spelling.
$Theme = $validThemes | Where-Object { $_ -ieq $Theme } | Select-Object -First 1
$Layout = $validLayouts | Where-Object { $_ -ieq $Layout } | Select-Object -First 1
if (-not $TargetRoot) {
    if ((Split-Path $templateRoot -Leaf) -ieq $ProjectName) {
        $TargetRoot = $templateRoot
    } else {
        $TargetRoot = Join-Path (Split-Path $templateRoot -Parent) $ProjectName
        $InitGit = $true
    }
}

if (-not (Test-Path -LiteralPath $TargetRoot -PathType Container)) {
    New-Item -ItemType Directory -Path $TargetRoot -Force | Out-Null
}
$repoRoot = (Resolve-Path -LiteralPath $TargetRoot).Path
if (-not (Test-Path -LiteralPath (Join-Path $repoRoot '.specify') -PathType Container)) {
    foreach ($item in @('AGENTS.md', 'CLAUDE.md', 'vibe.ps1', '.editorconfig', '.gitignore', '.agents', '.specify', 'docs')) {
        $srcItem = Join-Path $templateRoot $item
        if (Test-Path -LiteralPath $srcItem) {
            Copy-Item -LiteralPath $srcItem -Destination $repoRoot -Recurse -Force
        }
    }
    # MIT asks for the notice to travel with the copied toolkit; it stays under .specify so the app's own license is the owner's call.
    $license = Join-Path $templateRoot 'LICENSE'
    if (Test-Path -LiteralPath $license) { Copy-Item -LiteralPath $license -Destination (Join-Path $repoRoot '.specify/LICENSE') -Force }
    # Build output of the golden app (if someone ran it in the template) is not part of the toolkit.
    Get-ChildItem -LiteralPath (Get-GoldenRoot $repoRoot) -Recurse -Directory |
        Where-Object Name -in 'bin', 'obj', 'Data', 'TestResults' | Remove-Item -Recurse -Force -ErrorAction SilentlyContinue
    Write-TemplateStamp $repoRoot $templateRoot
    Add-ClaudeSettings $repoRoot $templateRoot | Out-Null
}

if ($InitGit -and -not (Test-Path -LiteralPath (Join-Path $repoRoot '.git') -PathType Container)) {
    Push-Location $repoRoot
    try {
        if (-not (Get-Command git -ErrorAction SilentlyContinue)) { Write-Warning 'git not found; skipping repository init.' }
        else {
            git init -b main 2>&1 | Out-Null
            if ($LASTEXITCODE -ne 0) { Write-Warning "git init failed (exit $LASTEXITCODE); needs git 2.28+ for -b." }
        }
    } finally { Pop-Location }
}

$utf8NoBom = [System.Text.UTF8Encoding]::new($false)
$routeSlug = ConvertTo-KebabCase $FirstSlice

# 0. App README (the toolkit README stays in the template)
$readmePath = Join-Path $repoRoot 'README.md'
if (-not (Test-Path -LiteralPath $readmePath -PathType Leaf)) {
    $readme = @"
# $ProjectName

$Mission

| Task | Command |
| :--- | :--- |
| Run (API docs at ``/scalar/v1`` in Development) | ``./vibe.ps1 run`` |
| Tests + UI audit + browser checks | ``./vibe.ps1 check`` |
| Add a feature slice | ``./vibe.ps1 slice <Name>`` |
| Themes / layouts | ``./vibe.ps1 theme preview`` · ``./vibe.ps1 layout apply <id>`` |
| Pull newer Nov-XS toolkit files | ``./vibe.ps1 upgrade`` |
| Let Claude Code / Copilot use this app (MCP, Development) | ``claude mcp add --transport http $ProjectName http://localhost:<port>/mcp`` |
| AI traces (OpenTelemetry ``gen_ai.*``) | set ``OTEL_EXPORTER_OTLP_ENDPOINT`` (e.g. Aspire dashboard on ``:4317``) |
| Container image (no Dockerfile) | ``./vibe.ps1 publish`` then ``docker run -p 8080:8080 -v data:/home/app <image>`` |
| Behind a reverse proxy (per-client AI rate limits) | set ``ASPNETCORE_FORWARDEDHEADERS_ENABLED=true`` (only behind a proxy: otherwise clients can spoof ``X-Forwarded-For``) |

## Connect an AI model

Offline by default: the AG-UI agent at ``POST /api/ai/agui`` answers with a deterministic agent that can already call the slices' tools (try "list", "find <words>" or "add <title>" in the AI drawer; writes wait for your Approve). To use a real model, set ``Ai:Endpoint`` and ``Ai:Model`` (and ``Ai:EmbeddingModel`` for semantic search) in ``appsettings.json`` and keep the key in user-secrets; chat errors fail over to the offline client.

``````powershell
dotnet user-secrets --project src/$ProjectName set Ai:ApiKey <key>
``````

| Provider | ``Ai:Endpoint`` | ``Ai:Model`` (example) |
| :--- | :--- | :--- |
| OpenAI | *(empty = ``https://api.openai.com/v1``)* | ``gpt-4.1-mini`` |
| Azure OpenAI | ``https://<resource>.openai.azure.com/openai/v1/`` | your deployment name |
| Ollama (local) | ``http://localhost:11434/v1`` | ``llama3.2`` |

Built from the Nov-XS template (provenance in ``.specify/template.json``). Agent rules: [AGENTS.md](AGENTS.md).
"@
    [System.IO.File]::WriteAllText($readmePath, $readme, $utf8NoBom)
}

# 1. Update Constitution placeholders
$constitutionPath = Join-Path $repoRoot '.specify/memory/constitution.md'
if (Test-Path -LiteralPath $constitutionPath -PathType Leaf) {
    $constRaw = [System.IO.File]::ReadAllText($constitutionPath, [System.Text.Encoding]::UTF8)
    $constRaw = $constRaw.Replace('[PROJECT_NAME]', $ProjectName).Replace('[CORE_OUTCOME_METRIC]', $Mission)
    $constRaw = $constRaw.Replace('[TARGET_USER_AND_PROBLEM]', "Users of $ProjectName seeking: $Mission")
    $constRaw = $constRaw.Replace('[EXPLICIT_NON_GOALS]', 'Unrequested CRUD bloat, multi-service microservices, or untested UI.')
    [System.IO.File]::WriteAllText($constitutionPath, $constRaw, $utf8NoBom)
}

# 2. App shell from the golden app (slnx, global.json, src + tests projects, Program.cs, infrastructure, wwwroot).
#    The first slice's own files come from new-slice.ps1 below; its Program.cs / index.html wiring is already in the shell.
$golden = Get-GoldenRoot $repoRoot
$shellFiles = @(Get-GoldenFiles $golden | Where-Object { -not (Test-GoldenSliceFile $_) })
$written = @(Copy-Renamed $golden $repoRoot $shellFiles $ProjectName $FirstSlice $routeSlug)

$csprojPath = Join-Path $repoRoot "src/$ProjectName/$ProjectName.csproj"
if ($written -contains [System.IO.Path]::GetFullPath($csprojPath)) {
    $csproj = [System.IO.File]::ReadAllText($csprojPath) -replace '<UserSecretsId>[^<]*</UserSecretsId>', "<UserSecretsId>$([guid]::NewGuid())</UserSecretsId>"
    [System.IO.File]::WriteAllText($csprojPath, $csproj, $utf8NoBom)
}

# 3. Theme + layout from the catalogs (single source: .specify/themes, .specify/layouts)
$webRoot = Join-Path $repoRoot "src/$ProjectName/wwwroot"
foreach ($dir in 'themes', 'layouts') {
    New-Item -ItemType Directory -Path (Join-Path $webRoot $dir) -Force | Out-Null
    Copy-Item (Join-Path $repoRoot ".specify/$dir/*.css") (Join-Path $webRoot $dir) -Force
}
$tokensPath = Join-Path $webRoot 'css/tokens.css'
if (-not (Test-Path -LiteralPath $tokensPath)) { Copy-Item -LiteralPath (Join-Path $repoRoot ".specify/themes/$Theme.css") -Destination $tokensPath }
# styles.css imports ./layout.css after tokens, so the archetype sits in the 'layouts' cascade layer.
Copy-Item -LiteralPath (Join-Path $repoRoot ".specify/layouts/layout-$Layout.css") -Destination (Join-Path $webRoot 'css/layout.css') -Force
$indexPath = Join-Path $webRoot 'index.html'
$indexHtml = [System.IO.File]::ReadAllText($indexPath) -replace 'class="app-shell(?: app-shell--[\w-]+)?"', "class=`"app-shell app-shell--$Layout`""
[System.IO.File]::WriteAllText($indexPath, $indexHtml, $utf8NoBom)

# 4. First vertical slice: spec docs + slice files (Features/<Slice>, tests, <slice-*> component)
& (Join-Path $repoRoot '.agents/skills/lean-slice/scripts/new-slice.ps1') `
    -SliceName $FirstSlice `
    -Description $Mission `
    -ProjectName $ProjectName `
    -Fields $Fields `
    -TargetRoot $repoRoot | Out-Null

Write-Output "Scaffolded $ProjectName (SQLite WAL) with isolated slice '<slice-$routeSlug>' at $repoRoot"
