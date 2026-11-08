#!/usr/bin/env pwsh
# Nov-XS UI Theme Manager & Visual Gallery Launcher
[CmdletBinding()]
param(
    [Parameter(Position = 0)]
    [ValidateSet('list', 'preview', 'apply', 'get')]
    [string]$Action = 'list',

    [Parameter(Position = 1)]
    [string]$Theme = '',

    [string]$TargetRoot = ''
)
$ErrorActionPreference = 'Stop'

$scriptDir = $PSScriptRoot
$templateRoot = (Resolve-Path -LiteralPath (Join-Path $scriptDir '../../../..')).Path
$repoRoot = if ($TargetRoot) { (Resolve-Path -LiteralPath $TargetRoot).Path } else { $templateRoot }
$themesDir = Join-Path $templateRoot '.specify/themes'

if (-not (Test-Path $themesDir)) {
    Write-Error "Themes directory not found at: $themesDir"
    exit 1
}

$themeFiles = Get-ChildItem -Path $themesDir -Filter '*.css' | Sort-Object Name

switch ($Action) {
    'list' {
        Write-Host "`n🎨 Nov-XS 22+ Studio-Grade UI Themes:" -ForegroundColor Cyan
        Write-Host "────────────────────────────────────────────────────────────" -ForegroundColor DarkGray
        foreach ($file in $themeFiles) {
            $id = [System.IO.Path]::GetFileNameWithoutExtension($file.Name)
            $firstLine = (Get-Content $file.FullName -TotalCount 4)[2]
            $themeName = if ($firstLine -match 'Nov-XS Theme:\s*(.*?)\s*\(') { $matches[1] } else { $id }
            Write-Host ("  {0,-20} : {1}" -f $id, $themeName) -ForegroundColor White
        }
        Write-Host "────────────────────────────────────────────────────────────" -ForegroundColor DarkGray
        Write-Host "Preview in browser:  ./vibe.ps1 theme preview" -ForegroundColor DarkGray
        Write-Host "Apply to project:    ./vibe.ps1 theme apply <ThemeId>`n" -ForegroundColor DarkGray
    }

    'preview' {
        $gallerySrc = Join-Path $templateRoot '.specify/templates/web/theme-gallery.html'
        if (-not (Test-Path $gallerySrc)) {
            Write-Error "Gallery template not found at: $gallerySrc"
            exit 1
        }

        # Build self-contained standalone preview runner in temporary directory
        $tempDir = Join-Path ([System.IO.Path]::GetTempPath()) "nov-xs-theme-preview"
        New-Item -ItemType Directory -Path $tempDir -Force | Out-Null
        $cssDir = Join-Path $tempDir "css"
        $jsDir = Join-Path $tempDir "js"
        $compDir = Join-Path $tempDir "components"
        $thDir = Join-Path $tempDir "themes"
        $lyDir = Join-Path $tempDir "layouts"
        foreach ($d in @($cssDir, $jsDir, $compDir, $thDir, $lyDir)) { New-Item -ItemType Directory -Path $d -Force | Out-Null }

        Copy-Item (Join-Path $templateRoot ".specify/templates/web/styles-template.css") (Join-Path $cssDir "styles.css") -Force
        Copy-Item (Join-Path $templateRoot ".specify/templates/tokens-template.css") (Join-Path $cssDir "tokens.css") -Force
        Copy-Item (Join-Path $templateRoot ".specify/templates/web/top-layer.js") (Join-Path $jsDir "top-layer.js") -Force
        Copy-Item (Join-Path $templateRoot ".specify/templates/web/ui-health-probe.js") (Join-Path $jsDir "ui-health-probe.js") -Force

        foreach ($comp in @('app-header.js', 'app-dialog.js', 'app-drawer.js', 'app-toast.js', 'app-cmd-palette.js', 'app-ai-assistant.js')) {
            $srcC = Join-Path $templateRoot ".specify/templates/web/$comp"
            if (Test-Path $srcC) { Copy-Item $srcC (Join-Path $compDir $comp) -Force }
        }

        # Copy themes and layouts
        Copy-Item "$themesDir/*.css" $thDir -Force
        $layoutsDir = Join-Path $templateRoot '.specify/layouts'
        if (Test-Path $layoutsDir) { Copy-Item "$layoutsDir/*.css" $lyDir -Force }

        Copy-Item $gallerySrc (Join-Path $tempDir "index.html") -Force
        $previewUrl = Join-Path $tempDir "index.html"
        
        Write-Host "`n🚀 Launching Nov-XS Design Studio in your browser..." -ForegroundColor Green
        Write-Host "Preview file: $previewUrl" -ForegroundColor Cyan
        Start-Process $previewUrl
        Start-Process $previewUrl
    }

    'apply' {
        if (-not $Theme) {
            Write-Host "Specify a theme ID. Run './vibe.ps1 theme list' to see all 22 themes." -ForegroundColor Yellow
            $Theme = Read-Host "Theme ID (e.g. deep-space, universal-light, forest-emerald)"
        }
        $themeClean = $Theme.Trim().ToLowerInvariant()
        $themeSrc = Join-Path $themesDir "$themeClean.css"
        if (-not (Test-Path $themeSrc)) {
            Write-Error "Theme '$themeClean' not found in $themesDir. Run './vibe.ps1 theme list' for available themes."
            exit 1
        }

        # Find target tokens.css
        $targetTokens = Get-ChildItem -Path (Join-Path $repoRoot 'src') -Filter 'tokens.css' -Recurse -File -ErrorAction SilentlyContinue | Select-Object -First 1
        if (-not $targetTokens) {
            # Fallback to .specify template
            $targetTokens = Join-Path $repoRoot '.specify/templates/tokens-template.css'
        } else {
            $targetTokens = $targetTokens.FullName
        }

        Copy-Item -LiteralPath $themeSrc -Destination $targetTokens -Force
        Write-Host "`n✅ Successfully applied theme '$themeClean' to $targetTokens" -ForegroundColor Green

        # Run verification check if in project
        $auditScript = Join-Path $templateRoot '.agents/skills/ui-dod-audit/scripts/audit-dod.ps1'
        if (Test-Path $auditScript) {
            Write-Host "Auditing DoD Gate compliance with new theme..." -ForegroundColor Cyan
            & $auditScript -TargetRoot $repoRoot -SkipTests
        }
    }

    'get' {
        $targetTokens = Get-ChildItem -Path (Join-Path $repoRoot 'src') -Filter 'tokens.css' -Recurse -File -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($targetTokens) {
            $firstLine = (Get-Content $targetTokens.FullName -TotalCount 4)[2]
            Write-Host "Active theme: $firstLine" -ForegroundColor Cyan
        } else {
            Write-Host "Default template theme: deep-space" -ForegroundColor Cyan
        }
    }
}
