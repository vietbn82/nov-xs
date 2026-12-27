#!/usr/bin/env pwsh
# Nov-XS 1-Word CLI:
#   ./vibe.ps1 new <AppName> [FirstSlice] [-Layout <Name>] [-Theme <Name>] [-Mission <Text>] -> Scaffold app in ../<AppName> (default)
#   ./vibe.ps1 new <AppName> -Here          -> Scaffold app right here in current folder
#   ./vibe.ps1 layout [preview|list|apply]  -> Preview and apply 10 structural layout archetypes
#   ./vibe.ps1 theme [preview|list|apply]   -> Preview and apply 22+ studio-grade UI themes
#   ./vibe.ps1 slice <SliceName>            -> Add a new vertical slice + isolated UI component
#   ./vibe.ps1 run                          -> Run the .NET 10 app
#   ./vibe.ps1 check [-SkipBrowser]         -> Run tests + Unbreakable UI audit + headless browser suite (fails without Node)
#   ./vibe.ps1 upgrade [TemplatePath]       -> Refresh toolkit files from a newer Nov-XS template
#   ./vibe.ps1 publish                      -> Build a container image (SDK, no Dockerfile); tarball when Docker is off
param(
    [Parameter(Position = 0)]
    [ValidateSet('new', 'slice', 'run', 'check', 'theme', 'layout', 'upgrade', 'publish', 'selftest', 'help')]
    [string]$Command = 'help',

    [Parameter(Position = 1)]
    [string]$Name = '',

    [Parameter(Position = 2)]
    [string]$SliceOrDesc = '',

    [string]$Theme = '',
    [string]$Layout = '',
    [string]$Mission = '',

    [switch]$Here,

    [switch]$SkipBrowser,

    # upgrade: exit 1 when your copies differ from the template or template files are missing (CI, selftest).
    [switch]$Strict
)
$ErrorActionPreference = 'Stop'
$root = $PSScriptRoot

. "$root/.specify/scripts/powershell/common.ps1"

