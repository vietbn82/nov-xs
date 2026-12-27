#!/usr/bin/env pwsh
# Automated 4-Point Definition of Done (DoD), Anti-Monolith & Token Purity Auditor (Nov-XS)
[CmdletBinding()]
param(
    [string]$TargetRoot = '',
    [switch]$SkipTests,
    [switch]$Json,
    # Claude Code PostToolUse hook (.claude/settings.json in every app): reads the hook's JSON on stdin, audits only after
    # an edit to a web file, and exits 2 with the violations on stderr so Claude sees them and fixes them right away.
    [switch]$Hook
)
$ErrorActionPreference = 'Stop'

if ($Hook) {
    $payload = try { [Console]::In.ReadToEnd() | ConvertFrom-Json } catch { $null }
    if ("$($payload.tool_input.file_path)" -notmatch '[\\/]wwwroot[\\/].+\.(css|html|js)$') { exit 0 }
    $SkipTests = $true # seconds, not minutes: the full gate (tests, browser suite) stays ./vibe.ps1 check
}

$repoRoot = if ($TargetRoot) {
    (Resolve-Path -LiteralPath $TargetRoot).Path
} else {
    (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '../../../..')).Path
}

$violations = [System.Collections.Generic.List[string]]::new()

# 1. Scan wwwroot/ for Anti-Monolith ceilings, Slice Isolation, Token Purity & Top-Layer Hygiene
# Matched against the path inside the app, so an app that itself lives under e.g. D:\obj\ is still scanned.
$generated = '(^|[\\/])(bin|obj|node_modules|\.git)[\\/]'
$relative = { param($file) [System.IO.Path]::GetRelativePath($repoRoot, $file.FullName) }
$webFiles = Get-ChildItem -Path (Join-Path $repoRoot 'src') -Recurse -File -Include *.css, *.html, *.js -ErrorAction SilentlyContinue |
    Where-Object { (& $relative $_) -match '[\\/]wwwroot[\\/]' -and (& $relative $_) -notmatch $generated }

$hex = '#[0-9a-fA-F]{3,8}\b'
$rules = @(
    # CSS declaration (property: value) holding a hex colour; selectors like `.a:hover #b0b {` don't count.
    # The lookahead stops at ; or } so a later rule on the same line doesn't hide the declaration.
    @{ Ext = '.css'; Name = 'Token Violation (Hex Color)'; Pattern = "(^|[{;])\s*[-\w]+\s*:\s*[^;{}]*$hex(?![^{};]*\{)" },
    # Markup / JS: quoted style/fill/stroke attributes and colour assignments (style.color = '#f00', `color: #fff`,
    # style.backgroundColor = '#f00'; -match ignores case, so background-?color covers both spellings).
    @{ Ext = '.html|.js'; Name = 'Token Violation (Hex Color)'; Pattern = "\b(style|fill|stroke)\s*=\s*[""'][^""']*$hex|\b(color|background(-?color)?|border(-?(top|right|bottom|left))?(-?color)?|outline(-?color)?|fill|stroke)\s*[:=]\s*[""'``]?[^""'``;]*$hex" },
    @{ Ext = '*'; Name = 'Token Violation (Pixel Font Size)'; Pattern = 'font(-size)?\s*:(?![^;]*\b(clamp|var|calc)\()[^;]*\b\d+(\.\d+)?px' },
    @{ Ext = '*'; Name = 'Top-Layer Violation (Hardcoded z-index)'; Pattern = 'z-index\s*:\s*-?\d+' },
    @{ Ext = '.css'; Name = 'Layout Jank Violation (max-height transition, use .collapsible 0fr/1fr)'; Pattern = 'transition(-property)?\s*:[^;]*max-height' }
)

