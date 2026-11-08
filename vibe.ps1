#!/usr/bin/env pwsh
# Nov-XS 1-Word CLI:
#   ./vibe.ps1 new <AppName> [FirstSlice] [-Layout <Name>] [-Theme <Name>] -> Scaffold app in sibling folder ../<AppName> (default)
#   ./vibe.ps1 new <AppName> -Here          -> Scaffold app right here in current folder
#   ./vibe.ps1 layout [preview|list|apply]  -> Preview and apply 10 structural layout archetypes
#   ./vibe.ps1 theme [preview|list|apply]   -> Preview and apply 22+ studio-grade UI themes
#   ./vibe.ps1 slice <SliceName>            -> Add a new vertical slice + isolated UI component
#   ./vibe.ps1 run                          -> Run the .NET 10 app
#   ./vibe.ps1 check                        -> Run tests + Unbreakable UI audit
param(
    [Parameter(Position = 0)]
    [ValidateSet('new', 'slice', 'run', 'check', 'theme', 'layout', 'help')]
    [string]$Command = 'help',

    [Parameter(Position = 1)]
    [string]$Name = '',

    [Parameter(Position = 2)]
    [string]$SliceOrDesc = '',

    [string]$Theme = '',
    [string]$Layout = 'bento-grid',

    [switch]$Here
)
$ErrorActionPreference = 'Stop'
$root = $PSScriptRoot

function ConvertTo-PascalIdentifier([string]$Raw, [string]$Fallback) {
    $tokens = ($Raw -split '[^a-zA-Z0-9]+' | Where-Object { $_ })
    if ($tokens.Count -eq 0) { return $Fallback }
    $pascal = ($tokens | ForEach-Object {
        if ($_.Length -eq 1) { $_.ToUpperInvariant() }
        else { $_.Substring(0, 1).ToUpperInvariant() + $_.Substring(1) }
    }) -join ''
    if ($pascal -match '^[0-9]') { $pascal = "App$pascal" }
    return $pascal
}

switch ($Command) {
    'new' {
        if (-not $Name) { $Name = Read-Host "App Name (e.g. PulseNotes)" }
        $folderName = ($Name -split '[\\/]')[-1].Trim()
        $cleanName = ConvertTo-PascalIdentifier $Name 'VibeApp'
        $firstSlice = ConvertTo-PascalIdentifier $(if ($SliceOrDesc) { $SliceOrDesc } else { 'Items' }) 'Items'
        $target = if ($Here) { $root } elseif ((Split-Path $root -Leaf) -ieq $folderName -or (Split-Path $root -Leaf) -ieq $cleanName) { $root } else { Join-Path (Split-Path $root -Parent) $folderName }
        $initGit = ($target -ne $root)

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
            -Mission "$cleanName application" `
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
        $ly = if ($SliceOrDesc) { $SliceOrDesc } elseif ($Layout) { $Layout } else { '' }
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
    'check' {
        $proj = Get-ChildItem -Path "$root/src" -Filter "*.csproj" -Recurse -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($proj) {
            $appName = [System.IO.Path]::GetFileNameWithoutExtension($proj.Name)
            Get-Process -Name $appName -ErrorAction SilentlyContinue | Stop-Process -Force
            Get-CimInstance Win32_Process -ErrorAction SilentlyContinue |
                Where-Object { $_.CommandLine -like "*$appName.dll*" -and $_.ProcessId -ne $PID } |
                ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
        }
        & "$root/.agents/skills/ui-dod-audit/scripts/audit-dod.ps1" -TargetRoot $root
    }
    default {
        Write-Host "`n⚡ Nov-XS Vibe Commands:" -ForegroundColor Cyan
        Write-Host "  ./vibe.ps1 new MyApp          # Create ../MyApp sibling with fresh Git repo (default)"
        Write-Host "  ./vibe.ps1 new MyApp -Theme X # Create app with theme (e.g. deep-space, or -Theme pick)"
        Write-Host "  ./vibe.ps1 theme preview      # Open interactive browser theme studio"
        Write-Host "  ./vibe.ps1 theme list         # List all 22+ studio-grade themes"
        Write-Host "  ./vibe.ps1 theme apply <Name> # Apply theme to active project"
        Write-Host "  ./vibe.ps1 slice Bookmarks    # Add a new feature slice + UI card"
        Write-Host "  ./vibe.ps1 run                # Start the web app"
        Write-Host "  ./vibe.ps1 check              # Run tests & UI anti-breakage check`n"
    }
}
