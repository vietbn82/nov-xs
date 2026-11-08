#!/usr/bin/env pwsh
# Protocol-Compliant Antigravity Hook Handler (Nov-XS)
# Reads JSON payload from stdin and guarantees valid JSON output on stdout.
[CmdletBinding()]
param(
    [ValidateSet('SessionStart', 'PostToolUse')]
    [string]$Event = 'PostToolUse'
)
$ErrorActionPreference = 'SilentlyContinue'

# Drain stdin JSON payload if piped (bounded wait: never hang if the runner keeps stdin open)
if ([Console]::IsInputRedirected) {
    $readTask = [Console]::In.ReadToEndAsync()
    $null = $readTask.Wait(2000)
}

if ($Event -eq 'SessionStart') {
    $out = @{
        injectSteps = @(
            @{
                ephemeralMessage = "Nov-XS Lean SpecKit workspace active. Follow AGENTS.md and use .agents/skills/ (vibe-init, lean-slice, ai-slice, ui-dod-audit)."
            }
        )
    } | ConvertTo-Json -Compress -Depth 5
    [Console]::Out.Write($out)
    exit 0
}

# Default PostToolUse contract requires `{}` on stdout
[Console]::Out.Write('{}')
exit 0