# One line without its comments. Quotes are tracked, so "image/*", '*/*' or "http://x" are never comment markers.
function Get-CodeText([string]$Text, [bool]$InComment, [bool]$SlashComments) {
    $code = [System.Text.StringBuilder]::new()
    $quote = ''
    for ($k = 0; $k -lt $Text.Length; $k++) {
        $c = [string]$Text[$k]
        $next = if ($k + 1 -lt $Text.Length) { [string]$Text[$k + 1] } else { '' }
        if ($InComment) {
            if ($c -eq '*' -and $next -eq '/') { $InComment = $false; $k++ }
            continue
        }
        if ($quote) {
            [void]$code.Append($c)
            if ($c -eq '\' -and $next) { [void]$code.Append($next); $k++ }
            elseif ($c -eq $quote) { $quote = '' }
            continue
        }
        if ($c -ceq "'" -or $c -ceq '"' -or $c -ceq '`') { $quote = $c; [void]$code.Append($c); continue }
        if ($c -eq '/' -and $next -eq '*') { $InComment = $true; $k++; continue }
        if ($SlashComments -and $c -eq '/' -and $next -eq '/') { break }
        if ($c -eq '<' -and [string]::CompareOrdinal($Text, $k, '<!--', 0, 4) -eq 0) {
            $end = $Text.IndexOf('-->', $k + 4)
            if ($end -lt 0) { break }
            $k = $end + 2
            continue
        }
        [void]$code.Append($c)
    }
    @{ Text = $code.ToString(); InComment = $InComment }
}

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
        $code = Get-CodeText $lines[$i] $inBlockComment ($file.Extension -eq '.js')
        $inBlockComment = $code.InComment
        $codeLine = $code.Text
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
    Where-Object { (& $relative $_) -notmatch $generated }

foreach ($file in $codeFiles) {
    $raw = [System.IO.File]::ReadAllText($file.FullName)
    # Anchored so slugs like "risk-mitigation-actions_search" or "task-..." don't read as an sk- key.
    if ($raw -cmatch '(?<![A-Za-z0-9])AIza[0-9A-Za-z\-_]{35}' -or $raw -cmatch '(?<![A-Za-z0-9])sk-(ant-|proj-)?[A-Za-z0-9_-]{24,}' -or $raw -cmatch '(?<![A-Za-z0-9])gh[pousr]_[A-Za-z0-9]{36}') {
        $violations.Add("Security Violation (Potential API Key Leak) in $($file.FullName)")
    }
}

# 3. Run dotnet test (Microsoft.Testing.Platform via global.json) if a solution exists and -SkipTests is not set
$testsPassed = $true
$slnFile = Get-ChildItem -LiteralPath $repoRoot -File -Filter *.sln* -ErrorAction SilentlyContinue | Select-Object -First 1
if ($slnFile -and -not $SkipTests) {
    # Warnings already fail the build: generated csproj files set TreatWarningsAsErrors (MTP's dotnet test rejects -warnaserror).
    # From the app root: its global.json selects Microsoft.Testing.Platform, which `--solution` needs (so `vibe check`
    # works from any folder).
    Push-Location -LiteralPath $repoRoot
    try { & dotnet test --solution $slnFile.FullName | Out-Host } finally { Pop-Location }
    if ($LASTEXITCODE -ne 0) {
        $testsPassed = $false
        $violations.Add("Automated Test Suite Failed: dotnet test returned exit code $LASTEXITCODE")
    }
}

$passed = ($violations.Count -eq 0) -and $testsPassed

if ($Hook) {
    if ($passed) { exit 0 }
    [Console]::Error.WriteLine("Nov-XS UI audit failed after this edit ($($violations.Count) violation(s)); fix before moving on:")
    foreach ($v in $violations) { [Console]::Error.WriteLine("  - $v") }
    [Console]::Error.WriteLine('Rules: AGENTS.md (5 Iron Laws), docs/UI_ANTI_BREAKAGE_SYSTEM.md.')
    exit 2
}

if ($Json) {
    [PSCustomObject]@{
        Passed     = $passed
        TestsRun   = [bool]($slnFile -and -not $SkipTests)
        Violations = $violations
    } | ConvertTo-Json -Compress
} else {
    if ($passed) {
        $tests = if ($slnFile -and -not $SkipTests) { 'tests green with 0 warnings' } else { 'tests not run' }
        Write-Output "✅ DoD Gate Audit PASSED (0 monolith/isolation/token/z-index/secret violations; $tests)."
    } else {
        Write-Output "❌ DoD Gate Audit FAILED ($($violations.Count) violation(s)):"
        foreach ($v in $violations) {
            Write-Output "  - $v"
        }
    }
}

if (-not $passed) { exit 1 }
