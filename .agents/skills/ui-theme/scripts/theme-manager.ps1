#!/usr/bin/env pwsh
# Nov-XS UI Theme Manager & Visual Gallery Launcher
[CmdletBinding()]
param(
    [Parameter(Position = 0)]
    [ValidateSet('list', 'preview', 'apply', 'get')]
    [string]$Action = 'list',

    [Parameter(Position = 1)]
    [string]$Theme = '',

    [string]$TargetRoot = ''
)
$ErrorActionPreference = 'Stop'

$scriptDir = $PSScriptRoot
$templateRoot = (Resolve-Path -LiteralPath (Join-Path $scriptDir '../../../..')).Path
$repoRoot = if ($TargetRoot) { (Resolve-Path -LiteralPath $TargetRoot).Path } else { $templateRoot }
$themesDir = Join-Path $templateRoot '.specify/themes'
. (Join-Path $templateRoot '.specify/scripts/powershell/common.ps1')

if (-not (Test-Path $themesDir)) {
    Write-Error "Themes directory not found at: $themesDir"
    exit 1
}

$themeFiles = Get-ChildItem -Path $themesDir -Filter '*.css' | Sort-Object Name

switch ($Action) {
    'list' {
        Write-Host "`n🎨 Nov-XS $($themeFiles.Count) Studio-Grade UI Themes:" -ForegroundColor Cyan
        Write-Host "────────────────────────────────────────────────────────────" -ForegroundColor DarkGray
        foreach ($file in $themeFiles) {
            $id = [System.IO.Path]::GetFileNameWithoutExtension($file.Name)
            $firstLine = (Get-Content $file.FullName -TotalCount 4)[2]
            $themeName = if ($firstLine -match 'Nov-XS Theme:\s*(.*?)\s*\(') { $matches[1] } else { $id }
            Write-Host ("  {0,-20} : {1}" -f $id, $themeName) -ForegroundColor White
        }
        Write-Host "────────────────────────────────────────────────────────────" -ForegroundColor DarkGray
        Write-Host "Preview in browser:  ./vibe.ps1 theme preview" -ForegroundColor DarkGray
        Write-Host "Apply to project:    ./vibe.ps1 theme apply <ThemeId>`n" -ForegroundColor DarkGray
    }

    'preview' {
        $gallerySrc = Join-Path $templateRoot '.specify/templates/web/theme-gallery.html'
        if (-not (Test-Path $gallerySrc)) {
            Write-Error "Gallery template not found at: $gallerySrc"
            exit 1
        }

        # 1. Prepare directory structure in temp folder
        $tempDir = Join-Path ([System.IO.Path]::GetTempPath()) "nov-xs-theme-preview"
        New-Item -ItemType Directory -Path $tempDir -Force | Out-Null
        $cssDir = Join-Path $tempDir "css"
        $jsDir = Join-Path $tempDir "js"
        $compDir = Join-Path $tempDir "components"
        $thDir = Join-Path $tempDir "themes"
        $lyDir = Join-Path $tempDir "layouts"
        foreach ($d in @($cssDir, $jsDir, $compDir, $thDir, $lyDir)) { New-Item -ItemType Directory -Path $d -Force | Out-Null }

        $tokensSrc = Join-Path $themesDir 'neo-dark.css'
        $baseSrc = Join-Path $templateRoot '.specify/templates/web/base.css'
        $stylesSrc = Join-Path $templateRoot '.specify/templates/web/styles-template.css'
        Copy-Item $stylesSrc (Join-Path $cssDir 'styles.css') -Force
        Copy-Item $tokensSrc (Join-Path $cssDir 'tokens.css') -Force
        Copy-Item $baseSrc (Join-Path $cssDir 'base.css') -Force
        Copy-Item (Join-Path $templateRoot '.specify/layouts/layout-bento-grid.css') (Join-Path $cssDir 'layout.css') -Force
        Copy-Item (Join-Path $templateRoot ".specify/templates/web/top-layer.js") (Join-Path $jsDir "top-layer.js") -Force
        Copy-Item (Join-Path $templateRoot ".specify/templates/web/ui-health-probe.js") (Join-Path $jsDir "ui-health-probe.js") -Force

        Copy-Item (Join-Path $templateRoot '.specify/templates/web/app-*.js') $compDir -Force
        Copy-Item (Join-Path $templateRoot '.specify/templates/web/gallery-*.js') $jsDir -Force

        # Copy individual themes and layouts
        Copy-Item "$themesDir/*.css" $thDir -Force
        $layoutsDir = Join-Path $templateRoot '.specify/layouts'
        if (Test-Path $layoutsDir) { Copy-Item "$layoutsDir/*.css" $lyDir -Force }

        # 2. Bundle all CSS dictionaries for 100% unbreakable offline/file:// rendering
        $themesDict = [System.Collections.Generic.Dictionary[string, string]]::new()
        foreach ($file in (Get-ChildItem -Path "$themesDir/*.css")) {
            $thId = [System.IO.Path]::GetFileNameWithoutExtension($file.Name)
            $themesDict[$thId] = [System.IO.File]::ReadAllText($file.FullName, [System.Text.Encoding]::UTF8)
        }
        $themesJson = ($themesDict | ConvertTo-Json -Compress)

        $layoutsDict = [System.Collections.Generic.Dictionary[string, string]]::new()
        if (Test-Path $layoutsDir) {
            foreach ($file in (Get-ChildItem -Path "$layoutsDir/*.css")) {
                $lyId = [System.IO.Path]::GetFileNameWithoutExtension($file.Name).Replace('layout-', '')
                $layoutsDict[$lyId] = [System.IO.File]::ReadAllText($file.FullName, [System.Text.Encoding]::UTF8)
            }
        }
        $layoutsJson = ($layoutsDict | ConvertTo-Json -Compress)

        # file:// can't follow @import, so inline tokens + base + components (imports stripped) for the offline copy.
        $coreTokens = [System.IO.File]::ReadAllText($tokensSrc, [System.Text.Encoding]::UTF8)
        $coreStyles = ([System.IO.File]::ReadAllText($baseSrc, [System.Text.Encoding]::UTF8) + "`n" +
            [System.IO.File]::ReadAllText($stylesSrc, [System.Text.Encoding]::UTF8)) -replace '(?m)^@import .*$', ''

        # Inject inlined core styles and pre-bundled dictionaries into index.html
        $galleryHtml = [System.IO.File]::ReadAllText($gallerySrc, [System.Text.Encoding]::UTF8)
        $inlinedStyles = "<style id=`"nov-xs-core-styles`">`n$coreTokens`n$coreStyles`n</style>"
        $galleryHtml = $galleryHtml.Replace('<style id="nov-xs-core-styles"></style>', $inlinedStyles)

        $bundleScript = @"
<script>
  window.THEMES_CSS = $themesJson;
  window.LAYOUTS_CSS = $layoutsJson;
</script>
"@
        $galleryHtml = $galleryHtml.Replace('</head>', "$bundleScript`n</head>")

        $previewUrl = Join-Path $tempDir "index.html"
        [System.IO.File]::WriteAllText($previewUrl, $galleryHtml, [System.Text.UTF8Encoding]::new($false))

        # 3. Start lightweight local HTTP server for zero-CORS browser viewing
        $serverScript = Join-Path $tempDir "server.mjs"
        $safeDir = $tempDir.Replace('\', '/')
        $serverCode = @"
import http from 'node:http';
import fs from 'node:fs';
import path from 'node:path';

const mime = { '.html': 'text/html; charset=utf-8', '.css': 'text/css; charset=utf-8', '.js': 'application/javascript; charset=utf-8', '.json': 'application/json; charset=utf-8' };
const root = path.resolve('$safeDir');
const server = http.createServer((req, res) => {
  const url = req.url.split('?')[0];
  const p = path.resolve(root, '.' + (url === '/' ? '/index.html' : url));
  if (p.startsWith(root + path.sep) && fs.existsSync(p) && !fs.statSync(p).isDirectory()) { // no ../ escapes
    res.writeHead(200, { 'Content-Type': mime[path.extname(p)] || 'application/octet-stream' });
    fs.createReadStream(p).pipe(res);
  } else {
    res.writeHead(404); res.end('Not Found');
  }
});
server.listen(5252, '127.0.0.1', () => console.log('Studio running on http://127.0.0.1:5252'));
"@
        [System.IO.File]::WriteAllText($serverScript, $serverCode, [System.Text.UTF8Encoding]::new($false))

        # Check if port 5252 is already open; if not, spawn background server
        $portOpen = $false
        try {
            $tcp = [System.Net.Sockets.TcpClient]::new()
            $connect = $tcp.BeginConnect('127.0.0.1', 5252, $null, $null)
            $success = $connect.AsyncWaitHandle.WaitOne(300, $false)
            if ($success -and $tcp.Connected) { $portOpen = $true; $tcp.EndConnect($connect) }
            $tcp.Close()
        } catch { $portOpen = $false }

        if (-not (Get-Command node -ErrorAction SilentlyContinue)) {
            # ponytail: no Node -> file:// preview; ES modules are blocked there, so components stay unstyled stubs.
            Write-Warning "Node.js not found; opening the offline file preview (interactive components need Node for the local server)."
            Start-Process $previewUrl
            return
        }
        if (-not $portOpen) {
            Start-Process -FilePath "node" -ArgumentList $serverScript -WindowStyle Hidden
            Start-Sleep -Milliseconds 600
        }

        $httpUrl = "http://127.0.0.1:5252/"
        Write-Host "`n🚀 Launching Nov-XS Design Studio in your browser..." -ForegroundColor Green
        Write-Host "Studio URL:   $httpUrl" -ForegroundColor Cyan
        Write-Host "Offline File: $previewUrl`n" -ForegroundColor DarkGray
        Start-Process $httpUrl
    }

    'apply' {
        if (-not $Theme) {
            Write-Host "Specify a theme ID. Run './vibe.ps1 theme list' to see all $($themeFiles.Count) themes." -ForegroundColor Yellow
            $Theme = Read-Host "Theme ID (e.g. deep-space, universal-light, forest-emerald)"
        }
        $themeClean = $Theme.Trim().ToLowerInvariant()
        $themeSrc = Join-Path $themesDir "$themeClean.css"
        if (-not (Test-Path $themeSrc)) {
            Write-Error "Theme '$themeClean' not found in $themesDir. Run './vibe.ps1 theme list' for available themes."
            exit 1
        }

        $webRoot = Find-WebRoot $repoRoot
        if (-not $webRoot) { throw "No project found under $repoRoot/src. Create one first: ./vibe.ps1 new MyApp" }
        $targetTokens = Join-Path $webRoot 'css/tokens.css'

        Copy-Item -LiteralPath $themeSrc -Destination $targetTokens -Force
        Write-Host "`n✅ Successfully applied theme '$themeClean' to $targetTokens" -ForegroundColor Green

        # Run verification check if in project
        $auditScript = Join-Path $templateRoot '.agents/skills/ui-dod-audit/scripts/audit-dod.ps1'
        if (Test-Path $auditScript) {
            Write-Host "Auditing DoD Gate compliance with new theme..." -ForegroundColor Cyan
            & $auditScript -TargetRoot $repoRoot -SkipTests
        }
    }

    'get' {
        $webRoot = Find-WebRoot $repoRoot
        $targetTokens = if ($webRoot) { Get-Item -LiteralPath (Join-Path $webRoot 'css/tokens.css') -ErrorAction SilentlyContinue }
        if ($targetTokens) {
            $firstLine = (Get-Content $targetTokens.FullName -TotalCount 4)[2]
            Write-Host "Active theme: $firstLine" -ForegroundColor Cyan
        } else {
            Write-Host "No project found; new apps default to deep-space" -ForegroundColor Cyan
        }
    }
}
