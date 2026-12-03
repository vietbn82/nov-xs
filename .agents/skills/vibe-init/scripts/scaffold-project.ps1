#!/usr/bin/env pwsh
# 1-Command Project Bootstrapper for Nov-XS Vibe Coding Scaffold (SQLite WAL Edition)
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string]$ProjectName,
    [string]$FirstSlice = 'Workspace',
    [string]$Mission = 'Deliver focused user outcomes with zero architectural bloat.',
    [string]$TargetRoot = '',
    [string]$Theme = 'deep-space',
    [string]$Layout = 'bento-grid',
    [switch]$InitGit
)
$ErrorActionPreference = 'Stop'


$templateRoot = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '../../../..')).Path
. (Join-Path $templateRoot '.specify/scripts/powershell/common.ps1')

$ProjectName = ConvertTo-PascalIdentifier $ProjectName 'VibeApp'
$FirstSlice = ConvertTo-PascalIdentifier $FirstSlice 'Workspace'
Assert-SliceName $FirstSlice

# Fail fast on typos instead of silently falling back to defaults.
$validThemes = Get-CatalogIds (Join-Path $templateRoot '.specify/themes')
$validLayouts = Get-CatalogIds (Join-Path $templateRoot '.specify/layouts') 'layout-'
if ($Theme -notin $validThemes) { throw "Unknown theme '$Theme'. Valid: $($validThemes -join ', ')" }
if ($Layout -notin $validLayouts) { throw "Unknown layout '$Layout'. Valid: $($validLayouts -join ', ')" }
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
    Write-TemplateStamp $repoRoot $templateRoot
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

## Connect an AI model

