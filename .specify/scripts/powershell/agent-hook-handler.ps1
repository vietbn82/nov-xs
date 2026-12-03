#!/usr/bin/env pwsh
# SessionStart hook (Antigravity .agents/hooks.json): drains the JSON payload and injects workspace context.
$ErrorActionPreference = 'SilentlyContinue'

# Drain stdin if piped (bounded wait: never hang if the runner keeps stdin open)
if ([Console]::IsInputRedirected) {
    $null = [Console]::In.ReadToEndAsync().Wait(2000)
}

$skills = (Get-ChildItem -Path (Join-Path $PSScriptRoot '../../../.agents/skills') -Directory | ForEach-Object Name) -join ', '
$message = "Nov-XS Lean SpecKit workspace active. Follow AGENTS.md; skills in .agents/skills/ ($skills). Verify with ./vibe.ps1 check."
[Console]::Out.Write((@{ injectSteps = @(@{ ephemeralMessage = $message }) } | ConvertTo-Json -Compress -Depth 5))
