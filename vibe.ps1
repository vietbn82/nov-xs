#!/usr/bin/env pwsh
# Nov-XS 1-Word CLI:
#   ./vibe.ps1 new <AppName> [FirstSlice] [-Layout <Name>] [-Theme <Name>] [-Mission <Text>] -> Scaffold app in ../<AppName> (default)
#   ./vibe.ps1 new <AppName> -Here          -> Scaffold app right here in current folder
#   ./vibe.ps1 layout [preview|list|apply]  -> Preview and apply 10 structural layout archetypes
#   ./vibe.ps1 theme [preview|list|apply]   -> Preview and apply 22+ studio-grade UI themes
#   ./vibe.ps1 slice <SliceName> [-Fields "Author!, Year:int(1450-2100), Read:bool, Genre:enum(a|b)"]
#                                           -> Add a new vertical slice (typed fields optional) + isolated UI component
#   ./vibe.ps1 slice <SliceName> -Remove [-Force] -> Delete a slice and unwire it (refuses uncommitted changes without -Force)
#   ./vibe.ps1 run                          -> Run the .NET 10 app
#   ./vibe.ps1 dev                          -> Run it with hot reload + the static UI audit on every save in wwwroot
#   ./vibe.ps1 check [-SkipBrowser]         -> Run tests + Unbreakable UI audit + headless browser suite (fails without Node)
#   ./vibe.ps1 check -Quick                 -> Static UI audit only (seconds)
#   ./vibe.ps1 doctor                       -> Check this machine and app (SDK, Node, Chrome, AI key), with a fix per problem
#   ./vibe.ps1 upgrade [TemplatePath]       -> Refresh toolkit files from a newer Nov-XS template
#   ./vibe.ps1 publish                      -> Build a container image (SDK, no Dockerfile); tarball when Docker is off
param(
    [Parameter(Position = 0)]
    [ValidateSet('new', 'slice', 'run', 'dev', 'check', 'theme', 'layout', 'upgrade', 'publish', 'selftest', 'doctor', 'help')]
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
    [switch]$Strict,
    [switch]$Quick,
    [switch]$Remove,
    [switch]$SkipGolden,
    [switch]$Force,
    # Typed fields for a new slice (slice, or new's first slice): "Name[!][:type], ..."; ! = required.
    # Types: text[(max)] longtext[(max)] int[(min-max)] decimal[(min-max)] bool date email url enum(a|b|c)
    [string]$Fields = ''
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
            -Fields $Fields `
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
        if ($Remove) {
            try { $r = & "$root/.agents/skills/lean-slice/scripts/remove-slice.ps1" -SliceName $cleanSlice -TargetRoot $root -Force:$Force | ConvertFrom-Json }
            catch { Write-Host "❌ $($_.Exception.Message)" -ForegroundColor Red; exit 1 }
            Write-Host "🗑️  Removed $cleanSlice and unwired it from Program.cs and index.html:" -ForegroundColor Green
            $r.Removed | ForEach-Object { Write-Host "   - $_" }
            if ($r.Retargeted) { Write-Host "   Platform tests: $($r.Retargeted)." }
            if ($r.SpecKept) { Write-Host "   Kept $($r.SpecKept) (history) and any stored rows; delete them yourself if unwanted." -ForegroundColor DarkGray }
            Write-Host "   Slices now: $($r.Slices -join ', '). Next: ./vibe.ps1 check"
            break
        }
        $desc = if ($SliceOrDesc) { $SliceOrDesc } else { "$cleanSlice feature slice" }
        & "$root/.agents/skills/lean-slice/scripts/new-slice.ps1" -SliceName $cleanSlice -Description $desc -TargetRoot $root -Fields $Fields
    }
    'run' {
        $proj = Get-ChildItem -Path "$root/src" -Filter "*.csproj" -Recurse -ErrorAction SilentlyContinue | Select-Object -First 1
        if (-not $proj) { Write-Error "No app found yet. Run: ./vibe.ps1 new MyApp"; exit 1 }
        dotnet run --project $proj.FullName
    }
    'dev' {
        # The inner loop: the app under dotnet watch (hot reload for C#, CSS and JS) and the static UI audit again on
        # every save in wwwroot, so a broken UI rule shows up seconds after the edit. Ctrl+C stops both.
        $proj = Get-ChildItem -Path "$root/src" -Filter "*.csproj" -Recurse -ErrorAction SilentlyContinue | Select-Object -First 1
        if (-not $proj) { Write-Error "No app found yet. Run: ./vibe.ps1 new MyApp"; exit 1 }
        $audit = Join-Path $root '.agents/skills/ui-dod-audit/scripts/audit-dod.ps1'
        $watcher = [System.IO.FileSystemWatcher]::new((Find-WebRoot $root))
        $watcher.IncludeSubdirectories = $true
        $watcher.NotifyFilter = [System.IO.NotifyFilters]'LastWrite, FileName'
        $app = Start-Process dotnet -ArgumentList 'watch', '--project', $proj.FullName, 'run' -WorkingDirectory $root -NoNewWindow -PassThru
        Write-Host "UI audit runs on every save in wwwroot. Full gate before you're done: ./vibe.ps1 check" -ForegroundColor DarkGray
        try {
            while (-not $app.HasExited) {
                $change = $watcher.WaitForChanged([System.IO.WatcherChangeTypes]::All, 500)
                if ($change.TimedOut -or $change.Name -notmatch '\.(js|css|html)$') { continue }
                do { $more = $watcher.WaitForChanged([System.IO.WatcherChangeTypes]::All, 300) } until ($more.TimedOut) # one audit per burst
                Write-Host "`n🔎 UI audit after $($change.Name) changed" -ForegroundColor Cyan
                & $audit -TargetRoot $root -SkipTests | Out-Host
            }
        } finally {
            if (-not $app.HasExited) { $app.Kill($true) } # dotnet watch and the app it started
            $watcher.Dispose()
        }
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
        if ($Quick) {
            # Seconds, not minutes: the static UI audit only (sizes, isolation, tokens, secrets). No build, tests or browser.
            & "$root/.agents/skills/ui-dod-audit/scripts/audit-dod.ps1" -TargetRoot $root -SkipTests
            exit $LASTEXITCODE
        }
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
    'doctor' {
        # What Nov-XS needs on this machine (and in this app), each missing piece with its fix. Exit 1 if one is required.
        $rows = [System.Collections.Generic.List[object]]::new()
        $add = { param($Status, $Item, $Detail, $Fix = '') $rows.Add([pscustomobject]@{ Status = $Status; Item = $Item; Detail = $Detail; Fix = $Fix }) }
        $ps = $PSVersionTable.PSVersion
        if ($ps -ge [version]'7.4') { & $add 'ok' 'PowerShell' "$ps" } else { & $add 'missing' 'PowerShell' "$ps (need 7.4+)" 'Install PowerShell 7.4+: https://aka.ms/powershell' }
        $sdks = if (Get-Command dotnet -ErrorAction SilentlyContinue) { @(dotnet --list-sdks 2>$null | ForEach-Object { ($_ -split ' ')[0] }) } else { @() }
        $sdk = $sdks | Where-Object { $_ -match '^10\.' } | Select-Object -Last 1
        if ($sdk) { & $add 'ok' '.NET SDK' $sdk } else { & $add 'missing' '.NET SDK' $(if ($sdks) { "only $($sdks -join ', ')" } else { 'not found' }) 'Install the .NET 10 SDK: https://dot.net/download' }
        $node = if (Get-Command node -ErrorAction SilentlyContinue) { "$(node --version 2>$null)".Trim() }
        if ($node -match '^v(\d+)\.' -and [int]$Matches[1] -ge 22) { & $add 'ok' 'Node.js' $node }
        else { & $add 'missing' 'Node.js' $(if ($node) { "$node (need 22+)" } else { 'not found' }) 'Install Node.js 22+ (it runs the browser suite): https://nodejs.org' }
        # Same search order as the browser suite (browser-audit.mjs).
        $chrome = @($env:CHROME_PATH, 'C:/Program Files/Google/Chrome/Application/chrome.exe', 'C:/Program Files (x86)/Microsoft/Edge/Application/msedge.exe',
            '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome', '/usr/bin/google-chrome', '/usr/bin/chromium', '/usr/bin/chromium-browser') |
            Where-Object { $_ -and (Test-Path -LiteralPath $_) } | Select-Object -First 1
        if ($chrome) { & $add 'ok' 'Chrome / Edge' $chrome } else { & $add 'missing' 'Chrome / Edge' 'not found' 'Install Chrome or Edge, or set CHROME_PATH (the headless browser suite drives it)' }
        $git = if (Get-Command git -ErrorAction SilentlyContinue) { "$(git --version 2>$null)" -replace '^git version ', '' }
        if ($git) { & $add 'ok' 'git' $git } else { & $add 'optional' 'git' 'not found' 'Install git: vibe new starts a repo, upgrade records the toolkit commit' }
        $docker = (Get-Command docker -ErrorAction SilentlyContinue) -and ((docker info --format '{{.ServerVersion}}' 2>$null) -and $LASTEXITCODE -eq 0)
        if ($docker) { & $add 'ok' 'Docker' 'running' } else { & $add 'optional' 'Docker' 'not running' 'Only for vibe publish to load the image; without it publish writes a tarball' }

        $proj = Get-ChildItem -Path "$root/src" -Filter '*.csproj' -Recurse -ErrorAction SilentlyContinue | Select-Object -First 1
        if (-not $proj) {
            & $add 'info' 'App' 'none here (this is the toolkit)' 'Create one: ./vibe.ps1 new MyApp'
        } else {
            & $add 'ok' 'App' $proj.BaseName
            $secrets = if ($sdk) { @(dotnet user-secrets list --project $proj.FullName 2>$null) } else { @() }
            $setting = { param($Key) $line = $secrets | Where-Object { $_ -match "^Ai:$Key\s*=" } | Select-Object -First 1
                if ($line) { ($line -split '=', 2)[1].Trim() } else { [Environment]::GetEnvironmentVariable("Ai__$Key") } }
            $model = & $setting 'Model'
            $project = "--project src/$($proj.BaseName)"
            if (-not $model) { & $add 'info' 'AI provider' 'offline agent (deterministic, no key, no cost)' "Real model: dotnet user-secrets set Ai:Model <model> $project, then Ai:ApiKey (or Ai:Endpoint for Ollama)" }
            elseif ((& $setting 'ApiKey') -or (& $setting 'Endpoint')) { & $add 'ok' 'AI provider' "$model$(if ($e = & $setting 'Endpoint') { " at $e" })" }
            else { & $add 'missing' 'AI provider' "$model without Ai:ApiKey or Ai:Endpoint (the app refuses to start)" "dotnet user-secrets set Ai:ApiKey <key> $project" }
            $stampFile = Join-Path $root '.specify/template.json'
            if (Test-Path -LiteralPath $stampFile) { $stamp = Get-Content -Raw -LiteralPath $stampFile | ConvertFrom-Json; & $add 'info' 'Toolkit' "commit $($stamp.commit) ($($stamp.date))" 'Newer: ./vibe.ps1 upgrade <path-to-nov-xs>' }
        }

        $icons = @{ ok = '✅'; missing = '❌'; optional = '⚠️ '; info = 'ℹ️ ' }
        Write-Host ''
        foreach ($r in $rows) {
            Write-Host ("{0} {1,-14} {2}" -f $icons[$r.Status], $r.Item, $r.Detail)
            if ($r.Fix -and $r.Status -ne 'ok') { Write-Host ("   {0,-14} → {1}" -f '', $r.Fix) -ForegroundColor DarkGray }
        }
        if ($rows.Status -contains 'missing') { Write-Host "`n❌ Fix the ❌ items, then run ./vibe.ps1 doctor again." -ForegroundColor Red; exit 1 }
        Write-Host "`n✅ Ready.$(if ($proj) { ' ./vibe.ps1 check runs every test; ./vibe.ps1 dev starts the app with hot reload.' } else { ' ./vibe.ps1 new MyApp creates an app.' })" -ForegroundColor Green
    }
    'selftest' {
        # Toolkit self-test; CI runs exactly this. Golden app tests, then a fresh app in a temp folder: a typed-fields slice,
        # a plain one, and the first slice removed (the platform tests move onto the typed one); doctor, the quick audit,
        # the Claude Code hook, the full gate (tests, UI audit, browser suite, e2e tests) and an upgrade that must report nothing.
        # ./vibe.ps1 selftest [<folder to keep the app in>] [-SkipBrowser] [-SkipGolden]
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
            if (-not $SkipGolden) { & $step 'Golden app: dotnet test' { Push-Location $golden; try { dotnet test --solution NovApp.slnx } finally { Pop-Location } } }
            $v = Join-Path $appDir 'vibe.ps1'
            & $step "Scaffold $appDir; add a typed-fields slice and a plain one; remove the first slice" {
                & "$root/vibe.ps1" new $appDir Scratch -Mission 'Nov-XS self-test'
                & $v slice Books -Fields 'Author!, Year:int(1450-2100), Price:decimal(0-500), Read:bool, Due:date, Genre!:enum(fiction|science|history), Email:email, Link:url, Summary:longtext(500)'
                & $v slice Notes
                & $v slice Scratch -Remove -Force # untracked files: vibe new makes no commit
            }
            & $step 'Doctor and the quick audit' { & $v doctor; if (-not $LASTEXITCODE) { & $v check -Quick } }
            & $step 'Claude Code hook: quiet after a clean or non-web edit, exit 2 with the violation after a bad one' {
                $cmd = (Get-Content -Raw -LiteralPath (Join-Path $appDir '.claude/settings.json') | ConvertFrom-Json).hooks.PostToolUse[0].hooks[0].command
                $css = Join-Path (Find-WebRoot $appDir) 'css/styles.css'
                $clean = [System.IO.File]::ReadAllText($css)
                $hook = { param($File)
                    $payload = @{ tool_name = 'Edit'; tool_input = @{ file_path = $File } } | ConvertTo-Json -Compress
                    $env:CLAUDE_PROJECT_DIR = $appDir
                    try { # Claude Code runs hooks with sh/Git Bash when it has one, else PowerShell.
                        $out = if (Get-Command sh -ErrorAction SilentlyContinue) { $payload | sh -c $cmd 2>&1 } else { $payload | pwsh -NoProfile -Command $cmd 2>&1 }
                        [pscustomobject]@{ Exit = $LASTEXITCODE; Out = "$out" }
                    } finally { Remove-Item Env:CLAUDE_PROJECT_DIR }
                }
                $r = & $hook $css; if ($r.Exit -ne 0) { throw "hook on a clean app: exit $($r.Exit) $($r.Out)" }
                try {
                    [System.IO.File]::AppendAllText($css, "`n.selftest-probe { color: #ff0000; }`n")
                    $r = & $hook (Join-Path $appDir 'README.md'); if ($r.Exit -ne 0) { throw "hook after a non-web edit: exit $($r.Exit) $($r.Out)" }
                    $r = & $hook $css; if ($r.Exit -ne 2 -or $r.Out -notmatch 'Token Violation') { throw "hook after a bad edit: exit $($r.Exit) (want 2) $($r.Out)" }
                } finally { [System.IO.File]::WriteAllText($css, $clean) }
                $global:LASTEXITCODE = 0
            }
            & $step 'Gate: tests + UI audit + browser suite + e2e tests' { & $v check -SkipBrowser:$SkipBrowser }
            & $step 'Upgrade on a fresh app reports nothing' { & $v upgrade $root -Strict }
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
        Write-Host "  ./vibe.ps1 slice Books -Fields 'Author!, Year:int(1450-2100), Read:bool, Genre:enum(fiction|science)'"
        Write-Host "                                # ...with typed fields (! = required): API, validation, AI tools, UI, tests"
        Write-Host "  ./vibe.ps1 slice Books -Remove # Delete a slice and unwire it (platform tests move to another slice)"
        Write-Host "  ./vibe.ps1 doctor             # Check this machine (SDK, Node, Chrome, AI key) with a fix per problem"
        Write-Host "  ./vibe.ps1 run                # Start the web app"
        Write-Host "  ./vibe.ps1 dev                # Start the app with hot reload; re-run the UI audit on every save"
        Write-Host "  ./vibe.ps1 check              # Run tests & UI anti-breakage check"
        Write-Host "  ./vibe.ps1 check -Quick       # Static UI audit only, in seconds"
        Write-Host "  ./vibe.ps1 upgrade            # Pull newer Nov-XS toolkit files into this app"
        Write-Host "  ./vibe.ps1 publish            # Build a container image (no Dockerfile needed)"
        Write-Host "  ./vibe.ps1 selftest           # Toolkit only: what CI runs (golden + fresh app through every command + gate)`n"
    }
}