Offline by default: ``/api/ai/*`` answers with a deterministic client. To use a real model, set ``Ai:Endpoint`` and ``Ai:Model`` in ``appsettings.json`` and keep the key in user-secrets; provider errors fail over to the offline client.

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
    [System.IO.File]::WriteAllText($readmePath, $readme, [System.Text.UTF8Encoding]::new($false))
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

# 2. Create .slnx file
$slnxPath = Join-Path $repoRoot "$ProjectName.slnx"
if (-not (Test-Path -LiteralPath $slnxPath -PathType Leaf)) {
    $slnxContent = @"
<Solution>
  <Folder Name="/src/">
    <Project Path="src/$ProjectName/$ProjectName.csproj" />
  </Folder>
  <Folder Name="/tests/">
    <Project Path="tests/$ProjectName.Tests/$ProjectName.Tests.csproj" />
  </Folder>
</Solution>
"@
    [System.IO.File]::WriteAllText($slnxPath, $slnxContent, $utf8NoBom)
}

# 2b. Opt into Microsoft.Testing.Platform for `dotnet test` (required by xunit.v3 on the .NET 10 SDK)
$globalJsonPath = Join-Path $repoRoot 'global.json'
if (-not (Test-Path -LiteralPath $globalJsonPath -PathType Leaf)) {
    [System.IO.File]::WriteAllText($globalJsonPath, "{`n  `"test`": {`n    `"runner`": `"Microsoft.Testing.Platform`"`n  }`n}`n", $utf8NoBom)
}

# 3. Create src/<ProjectName> structure
$appDir = Join-Path $repoRoot "src/$ProjectName"
$infraDir = Join-Path $appDir 'Infrastructure'
$cssDir = Join-Path $appDir 'wwwroot/css'
$compDir = Join-Path $appDir 'wwwroot/components'
$jsDir = Join-Path $appDir 'wwwroot/js'

foreach ($d in @($appDir, $infraDir, $cssDir, $compDir, $jsDir)) {
    New-Item -ItemType Directory -Path $d -Force | Out-Null
}

$csprojPath = Join-Path $appDir "$ProjectName.csproj"
if (-not (Test-Path -LiteralPath $csprojPath -PathType Leaf)) {
    $csprojContent = @"
<Project Sdk="Microsoft.NET.Sdk.Web">

  <PropertyGroup>
    <TargetFramework>net10.0</TargetFramework>
    <Nullable>enable</Nullable>
    <ImplicitUsings>enable</ImplicitUsings>
    <TreatWarningsAsErrors>true</TreatWarningsAsErrors>
    <UserSecretsId>$([guid]::NewGuid())</UserSecretsId>
  </PropertyGroup>

  <ItemGroup>
    <PackageReference Include="Microsoft.AspNetCore.OpenApi" Version="10.0.14" />
    <PackageReference Include="Microsoft.Data.Sqlite" Version="10.0.14" />
    <PackageReference Include="Microsoft.Extensions.AI" Version="10.11.1" />
    <PackageReference Include="Microsoft.Extensions.AI.OpenAI" Version="10.11.1" />
    <PackageReference Include="Scalar.AspNetCore" Version="3.4.1" />
  </ItemGroup>

</Project>
"@
    [System.IO.File]::WriteAllText($csprojPath, $csprojContent, $utf8NoBom)
}

# 4. Render C# templates (__PROJECT_NAME__ placeholder); existing files are never overwritten.
$csharpTplDir = Join-Path $repoRoot '.specify/templates/csharp'
$testProjDir = Join-Path $repoRoot "tests/$ProjectName.Tests"
foreach ($pair in @(
    @{ Tpl = 'SqliteDatabase.cs.template'; Dst = (Join-Path $infraDir 'SqliteDatabase.cs') },
    @{ Tpl = 'ResilientAiPipeline.cs.template'; Dst = (Join-Path $infraDir 'ResilientAiPipeline.cs') },
    @{ Tpl = 'Program.cs.template'; Dst = (Join-Path $appDir 'Program.cs') },
    @{ Tpl = 'AiEndpoints.cs.template'; Dst = (Join-Path $appDir 'Features/Ai/AiEndpoints.cs') },
    @{ Tpl = 'appsettings.json.template'; Dst = (Join-Path $appDir 'appsettings.json') },
    @{ Tpl = 'PlatformTests.cs.template'; Dst = (Join-Path $testProjDir 'Infrastructure/PlatformTests.cs') }
)) {
    if (Test-Path -LiteralPath $pair.Dst -PathType Leaf) { continue }
    New-Item -ItemType Directory -Path (Split-Path $pair.Dst -Parent) -Force | Out-Null
    $content = [System.IO.File]::ReadAllText((Join-Path $csharpTplDir $pair.Tpl), [System.Text.Encoding]::UTF8).Replace('__PROJECT_NAME__', $ProjectName)
    [System.IO.File]::WriteAllText($pair.Dst, $content, $utf8NoBom)
}

# 5. Copy Studio-Grade Web Tokens (chosen theme), Top-Layer, Health Probe & Open-Code Component Kit
$tokenSrc = ".specify/themes/$Theme.css"

foreach ($pair in @(
    @{ Src = $tokenSrc; Dst = (Join-Path $cssDir 'tokens.css') },
    @{ Src = '.specify/templates/web/styles-template.css'; Dst = (Join-Path $cssDir 'styles.css') },
    @{ Src = '.specify/templates/web/base.css'; Dst = (Join-Path $cssDir 'base.css') },
    @{ Src = '.specify/templates/web/gallery-app.js'; Dst = (Join-Path $jsDir 'gallery-app.js') },
    @{ Src = '.specify/templates/web/gallery-layouts.js'; Dst = (Join-Path $jsDir 'gallery-layouts.js') },
    @{ Src = '.specify/templates/web/top-layer.js'; Dst = (Join-Path $jsDir 'top-layer.js') },
    @{ Src = '.specify/templates/web/ui-health-probe.js'; Dst = (Join-Path $jsDir 'ui-health-probe.js') }
)) {
    if (-not (Test-Path -LiteralPath $pair.Dst -PathType Leaf)) {
        [System.IO.File]::Copy((Join-Path $repoRoot $pair.Src), $pair.Dst, $true)
    }
}

foreach ($webComp in Get-ChildItem -Path (Join-Path $repoRoot '.specify/templates/web') -Filter 'app-*.js') {
    $dstComp = Join-Path $compDir $webComp.Name
    if (-not (Test-Path -LiteralPath $dstComp -PathType Leaf)) { Copy-Item -LiteralPath $webComp.FullName -Destination $dstComp }
}

# 5b. Copy Design Studio Gallery, 22+ Themes and 10 Layout Archetypes
$dstGallery = Join-Path $appDir 'wwwroot/theme-gallery.html'
if (-not (Test-Path -LiteralPath $dstGallery -PathType Leaf)) {
    $galleryTpl = Join-Path $repoRoot '.specify/templates/web/theme-gallery.html'
    if (Test-Path -LiteralPath $galleryTpl) { [System.IO.File]::Copy($galleryTpl, $dstGallery, $true) }
}
$dstThemesDir = Join-Path $appDir 'wwwroot/themes'
New-Item -ItemType Directory -Path $dstThemesDir -Force | Out-Null
$srcThemesDir = Join-Path $repoRoot '.specify/themes'
if (Test-Path -LiteralPath $srcThemesDir) {
    Copy-Item "$srcThemesDir/*.css" $dstThemesDir -Force
}
$dstLayoutsDir = Join-Path $appDir 'wwwroot/layouts'
New-Item -ItemType Directory -Path $dstLayoutsDir -Force | Out-Null
$srcLayoutsDir = Join-Path $repoRoot '.specify/layouts'
if (Test-Path -LiteralPath $srcLayoutsDir) {
    Copy-Item "$srcLayoutsDir/*.css" $dstLayoutsDir -Force
}
# styles.css imports ./layout.css after tokens, so the archetype sits in the 'layouts' cascade layer.
Copy-Item -LiteralPath (Join-Path $srcLayoutsDir "layout-$Layout.css") -Destination (Join-Path $cssDir 'layout.css') -Force

# 6. Create thin App Shell index.html (idempotent: preserve existing index.html if present)
$indexPath = Join-Path $appDir 'wwwroot/index.html'
if (-not (Test-Path -LiteralPath $indexPath -PathType Leaf)) {
    $indexHtml = @"
<!DOCTYPE html>
<html lang="en">
<head>
  <meta charset="UTF-8" />
  <meta name="viewport" content="width=device-width, initial-scale=1.0" />
  <title>$ProjectName</title>
  <link rel="stylesheet" href="/css/styles.css" />
  <script type="module" src="/js/top-layer.js"></script>
  <script type="module" src="/js/ui-health-probe.js"></script>
  <script type="module" src="/components/app-header.js"></script>
  <script type="module" src="/components/app-dialog.js"></script>
  <script type="module" src="/components/app-drawer.js"></script>
  <script type="module" src="/components/app-toast.js"></script>
  <script type="module" src="/components/app-cmd-palette.js"></script>
  <script type="module" src="/components/app-ai-assistant.js"></script>
</head>
<body>
  <app-header brand="$ProjectName" active="home"></app-header>
  <main class="app-shell app-shell--$Layout">
  </main>
  <app-drawer drawer-id="app-ai-drawer" heading="AI Assistant">
    <app-ai-assistant></app-ai-assistant>
  </app-drawer>
  <app-drawer drawer-id="app-inspector-drawer" heading="System &amp; AI Inspector">
    <p class="card__subtitle">Press Ctrl+K for Command Palette, Ctrl+J for AI Assistant, or inspect live UI geometry below.</p>
  </app-drawer>
  <app-cmd-palette></app-cmd-palette>
  <app-toast></app-toast>
</body>
</html>
"@
    [System.IO.File]::WriteAllText($indexPath, $indexHtml, $utf8NoBom)
}

# 7. Create tests/<ProjectName>.Tests project

$testCsprojPath = Join-Path $testProjDir "$ProjectName.Tests.csproj"
if (-not (Test-Path -LiteralPath $testCsprojPath -PathType Leaf)) {
    $testCsproj = @"
<Project Sdk="Microsoft.NET.Sdk">

  <PropertyGroup>
    <TargetFramework>net10.0</TargetFramework>
    <ImplicitUsings>enable</ImplicitUsings>
    <Nullable>enable</Nullable>
    <IsPackable>false</IsPackable>
    <OutputType>Exe</OutputType>
    <TreatWarningsAsErrors>true</TreatWarningsAsErrors>
  </PropertyGroup>

  <ItemGroup>
    <PackageReference Include="FluentAssertions" Version="6.12.2" />
    <PackageReference Include="Microsoft.AspNetCore.Mvc.Testing" Version="10.0.14" />
    <PackageReference Include="Microsoft.NET.Test.Sdk" Version="18.12.0" />
    <PackageReference Include="xunit.v3" Version="4.0.3" />
    <PackageReference Include="xunit.runner.visualstudio" Version="4.0.1" />
  </ItemGroup>

  <ItemGroup>
    <ProjectReference Include="..\..\src\$ProjectName\$ProjectName.csproj" />
  </ItemGroup>

</Project>
"@
    [System.IO.File]::WriteAllText($testCsprojPath, $testCsproj, $utf8NoBom)
}

# 9. Generate First Vertical Slice, Isolated Web Component & Spec via new-slice.ps1
& (Join-Path $repoRoot '.agents/skills/lean-slice/scripts/new-slice.ps1') `
    -SliceName $FirstSlice `
    -Description $Mission `
    -ProjectName $ProjectName `
    -TargetRoot $repoRoot | Out-Null

Write-Output "Scaffolded $ProjectName (SQLite WAL) with isolated slice '<slice-$routeSlug>' at $repoRoot"