switch ($Command) {
    'new' {
        if (-not $Name) { $Name = Read-Host "App Name (e.g. PulseNotes)" }
        # A name or a path: "PulseNotes" goes next to the toolkit, "C:\Apps\PulseNotes" or "./out/PulseNotes" goes there.
        $path = $Name.Trim().TrimEnd('\', '/')
        $folderName = [System.IO.Path]::GetFileName($path) # literal: Split-Path -Leaf would resolve '.' and '..' to real folders
        if (-not $folderName -or $folderName -in '.', '..' -or $folderName -match ':$') { throw "'$Name' does not name a folder for the app. Example: ./vibe.ps1 new PulseNotes" }
        $cleanName = ConvertTo-PascalIdentifier $folderName 'VibeApp'
        $firstSlice = ConvertTo-PascalIdentifier $(if ($SliceOrDesc) { $SliceOrDesc } else { 'Items' }) 'Items'
        if (-not $Layout) { $Layout = 'bento-grid' }
        if (-not $Mission) { $Mission = "$cleanName application" }
        $target = if ($Here) { $root }
            elseif ($path -match '[\\/]') { [System.IO.Path]::GetFullPath($path, (Get-Location).Path) }
            elseif ((Split-Path $root -Leaf) -ieq $folderName -or (Split-Path $root -Leaf) -ieq $cleanName) { $root }
            else { Join-Path (Split-Path $root -Parent) $folderName }
        $initGit = ($target -ne $root)
        # Never scaffold over something else (a typo can point at a parent folder or another project).
        if ($initGit -and (Test-Path -LiteralPath $target) -and @(Get-ChildItem -LiteralPath $target -Force | Where-Object Name -ne '.git').Count) {
            throw "Folder '$target' already exists and is not empty. Pick a new name or an empty folder."
        }

        if ($Theme -in @('pick', 'preview')) {
            & "$root/.agents/skills/ui-theme/scripts/theme-manager.ps1" preview
            $chosen = Read-Host "Enter Theme ID from gallery (or press Enter for deep-space)"
            $Theme = if ($chosen) { $chosen.Trim() } else { 'deep-space' }
        } elseif (-not $Theme) {
            $Theme = 'deep-space'
        }

        & "$root/.agents/skills/vibe-init/scripts/scaffold-project.ps1" `
            -ProjectName $cleanName `
            -FirstSlice $firstSlice `
            -Mission $Mission `
            -TargetRoot $target `
            -Theme $Theme `
            -Layout $Layout `
            -InitGit:$initGit
        if ($target -ne $root) {
            Write-Host "`n🚀 Success! Created new project at: $target (Layout: $Layout, Theme: $Theme)" -ForegroundColor Green
            Write-Host "To start working in your new project:" -ForegroundColor Cyan
            Write-Host "  cd `"$target`"" -ForegroundColor White
            Write-Host "  ./vibe.ps1 run`n" -ForegroundColor White
        }
    }
    'layout' {
        $action = if ($Name) { $Name } else { 'list' }
        $ly = if ($SliceOrDesc) { $SliceOrDesc } else { $Layout }
        & "$root/.agents/skills/ui-theme/scripts/layout-manager.ps1" -Action $action -Layout $ly -TargetRoot $root
    }
    'theme' {
        $action = if ($Name) { $Name } else { 'list' }
        $th = if ($SliceOrDesc) { $SliceOrDesc } elseif ($Theme) { $Theme } else { '' }
        & "$root/.agents/skills/ui-theme/scripts/theme-manager.ps1" -Action $action -Theme $th -TargetRoot $root
    }
    'slice' {
        if (-not $Name) { $Name = Read-Host "Slice Name (e.g. Bookmarks)" }
        $cleanSlice = ConvertTo-PascalIdentifier $Name 'Items'
        $desc = if ($SliceOrDesc) { $SliceOrDesc } else { "$cleanSlice feature slice" }
        & "$root/.agents/skills/lean-slice/scripts/new-slice.ps1" -SliceName $cleanSlice -Description $desc -TargetRoot $root
    }
    'run' {
        $proj = Get-ChildItem -Path "$root/src" -Filter "*.csproj" -Recurse -ErrorAction SilentlyContinue | Select-Object -First 1
        if (-not $proj) { Write-Error "No app found yet. Run: ./vibe.ps1 new MyApp"; exit 1 }
        dotnet run --project $proj.FullName
    }
    'publish' {
        $proj = Get-ChildItem -Path "$root/src" -Filter "*.csproj" -Recurse -ErrorAction SilentlyContinue | Select-Object -First 1
        if (-not $proj) { Write-Error "No app found yet. Run: ./vibe.ps1 new MyApp"; exit 1 }
        $image = [System.IO.Path]::GetFileNameWithoutExtension($proj.Name).ToLowerInvariant()
        $publishArgs = @('publish', $proj.FullName, '-c', 'Release', '/t:PublishContainer')
        $dockerUp = (Get-Command docker -ErrorAction SilentlyContinue) -and ((docker info --format '{{.ServerVersion}}' 2>$null) -and $LASTEXITCODE -eq 0)
        if (-not $dockerUp) {
            # No daemon: write an OCI tarball instead (load it later with `docker load -i`).
            $publishArgs += "-p:ContainerArchiveOutputPath=$root/artifacts/$image.tar.gz"
        }
        dotnet @publishArgs
        if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
        if ($dockerUp) {
            Write-Host "Image: ${image}:latest. Run it (data persists in the volume):" -ForegroundColor Green
            Write-Host "  docker run --rm -p 8080:8080 -v ${image}-data:/home/app ${image}:latest" -ForegroundColor Cyan
        } else {
            Write-Host "Docker not running: wrote artifacts/$image.tar.gz (docker load -i artifacts/$image.tar.gz)" -ForegroundColor Yellow
        }
    }
    'check' {
        $proj = Get-ChildItem -Path "$root/src" -Filter "*.csproj" -Recurse -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($proj) {
            # Stop this app's own running copy (`vibe run` locks its build output on Windows), never a namesake:
            # only processes started from this project's bin folder.
            $appName = [System.IO.Path]::GetFileNameWithoutExtension($proj.Name)
            $bin = Join-Path $proj.DirectoryName 'bin'
            Get-Process -Name $appName -ErrorAction SilentlyContinue |
                Where-Object { $_.Path -and $_.Path.StartsWith($bin, [StringComparison]::OrdinalIgnoreCase) } | Stop-Process -Force
            if ($IsWindows) {
                Get-CimInstance Win32_Process -ErrorAction SilentlyContinue |
                    Where-Object { $_.CommandLine -and $_.CommandLine.Contains((Join-Path $bin ''), [StringComparison]::OrdinalIgnoreCase) -and $_.CommandLine -like "*$appName.dll*" -and $_.ProcessId -ne $PID } |
                    ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
            }
        }
        & "$root/.agents/skills/ui-dod-audit/scripts/audit-dod.ps1" -TargetRoot $root
        if ($LASTEXITCODE) { exit $LASTEXITCODE }
        $webRoot = Find-WebRoot $root
        $suite = Join-Path $root '.agents/skills/ui-dod-audit/scripts/browser-audit.mjs'
        if (-not $webRoot -or $SkipBrowser) {
            Write-Host "skipped: browser suite ($(if ($SkipBrowser) { '-SkipBrowser' } else { 'no app here' }))" -ForegroundColor DarkYellow
        } elseif (-not (Get-Command node -ErrorAction SilentlyContinue)) {
            # Fail closed: a gate that quietly skips half its checks still reads as green.
            Write-Host "❌ browser suite needs Node.js 22+ and Chrome/Edge (or CHROME_PATH). Install them, or pass -SkipBrowser to skip it explicitly." -ForegroundColor Red
            exit 1
        } else {
            # The test step just built the app: the suite also runs its CRUD + AI flows against the real backend.
            $appArgs = if ($proj) { @('--app-dll', (Join-Path $proj.DirectoryName "bin/Debug/net10.0/$appName.dll")) } else { @() }
            node $suite --web-root $webRoot --out (Join-Path $root '.ui-audit') @appArgs
            if ($LASTEXITCODE) { exit $LASTEXITCODE }
        }
    }
    'upgrade' {
        $stampPath = Join-Path $root '.specify/template.json'
        $from = if ($Name) { $Name } elseif (Test-Path -LiteralPath $stampPath) { (Get-Content -LiteralPath $stampPath -Raw | ConvertFrom-Json).source } else { '' }
        if (-not $from -or -not (Test-Path -LiteralPath $from)) { throw "Template not found ('$from'). Run: ./vibe.ps1 upgrade <path-to-nov-xs>" }
        # Load the helpers from the *new* template so upgrade logic fixes apply immediately.
        . (Join-Path $from '.specify/scripts/powershell/common.ps1')
        $result = Invoke-TemplateUpgrade -AppRoot $root -TemplateRoot (Resolve-Path -LiteralPath $from).Path
        Write-Host "Updated $($result.Updated.Count) toolkit file(s) from $from" -ForegroundColor Green
        $result.Updated | ForEach-Object { Write-Host "  ~ $_" -ForegroundColor DarkGray }
        if ($result.Diverged.Count) {
            Write-Host "Your copies differ from the template (not touched; merge by hand if you want the changes):" -ForegroundColor Yellow
            $result.Diverged | ForEach-Object { Write-Host "  ! $_" -ForegroundColor Yellow }
        }
        if ($result.Missing.Count) {
            Write-Host "New in the template, not in your app (copy them if you want them, then wire them up):" -ForegroundColor Yellow
            $result.Missing | ForEach-Object { Write-Host "  + $_" -ForegroundColor Yellow }
        }
        Write-Host "Next: review with git diff (local edits to toolkit/framework files are replaced), then ./vibe.ps1 check" -ForegroundColor Cyan
        if ($Strict -and ($result.Diverged.Count -or $result.Missing.Count)) { exit 1 }
    }
    'selftest' {
        # Toolkit self-test, the CI steps on this machine: golden app tests, then a fresh app (+ a second slice) in a
        # temp folder, its full gate (tests, UI audit, browser suite, e2e tests) and an upgrade that must report nothing.
        # ./vibe.ps1 selftest [<folder to keep the app in>] [-SkipBrowser]
        $golden = Get-GoldenRoot $root
        if (-not (Test-Path -LiteralPath $golden -PathType Container)) { throw 'selftest runs inside the Nov-XS toolkit (no golden app here).' }
        $clock = [System.Diagnostics.Stopwatch]::StartNew()
        $step = {
            param([string]$Title, [scriptblock]$Body)
            Write-Host "`n▶ $Title" -ForegroundColor Cyan
            $global:LASTEXITCODE = 0
            & $Body
            if ($LASTEXITCODE) { throw "selftest failed at '$Title' (exit $LASTEXITCODE)" }
        }
        $keep = [bool]$Name
        $appDir = if ($keep) { [System.IO.Path]::GetFullPath($Name, (Get-Location).Path) } else { Join-Path ([System.IO.Path]::GetTempPath()) "novxs-selftest-$([guid]::NewGuid().ToString('N').Substring(0, 8))/SelfTestApp" }
        try {
            # From the golden folder: its global.json selects Microsoft.Testing.Platform, which `--solution` needs.
            & $step 'Golden app: dotnet test' { Push-Location $golden; try { dotnet test --solution NovApp.slnx } finally { Pop-Location } }
            & $step "Scaffold $appDir and add a second slice" { & "$root/vibe.ps1" new $appDir -Mission 'Nov-XS self-test'; & (Join-Path $appDir 'vibe.ps1') slice Notes }
            & $step 'Gate: tests + UI audit + browser suite + e2e tests' { & (Join-Path $appDir 'vibe.ps1') check -SkipBrowser:$SkipBrowser }
            & $step 'Upgrade on a fresh app reports nothing' { & (Join-Path $appDir 'vibe.ps1') upgrade $root -Strict }
            Write-Host "`n✅ selftest passed in $([int]$clock.Elapsed.TotalSeconds)s$(if ($keep) { " (app kept at $appDir)" })" -ForegroundColor Green
        } finally {
            if (-not $keep) {
                try { Remove-Item -LiteralPath (Split-Path $appDir -Parent) -Recurse -Force -ErrorAction Stop }
                catch { Write-Host "note: could not delete $(Split-Path $appDir -Parent): $($_.Exception.Message)" -ForegroundColor DarkYellow }
            }
        }
    }
    default {
        Write-Host "`n⚡ Nov-XS Vibe Commands:" -ForegroundColor Cyan
        Write-Host "  ./vibe.ps1 new MyApp          # Create ../MyApp sibling with fresh Git repo (default)"
        Write-Host "  ./vibe.ps1 new MyApp -Theme X # Create app with theme (e.g. deep-space, or -Theme pick)"
        Write-Host "  ./vibe.ps1 new MyApp -Mission 'Track daily habits' # Seed constitution + first slice spec"
        Write-Host "  ./vibe.ps1 theme preview      # Open interactive browser theme studio"
        Write-Host "  ./vibe.ps1 theme list         # List all 22+ studio-grade themes"
        Write-Host "  ./vibe.ps1 theme apply <Name> # Apply theme to active project"
        Write-Host "  ./vibe.ps1 layout preview     # Open the layout archetype gallery"
        Write-Host "  ./vibe.ps1 layout list        # List the 10 layout archetypes"
        Write-Host "  ./vibe.ps1 layout apply <Id>  # Apply a layout to the active project"
        Write-Host "  ./vibe.ps1 slice Bookmarks    # Add a new feature slice + UI card"
        Write-Host "  ./vibe.ps1 run                # Start the web app"
        Write-Host "  ./vibe.ps1 check              # Run tests & UI anti-breakage check"
        Write-Host "  ./vibe.ps1 upgrade            # Pull newer Nov-XS toolkit files into this app"
        Write-Host "  ./vibe.ps1 publish            # Build a container image (no Dockerfile needed)"
        Write-Host "  ./vibe.ps1 selftest           # Toolkit only: the CI steps on this machine (golden + fresh app + gate)`n"
    }
}
