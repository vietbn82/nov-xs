#!/usr/bin/env pwsh
# Removes a vertical slice: the inverse of new-slice.ps1. Deletes Features/<Slice>, its component, its tests and its e2e
# test, and unwires it from Program.cs and index.html. The platform tests (tests/<App>.Tests/Infrastructure) are written
# against one slice; when that slice goes they move to the first remaining one. The spec folder and stored rows stay.
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string]$SliceName,
    [string]$TargetRoot = '',
    # Delete even when the slice's files have uncommitted changes (git can't bring those back).
    [switch]$Force
)
$ErrorActionPreference = 'Stop'

$repoRoot = if ($TargetRoot) { (Resolve-Path -LiteralPath $TargetRoot).Path } else { (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '../../../..')).Path }
. (Join-Path $repoRoot '.specify/scripts/powershell/common.ps1')

$program = Get-ChildItem -Path (Join-Path $repoRoot 'src/*/Program.cs') -File -ErrorAction SilentlyContinue | Select-Object -First 1
if (-not $program) { throw "No app found in $repoRoot. Run: ./vibe.ps1 new MyApp" }
$projectDir = $program.Directory.FullName
$app = $program.Directory.Name
$utf8 = [System.Text.UTF8Encoding]::new($false)
$read = { param($Path) [System.IO.File]::ReadAllText($Path, [System.Text.Encoding]::UTF8) }

$SliceName = ConvertTo-PascalIdentifier $SliceName 'Slice'
$slug = ConvertTo-KebabCase $SliceName
$progRaw = & $read $program.FullName
$slices = @([regex]::Matches($progRaw, '(?m)^\s*builder\.Services\.Add(\w+)Slice\(\);') | ForEach-Object { $_.Groups[1].Value })
if ($slices -cnotcontains $SliceName) { throw "No slice named '$SliceName'. Slices: $($slices -join ', ')." }
$remaining = @($slices | Where-Object { $_ -cne $SliceName })
if (-not $remaining.Count) { throw "'$SliceName' is the only slice; an app keeps at least one (the platform tests run against it). Add another first: ./vibe.ps1 slice <Name>" }

# Exactly the files new-slice.ps1 creates (Test-GoldenSliceFile, renamed).
$paths = @(
    (Join-Path $projectDir "Features/$SliceName"),
    (Join-Path $projectDir "wwwroot/components/slice-$slug.js"),
    (Join-Path $repoRoot "tests/$app.Tests/Features/${SliceName}Tests.cs"),
    (Join-Path $repoRoot "tests/e2e/$slug.e2e.mjs")
) | Where-Object { Test-Path -LiteralPath $_ }

if (-not $Force -and (Get-Command git -ErrorAction SilentlyContinue) -and (Test-Path -LiteralPath (Join-Path $repoRoot '.git'))) {
    $dirty = @(git -C $repoRoot status --porcelain -- @($paths) 2>$null)
    if ($dirty) {
        throw "These slice files have changes git doesn't have yet, so deleting them can't be undone:`n$($dirty -join "`n")`nCommit them first, or pass -Force to delete anyway."
    }
}

# Platform tests on this slice move to the first remaining one. Only the spots the slice token is generated into are
# rewritten (/api/x, x_create, x://, "list x", "... to x", XTestData, Features.X, AddXSlice ...), never a bare word:
# a slice named Notes must not touch the notes field.
$infra = @(Get-ChildItem -Path (Join-Path $repoRoot "tests/$app.Tests/Infrastructure") -Filter '*.cs' -File -ErrorAction SilentlyContinue)
$target = $remaining[0]; $targetSlug = ConvertTo-KebabCase $target
$o = [regex]::Escape($SliceName); $s = [regex]::Escape($slug)
$rules = @(
    @("(?<=^|[^A-Za-z0-9_]|Add|Map|Save)$o(?=TestData\b|Item\b|Endpoints\b|Slice\b|Request\b|Tests\b)", $target),
    @("(?<=\bFeatures\.)$o\b", $target),
    @("(?<=/api/)$s(?=[`"/?])", $targetSlug),
    @("(?<=[`"\s(])$s(?=_[a-z]|://)", $targetSlug),
    @("(?<=`"(list|find|search|add|create)\b[^`"\n]*\s)$s(?=`")", $targetSlug)
)
$retargeted = @(foreach ($file in $infra) {
    $raw = & $read $file.FullName; $new = $raw
    foreach ($r in $rules) { $new = [regex]::Replace($new, $r[0], $r[1]) }
    if ($new -cne $raw) { [System.IO.File]::WriteAllText($file.FullName, $new, $utf8); $file.Name }
})

# Unwire: drop the lines new-slice.ps1 added, and one of the blank lines that then sit together.
$dropLines = {
    param($Path, [string[]]$Patterns)
    $raw = & $read $Path
    $nl = if ($raw -match "`r`n") { "`r`n" } else { "`n" }
    $lines = [System.Collections.Generic.List[string]]::new([string[]]($raw -split "\r?\n"))
    for ($i = $lines.Count - 1; $i -ge 0; $i--) {
        if ($Patterns | Where-Object { $lines[$i] -match $_ }) {
            $lines.RemoveAt($i)
            if ($i -gt 0 -and $i -lt $lines.Count -and -not $lines[$i].Trim() -and -not $lines[$i - 1].Trim()) { $lines.RemoveAt($i) }
        }
    }
    [System.IO.File]::WriteAllText($Path, ($lines -join $nl), $utf8)
}
& $dropLines $program.FullName @("^\s*using\s+$([regex]::Escape($app))\.Features\.$o;\s*$", "^\s*builder\.Services\.Add${o}Slice\(\);\s*$", "^\s*app\.Map${o}Endpoints\(\);\s*$")
$index = Join-Path $projectDir 'wwwroot/index.html'
if (Test-Path -LiteralPath $index) { & $dropLines $index @("^\s*<script[^>]*src=[`"']/components/slice-$s\.js[`"'][^>]*></script>\s*$", "^\s*<slice-$s></slice-$s>\s*$") }

foreach ($p in $paths) { Remove-Item -LiteralPath $p -Recurse -Force }

$spec = Get-ChildItem -Path (Join-Path $repoRoot 'specs') -Directory -Filter "*-$slug" -ErrorAction SilentlyContinue | Select-Object -First 1
[pscustomobject]@{
    Removed    = @($paths | ForEach-Object { [System.IO.Path]::GetRelativePath($repoRoot, $_).Replace('\', '/') })
    Unwired    = @('Program.cs', 'index.html')
    Retargeted = $(if ($retargeted) { "$($retargeted -join ', ') now test $target" } else { '' })
    SpecKept   = $(if ($spec) { [System.IO.Path]::GetRelativePath($repoRoot, $spec.FullName).Replace('\', '/') } else { '' })
    Slices     = $remaining
} | ConvertTo-Json -Compress
