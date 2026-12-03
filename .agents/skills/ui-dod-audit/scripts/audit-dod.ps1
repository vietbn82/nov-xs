#!/usr/bin/env pwsh
# Automated 4-Point Definition of Done (DoD), Anti-Monolith & Token Purity Auditor (Nov-XS)
[CmdletBinding()]
param(
    [string]$TargetRoot = '',
    [switch]$SkipTests,
    [switch]$Json
)
$ErrorActionPreference = 'Stop'

$repoRoot = if ($TargetRoot) {
    (Resolve-Path -LiteralPath $TargetRoot).Path
} else {
    (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '../../../..')).Path
}

$violations = [System.Collections.Generic.List[string]]::new()

# 1. Scan wwwroot/ for Anti-Monolith ceilings, Slice Isolation, Token Purity & Top-Layer Hygiene
$generated = '[\\/](bin|obj|node_modules|\.git)[\\/]'
$webFiles = Get-ChildItem -Path (Join-Path $repoRoot 'src') -Recurse -File -Include *.css, *.html, *.js -ErrorAction SilentlyContinue |
    Where-Object { $_.FullName -match '[\\/]wwwroot[\\/]' -and $_.FullName -notmatch $generated }

$hex = '#[0-9a-fA-F]{3,8}\b'
$rules = @(
    # CSS declaration (property: value) holding a hex colour; selectors like `.a:hover #b0b {` don't count.
    @{ Ext = '.css'; Name = 'Token Violation (Hex Color)'; Pattern = "(^|[{;])\s*[-\w]+\s*:\s*[^;{}]*$hex(?![^{]*\{)" },
    # Markup / JS: quoted style/fill/stroke attributes and colour assignments (style.color = '#f00', `color: #fff`).
    @{ Ext = '.html|.js'; Name = 'Token Violation (Hex Color)'; Pattern = "\b(style|fill|stroke)\s*=\s*[""'][^""']*$hex|\b(color|background(-color)?|border(-color)?|fill|stroke)\s*[:=]\s*[""'``]?[^""'``;]*$hex" },
    @{ Ext = '*'; Name = 'Token Violation (Pixel Font Size)'; Pattern = 'font(-size)?\s*:(?![^;]*\b(clamp|var|calc)\()[^;]*\b\d+(\.\d+)?px' },
    @{ Ext = '*'; Name = 'Top-Layer Violation (Hardcoded z-index)'; Pattern = 'z-index\s*:\s*-?\d+' },
    @{ Ext = '.css'; Name = 'Layout Jank Violation (max-height transition, use .collapsible 0fr/1fr)'; Pattern = 'transition(-property)?\s*:[^;]*max-height' }
)

foreach ($file in $webFiles) {
    $lines = @(Get-Content -LiteralPath $file.FullName)

    # Anti-Monolith File Ceiling Checks
    if ($file.Name -eq 'index.html' -and $lines.Count -gt 150) {
        $violations.Add("Anti-Monolith Violation: index.html has $($lines.Count) lines (max 150). Extract feature UI into <slice-*> Web Components.")
    }
    if ($file.Extension -in @('.js', '.css') -and $lines.Count -gt 300) {
        $violations.Add("Anti-Monolith Violation: $($file.Name) has $($lines.Count) lines (max 300). Split into isolated Web Components.")
    }

    $inBlockComment = $false
    for ($i = 0; $i -lt $lines.Count; $i++) {
        $codeLine = $lines[$i]
        if ($inBlockComment) {
            $end = $codeLine.IndexOf('*/')
            if ($end -lt 0) { continue }
            $codeLine = $codeLine.Substring($end + 2)
            $inBlockComment = $false
        }
        # Drop complete /* */ and <!-- --> comments, then an unterminated /* opener, then // comments (not URLs).
        $codeLine = $codeLine -replace '/\*.*?\*/', '' -replace '<!--.*?-->', ''
        $open = $codeLine.IndexOf('/*')
        if ($open -ge 0) { $codeLine = $codeLine.Substring(0, $open); $inBlockComment = $true }
        $codeLine = $codeLine -replace '(?<![:"''])//.*$', ''
        if (-not $codeLine.Trim()) { continue }
        $where = "$($file.Name):$($i + 1) -> $($lines[$i].Trim())"

        if ($file.Name -like 'slice-*.js' -and $codeLine -match 'document\.(getElementById|querySelector)') {
            $violations.Add("Slice Isolation Violation in $where (use scoped this.querySelector())")
        }
        foreach ($rule in $rules) {
            if ($rule.Ext -ne '*' -and ($rule.Ext -split '\|') -notcontains $file.Extension) { continue }
            if ($codeLine -match $rule.Pattern) { $violations.Add("$($rule.Name) in $where") }
        }
    }
}

