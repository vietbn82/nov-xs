#!/usr/bin/env pwsh
# Nov-XS Layout Archetype Manager & Design Studio Launcher
[CmdletBinding()]
param(
    [Parameter(Position = 0)]
    [ValidateSet('list', 'preview', 'apply')]
    [string]$Action = 'list',

    [Parameter(Position = 1)]
    [string]$Layout = '',

    [string]$TargetRoot = ''
)
$ErrorActionPreference = 'Stop'

$scriptDir = $PSScriptRoot
$templateRoot = (Resolve-Path -LiteralPath (Join-Path $scriptDir '../../../..')).Path
$repoRoot = if ($TargetRoot) { (Resolve-Path -LiteralPath $TargetRoot).Path } else { $templateRoot }
. (Join-Path $templateRoot '.specify/scripts/powershell/common.ps1')
$layoutsDir = Join-Path $templateRoot '.specify/layouts'
if (-not (Test-Path $layoutsDir)) {
    $layoutsDir = Join-Path $repoRoot '.specify/layouts'
}
if (-not (Test-Path $layoutsDir)) {
    Write-Error "Layouts directory not found at: $layoutsDir"
    exit 1
}

# The catalog is the folder: each layout-<id>.css names its pattern in the header comment.
$layouts = foreach ($id in (Get-CatalogIds $layoutsDir 'layout-')) {
    $header = Get-Content -LiteralPath (Join-Path $layoutsDir "layout-$id.css") -TotalCount 6
    $pattern = ($header | Where-Object { $_ -match '^\s*Pattern:\s*(.+)$' } | Select-Object -First 1) -replace '^\s*Pattern:\s*', ''
    @{ Id = $id; Desc = $pattern }
}

switch ($Action) {
    'list' {
        Write-Host "`n📐 Nov-XS $($layouts.Count) Structural Layout Archetypes:" -ForegroundColor Cyan
        Write-Host "────────────────────────────────────────────────────────────" -ForegroundColor DarkGray
        foreach ($l in $layouts) {
            Write-Host ("  {0,-18} : {1}" -f $l.Id, $l.Desc) -ForegroundColor White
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
            Write-Host "Specify a layout ID: $($layouts.Id -join ', ')" -ForegroundColor Yellow
            $Layout = Read-Host "Layout ID"
        }
        $layoutClean = $Layout.Trim().ToLowerInvariant()
        $layoutSrc = Join-Path $layoutsDir "layout-$layoutClean.css"
        if (-not (Test-Path $layoutSrc)) {
            Write-Error "Layout '$layoutClean' not found in $layoutsDir. Run './vibe.ps1 layout list' for available archetypes."
            exit 1
        }

        $webRoot = Find-WebRoot $repoRoot
        if (-not $webRoot) { throw "No project found under $repoRoot/src. Create one first: ./vibe.ps1 new MyApp" }
        $targetLayoutCss = Join-Path $webRoot 'css/layout.css'
        Copy-Item -LiteralPath $layoutSrc -Destination $targetLayoutCss -Force

        # The shell opts into the archetype via its modifier class (app-shell--<id>).
        $indexPath = Join-Path $webRoot 'index.html'
        if (Test-Path -LiteralPath $indexPath) {
            $html = [System.IO.File]::ReadAllText($indexPath, [System.Text.Encoding]::UTF8)
            $html = $html -replace 'class="app-shell(?: app-shell--[\w-]+)?"', "class=`"app-shell app-shell--$layoutClean`""
            [System.IO.File]::WriteAllText($indexPath, $html, [System.Text.UTF8Encoding]::new($false))
        }

        Write-Host "✅ Applied layout '$layoutClean' to project ($targetLayoutCss)" -ForegroundColor Green
    }
}
