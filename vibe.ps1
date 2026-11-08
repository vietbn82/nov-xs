#!/usr/bin/env pwsh
# Nov-XS 1-Word CLI:
#   ./vibe.ps1 new <AppName> [FirstSlice]   -> Scaffold app in sibling folder ../<AppName> with fresh Git repo (default)
#   ./vibe.ps1 new <AppName> -Here          -> Scaffold app right here in current folder
#   ./vibe.ps1 slice <SliceName>            -> Add a new vertical slice + isolated UI component
#   ./vibe.ps1 run                          -> Run the .NET 10 app
#   ./vibe.ps1 check                        -> Run tests + Unbreakable UI audit
param(
    [Parameter(Position = 0)]
    [ValidateSet('new', 'slice', 'run', 'check', 'help')]
    [string]$Command = 'help',

    [Parameter(Position = 1)]
    [string]$Name = '',

    [Parameter(Position = 2)]
    [string]$SliceOrDesc = '',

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
        & "$root/.agents/skills/vibe-init/scripts/scaffold-project.ps1" `
            -ProjectName $cleanName `
            -FirstSlice $firstSlice `
            -Mission "$cleanName application" `
            -TargetRoot $target `
            -InitGit:$initGit
        if ($target -ne $root) {
            Write-Host "`n🚀 Success! Created new project at: $target" -ForegroundColor Green
            Write-Host "To start working in your new project:" -ForegroundColor Cyan
            Write-Host "  cd `"$target`"" -ForegroundColor White
            Write-Host "  ./vibe.ps1 run`n" -ForegroundColor White
        }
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
        }
        & "$root/.agents/skills/ui-dod-audit/scripts/audit-dod.ps1" -TargetRoot $root
    }
    default {
        Write-Host "`n⚡ Nov-XS Vibe Commands:" -ForegroundColor Cyan
        Write-Host "  ./vibe.ps1 new MyApp          # Create ../MyApp sibling with fresh Git repo (default)"
        Write-Host "  ./vibe.ps1 new MyApp -Here    # Scaffold right here in the current folder"
        Write-Host "  ./vibe.ps1 slice Bookmarks    # Add a new feature slice + UI card"
        Write-Host "  ./vibe.ps1 run                # Start the web app"
        Write-Host "  ./vibe.ps1 check              # Run tests & UI anti-breakage check`n"
    }
}