# 1b. Theme lint: every theme must define the full token contract of the reference theme, in oklch().
$referenceTheme = Join-Path $repoRoot '.specify/themes/neo-dark.css'
if (Test-Path -LiteralPath $referenceTheme) {
    $propPattern = '(--[\w-]+)\s*:'
    $required = [regex]::Matches([System.IO.File]::ReadAllText($referenceTheme), $propPattern) | ForEach-Object { $_.Groups[1].Value } | Sort-Object -Unique
    $themeFiles = $webFiles | Where-Object { $_.Name -eq 'tokens.css' -or $_.Directory.Name -eq 'themes' }
    foreach ($theme in $themeFiles) {
        $raw = [System.IO.File]::ReadAllText($theme.FullName)
        $defined = [regex]::Matches($raw, $propPattern) | ForEach-Object { $_.Groups[1].Value }
        $missing = $required | Where-Object { $_ -notin $defined }
        if ($missing) { $violations.Add("Theme Violation: $($theme.Name) is missing tokens: $($missing -join ', ')") }
        if ($raw -match '--color-[\w-]+\s*:\s*(#|rgba?\(|hsla?\()') { $violations.Add("Theme Violation: $($theme.Name) defines colours outside oklch()") }
    }
}

# 2. Scan for accidental secret / API key leaks (cross-platform path filter)
$codeFiles = Get-ChildItem -Path $repoRoot -Recurse -File -Force -Include *.cs, *.json, *.js, *.mjs, *.html, *.ps1, *.yml, *.yaml, *.config, *.env, .env, .env.* -ErrorAction SilentlyContinue |
    Where-Object { $_.FullName -notmatch $generated }

foreach ($file in $codeFiles) {
    $raw = [System.IO.File]::ReadAllText($file.FullName)
    if ($raw -match 'AIza[0-9A-Za-z\-_]{35}' -or $raw -match 'sk-(ant-|proj-)?[A-Za-z0-9_-]{24,}' -or $raw -match 'gh[pousr]_[A-Za-z0-9]{36}') {
        $violations.Add("Security Violation (Potential API Key Leak) in $($file.FullName)")
    }
}

# 3. Run dotnet test (Microsoft.Testing.Platform via global.json) if a solution exists and -SkipTests is not set
$testsPassed = $true
$slnFile = Get-ChildItem -LiteralPath $repoRoot -File -Filter *.sln* -ErrorAction SilentlyContinue | Select-Object -First 1
if ($slnFile -and -not $SkipTests) {
    # Warnings already fail the build: generated csproj files set TreatWarningsAsErrors (MTP's dotnet test rejects -warnaserror).
    & dotnet test --solution $slnFile.FullName | Out-Host
    if ($LASTEXITCODE -ne 0) {
        $testsPassed = $false
        $violations.Add("Automated Test Suite Failed: dotnet test returned exit code $LASTEXITCODE")
    }
}

$passed = ($violations.Count -eq 0) -and $testsPassed

if ($Json) {
    [PSCustomObject]@{
        Passed     = $passed
        TestsRun   = [bool]($slnFile -and -not $SkipTests)
        Violations = $violations
    } | ConvertTo-Json -Compress
} else {
    if ($passed) {
        Write-Output "✅ DoD Gate Audit PASSED (0 monolith/isolation/token/z-index/secret violations; tests green with 0 warnings)."
    } else {
        Write-Output "❌ DoD Gate Audit FAILED ($($violations.Count) violation(s)):"
        foreach ($v in $violations) {
            Write-Output "  - $v"
        }
    }
}

if (-not $passed) { exit 1 }
