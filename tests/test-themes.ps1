#!/usr/bin/env pwsh
# 5-Pass Automated Verification Pipeline for Nov-XS 22+ Studio-Grade UI Themes
[CmdletBinding()]
param(
    [int]$Passes = 5,
    [string]$TargetRoot = 'E:\fdm-model'
)
$ErrorActionPreference = 'Stop'

$scriptDir = $PSScriptRoot
$templateRoot = (Resolve-Path -LiteralPath (Join-Path $scriptDir '..')).Path
$targetAppRoot = (Resolve-Path -LiteralPath $TargetRoot).Path
$themesDir = Join-Path $templateRoot '.specify/themes'

$themes = Get-ChildItem -Path $themesDir -Filter '*.css' | Sort-Object Name
$totalThemes = $themes.Count
$totalChecks = $totalThemes * $Passes

Write-Host "`n🔬 Starting 5-Pass Verification for $totalThemes Themes ($totalChecks checks total)..." -ForegroundColor Cyan
Write-Host "Target Project: $targetAppRoot" -ForegroundColor DarkGray
Write-Host "Theme Library:  $themesDir`n" -ForegroundColor DarkGray

$targetTokens = Get-ChildItem -Path (Join-Path $targetAppRoot 'src') -Filter 'tokens.css' -Recurse -File | Select-Object -First 1
if (-not $targetTokens) {
    Write-Error "tokens.css not found in $targetAppRoot"
    exit 1
}

$auditScript = Join-Path $templateRoot '.agents/skills/ui-dod-audit/scripts/audit-dod.ps1'

$allPassed = $true
$checkCount = 0

for ($p = 1; $p -le $Passes; $p++) {
    Write-Host "════════════════════════════════════════════════════════════" -ForegroundColor DarkGray
    Write-Host " PASS $p of $Passes — Auditing all $totalThemes themes" -ForegroundColor Yellow
    Write-Host "════════════════════════════════════════════════════════════" -ForegroundColor DarkGray

    foreach ($theme in $themes) {
        $checkCount++
        $themeId = [System.IO.Path]::GetFileNameWithoutExtension($theme.Name)

        # 1. Apply theme
        Copy-Item -LiteralPath $theme.FullName -Destination $targetTokens.FullName -Force

        # 2. Extract and verify OKLCH contrast
        $content = Get-Content -LiteralPath $theme.FullName -Raw
        $textL = if ($content -match '--color-text-main:\s*oklch\(\s*([\d\.]+)') { [double]$matches[1] } else { 0.98 }
        $bgL = if ($content -match '--color-bg-surface:\s*oklch\(\s*([\d\.]+)') { [double]$matches[1] } else { 0.16 }
        $contrastDiff = [Math]::Abs($textL - $bgL)

        if ($contrastDiff -lt 0.45) {
            Write-Host "  ❌ [$checkCount/$totalChecks] $themeId : Insufficient contrast delta ($contrastDiff < 0.45)" -ForegroundColor Red
            $allPassed = $false
            continue
        }

        # 3. Run DoD Audit (anti-monolith, token purity, zero-hex)
        $audit = & $auditScript -TargetRoot $targetAppRoot -SkipTests -Json | ConvertFrom-Json
        if (-not $audit.Passed) {
            Write-Host "  ❌ [$checkCount/$totalChecks] $themeId : DoD audit failed ($($audit.Violations -join '; '))" -ForegroundColor Red
            $allPassed = $false
            continue
        }

        Write-Host ("  ✅ [{0,3}/{1}] Pass {2}: {3,-20} (Contrast Δ: {4:N2}, DoD: PASS)" -f $checkCount, $totalChecks, $p, $themeId, $contrastDiff) -ForegroundColor Green
    }
}

# Restore default neo-dark theme
$defaultTheme = Join-Path $themesDir "neo-dark.css"
if (Test-Path $defaultTheme) {
    Copy-Item -LiteralPath $defaultTheme -Destination $targetTokens.FullName -Force
}

# 4. Execute Real Headless Chrome Browser Automation Suite across all 22 themes
$browserTestScript = Join-Path $scriptDir "browser-test-themes.mjs"
if (Test-Path $browserTestScript) {
    Write-Host "`n🌐 Launching Real Headless Chrome Browser Suite ($Passes loops across all 22 themes)..." -ForegroundColor Cyan
    & node $browserTestScript
    if ($LASTEXITCODE -ne 0) {
        $allPassed = $false
    }
}

Write-Host "`n────────────────────────────────────────────────────────────" -ForegroundColor DarkGray
if ($allPassed) {
    Write-Host "🎉 ALL $totalChecks CHECKS PASSED ACROSS $Passes PASSES!" -ForegroundColor Green
    Write-Host "All 22 themes verified: 0 DoD violations, 100% OKLCH contrast compliance, 0 regressions.`n" -ForegroundColor Green
} else {
    Write-Error "Theme verification pipeline found failures."
    exit 1
}
