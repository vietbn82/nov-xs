#!/usr/bin/env pwsh
# Nov-XS Layout Archetype Manager & Design Studio Launcher
[CmdletBinding()]
param(
    [Parameter(Position = 0)]
    [ValidateSet('list', 'preview', 'apply', 'get')]
    [string]$Action = 'list',

    [Parameter(Position = 1)]
    [string]$Layout = '',

    [string]$TargetRoot = ''
)
$ErrorActionPreference = 'Stop'

$scriptDir = $PSScriptRoot
$templateRoot = (Resolve-Path -LiteralPath (Join-Path $scriptDir '../../../..')).Path
$repoRoot = if ($TargetRoot) { (Resolve-Path -LiteralPath $TargetRoot).Path } else { $templateRoot }
$layoutsDir = Join-Path $templateRoot '.specify/layouts'
if (-not (Test-Path $layoutsDir)) {
    $layoutsDir = Join-Path $repoRoot '.specify/layouts'
}
if (-not (Test-Path $layoutsDir)) {
    Write-Error "Layouts directory not found at: $layoutsDir"
    exit 1
}

$layouts = @(
    @{ Id = 'bento-grid'; Name = 'Bento Box'; Ref = 'hero-web-73'; Desc = 'Asymmetric Bento tiles, console & telemetry deck' },
    @{ Id = 'centered-hero'; Name = 'Centered Hero'; Ref = 'hero-web-4'; Desc = 'Centered stack, badge, oversized headline & stage' },
    @{ Id = 'split-masthead'; Name = 'Split Masthead'; Ref = 'hero-web-18'; Desc = 'Giant editorial typography & floating controller' },
    @{ Id = 'ledger-dossier'; Name = 'Ledger Dossier'; Ref = 'hero-web-23'; Desc = 'Formal docket, sticky sidebar & data ledger' },
    @{ Id = 'catalog-showcase'; Name = 'Catalog Showcase'; Ref = 'hero-web-67'; Desc = 'Announcement ticker, category sub-nav & cards' },
    @{ Id = 'magazine-shelf'; Name = 'Magazine Shelf'; Ref = 'hero-web-128'; Desc = 'Edition masthead, statement & card planks' },
    @{ Id = 'sidebar-deck'; Name = 'Sidebar Deck'; Ref = 'deep-space'; Desc = 'Vertical nav rail, orbital status & telemetry HUD' },
    @{ Id = 'fluid-split'; Name = 'Fluid Split'; Ref = 'universal'; Desc = 'Dual-pane master-detail with segmented tabs' },
    @{ Id = 'arcane-codex'; Name = 'Arcane Codex'; Ref = 'fantasy'; Desc = 'Illuminated crest, framed tome & codex deck' },
    @{ Id = 'zen-masonry'; Name = 'Zen Masonry'; Ref = 'forest'; Desc = 'Organic flowing masonry stream & natural clusters' }
)

switch ($Action) {
    'list' {
        Write-Host "`n📐 Nov-XS 10 Structural Layout Archetypes:" -ForegroundColor Cyan
        Write-Host "────────────────────────────────────────────────────────────" -ForegroundColor DarkGray
        foreach ($l in $layouts) {
            Write-Host ("  {0,-18} ({1,-14}) : {2}" -f $l.Id, $l.Ref, $l.Desc) -ForegroundColor White
        }
        Write-Host "────────────────────────────────────────────────────────────" -ForegroundColor DarkGray
        Write-Host "Preview in browser:  ./vibe.ps1 layout preview" -ForegroundColor DarkGray
        Write-Host "Apply to project:    ./vibe.ps1 layout apply <LayoutId>`n" -ForegroundColor DarkGray
    }

    'preview' {
        & (Join-Path $scriptDir 'theme-manager.ps1') preview -TargetRoot $repoRoot
    }

    'apply' {
        if (-not $Layout) {
            Write-Host "Specify a layout ID. Run './vibe.ps1 layout list' to see all 10 archetypes." -ForegroundColor Yellow
            $Layout = Read-Host "Layout ID (e.g. bento-grid, centered-hero, split-masthead, ledger-dossier)"
        }
        $layoutClean = $Layout.Trim().ToLowerInvariant()
        $layoutSrc = Join-Path $layoutsDir "layout-$layoutClean.css"
        if (-not (Test-Path $layoutSrc)) {
            Write-Error "Layout '$layoutClean' not found in $layoutsDir. Run './vibe.ps1 layout list' for available archetypes."
            exit 1
        }

        # Find target css directory
        $cssDir = Get-ChildItem -Path (Join-Path $repoRoot 'src') -Filter 'css' -Recurse -Directory -ErrorAction SilentlyContinue | Select-Object -First 1
        if (-not $cssDir) {
            $cssDir = Join-Path $repoRoot '.specify/templates/web'
        } else {
            $cssDir = $cssDir.FullName
        }

        $targetLayoutCss = Join-Path $cssDir 'layout.css'
        Copy-Item -LiteralPath $layoutSrc -Destination $targetLayoutCss -Force

        # Ensure styles.css imports layout.css if not already present
        $stylesCss = Join-Path $cssDir 'styles.css'
        if (Test-Path $stylesCss) {
            $stylesContent = [System.IO.File]::ReadAllText($stylesCss, [System.Text.Encoding]::UTF8)
            if ($stylesContent -notmatch "url\(['`"]?\./layout\.css['`"]?\)") {
                $stylesContent = "@import url('./layout.css');`n" + $stylesContent
                [System.IO.File]::WriteAllText($stylesCss, $stylesContent, [System.Text.UTF8Encoding]::new($false))
            }
        }

        Write-Host "✅ Applied layout '$layoutClean' to project ($targetLayoutCss)" -ForegroundColor Green
    }
}
