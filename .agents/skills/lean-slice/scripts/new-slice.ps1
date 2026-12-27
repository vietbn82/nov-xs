#!/usr/bin/env pwsh
# Adds a Lean SpecKit vertical slice: specs/###-<slice> + a renamed copy of the golden app's 'Sample' slice
# (Features/<Slice>, <slice-*> Web Component, xUnit tests) + Program.cs / index.html wiring.
# -Fields "Author!, Year:int(1450-2100), Read:bool" adds typed fields (grammar: ConvertFrom-FieldSpec in common.ps1).
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string]$SliceName,
    [string]$Description = '',
    [string]$ProjectName = '',
    [string]$TargetRoot = '',
    [string]$Fields = ''
)
$ErrorActionPreference = 'Stop'

$repoRoot = if ($TargetRoot) {
    (Resolve-Path -LiteralPath $TargetRoot).Path
} else {
    (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '../../../..')).Path
}
. (Join-Path $repoRoot '.specify/scripts/powershell/common.ps1')

$SliceName = ConvertTo-PascalIdentifier $SliceName 'Slice'
Assert-SliceName $SliceName $repoRoot
# Parse the fields before writing anything: a typo fails here, not halfway through.
$fieldList = if ($Fields) { @(ConvertFrom-FieldSpec $Fields $SliceName) } else { @() }
if ($fieldList.Count -and (Test-Path -Path (Join-Path $repoRoot "src/*/Features/$SliceName"))) {
    throw "Slice '$SliceName' already exists; -Fields only shapes a new slice. Add fields by hand (see the remarks on ${SliceName}Item in ${SliceName}Models.cs)."
}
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
        $utf8NoBom = [System.Text.UTF8Encoding]::new($false)

        # 3. Slice files from the golden app's 'Sample' slice: Features/<Slice>/*, tests, <slice-*> component.
        $golden = Get-GoldenRoot $repoRoot
        if (-not (Test-Path -LiteralPath $golden -PathType Container)) {
            throw "Golden app not found at $golden. Refresh the toolkit: ./vibe.ps1 upgrade <path-to-nov-xs>"
        }
        $sliceFiles = @(Get-GoldenFiles $golden | Where-Object { Test-GoldenSliceFile $_ })
        $created = @(Copy-Renamed $golden $repoRoot $sliceFiles $ProjectName $SliceName $routeSlug)

        $compFile = $created | Where-Object { $_ -like "*slice-$routeSlug.js" } | Select-Object -First 1
        if ($compFile) {
            # The golden subtitle reads "Sample vertical slice" (now "<Slice> vertical slice"); swap in the escaped description.
            $safeDesc = $Description.Replace('&', '&amp;').Replace('\', '&#92;').Replace('<', '&lt;').Replace('>', '&gt;').Replace('"', '&quot;').Replace("'", '&#39;').Replace('`', '').Replace('$', '')
            $compJs = [System.IO.File]::ReadAllText($compFile).Replace(">$SliceName vertical slice<", ">$safeDesc<")
            [System.IO.File]::WriteAllText($compFile, $compJs, $utf8NoBom)
        }

        if ($fieldList.Count) {
            $modelsFile = $created | Where-Object { $_ -like "*${SliceName}Models.cs" } | Select-Object -First 1
            Add-SliceFields $modelsFile $compFile $fieldList
            $spec = $specJson.SPEC_FILE
            [System.IO.File]::AppendAllText($spec, "`n## Fields`n`nEvery item also has Title (required, up to 200 characters) and Notes.`n`n$((Format-FieldSpecLines $fieldList) -join "`n")`n", $utf8NoBom)
        }

        # 4. Wire the component into index.html
        $indexPath = Join-Path $projectDir 'wwwroot/index.html'
        if (Test-Path -LiteralPath $indexPath -PathType Leaf) {
            $indexRaw = [System.IO.File]::ReadAllText($indexPath, [System.Text.Encoding]::UTF8)
            if ($indexRaw -notmatch "/components/slice-$routeSlug\.js[""']") { # whole name: slice-orders.js is not slice-pizza-slice-orders.js
                $indexRaw = $indexRaw.Replace('</head>', "  <script type=`"module`" src=`"/components/slice-$routeSlug.js`"></script>`n</head>")
            }
            if ($indexRaw -notmatch "<slice-$routeSlug>") {
                $indexRaw = $indexRaw.Replace('</main>', "    <slice-$routeSlug></slice-$routeSlug>`n  </main>")
            }
            [System.IO.File]::WriteAllText($indexPath, $indexRaw, $utf8NoBom)
        }

        # 5. Wire the slice into Program.cs (it registers its own store + service via Add<Slice>Slice()).
        $programPath = Join-Path $projectDir 'Program.cs'
        if (Test-Path -LiteralPath $programPath -PathType Leaf) {
            $progRaw = [System.IO.File]::ReadAllText($programPath, [System.Text.Encoding]::UTF8)
            if ($progRaw -notmatch "Map${SliceName}Endpoints") {
                $progRaw = "using $ProjectName.Features.$SliceName;`n" + $progRaw
                $progRaw = $progRaw.Replace('var app = builder.Build();', "builder.Services.Add${SliceName}Slice();`n`nvar app = builder.Build();")
                $progRaw = $progRaw.Replace('app.Run();', "app.Map${SliceName}Endpoints();`n`napp.Run();")
                [System.IO.File]::WriteAllText($programPath, $progRaw, $utf8NoBom)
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
