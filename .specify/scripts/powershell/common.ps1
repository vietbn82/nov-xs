#!/usr/bin/env pwsh
# Lean SpecKit Core PowerShell Library (Nov-XS)

function Find-SpecifyRoot {
    param([string]$StartDir = (Get-Location).Path)
    $resolved = Resolve-Path -LiteralPath $StartDir -ErrorAction SilentlyContinue
    $current = if ($resolved) { $resolved.Path } else { $null }
    while ($current) {
        if (Test-Path -LiteralPath (Join-Path $current '.specify') -PathType Container) {
            return $current
        }
        $parent = Split-Path $current -Parent
        if ([string]::IsNullOrEmpty($parent) -or $parent -eq $current) { break }
        $current = $parent
    }
    return $null
}

function Get-RepoRoot {
    param([switch]$ReturnNullOnError)
    if ($env:SPECIFY_INIT_DIR) {
        $resolved = Resolve-Path -LiteralPath $env:SPECIFY_INIT_DIR -ErrorAction SilentlyContinue
        if ($resolved -and (Test-Path -LiteralPath (Join-Path $resolved.Path '.specify') -PathType Container)) {
            return $resolved.Path.TrimEnd('/', '\')
        }
        [Console]::Error.WriteLine("ERROR: SPECIFY_INIT_DIR is not a valid SpecKit root: $($env:SPECIFY_INIT_DIR)")
        if ($ReturnNullOnError) { return $null }
        exit 1
    }
    $root = Find-SpecifyRoot
    if ($root) { return $root }
    return (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '../../..')).Path
}

function Save-FeatureJson {
    param(
        [Parameter(Mandatory = $true)][string]$RepoRoot,
        [Parameter(Mandatory = $true)][string]$FeatureDirectory
    )
    $prefix = $RepoRoot + [System.IO.Path]::DirectorySeparatorChar
    if ($FeatureDirectory.StartsWith($prefix, [System.StringComparison]::OrdinalIgnoreCase)) {
        $FeatureDirectory = $FeatureDirectory.Substring($prefix.Length)
    }
    $fjPath = Join-Path $RepoRoot '.specify/feature.json'
    # Forward slashes so the same checkout works on Windows, WSL and macOS.
    $json = @{ feature_directory = $FeatureDirectory.Replace('\', '/') } | ConvertTo-Json -Compress
    $utf8NoBom = [System.Text.UTF8Encoding]::new($false)
    [System.IO.File]::WriteAllText($fjPath, $json, $utf8NoBom)
}

function Get-FeaturePathsEnv {
    param([switch]$NoPersist, [switch]$ReturnNullOnError)
    $noPersistFlag = [bool]$NoPersist -or $env:SPECIFY_FEATURE_NO_PERSIST -in @('1', 'true')
    $repoRoot = Get-RepoRoot -ReturnNullOnError:$ReturnNullOnError
    if (-not $repoRoot) { return $null }

    $featureDir = $null
    $featureJson = Join-Path $repoRoot '.specify/feature.json'
    if ($env:SPECIFY_FEATURE_DIRECTORY) {
        $featureDir = if ([System.IO.Path]::IsPathRooted($env:SPECIFY_FEATURE_DIRECTORY)) {
            $env:SPECIFY_FEATURE_DIRECTORY
        } else {
            Join-Path $repoRoot $env:SPECIFY_FEATURE_DIRECTORY
        }
        if (-not $noPersistFlag) {
            Save-FeatureJson -RepoRoot $repoRoot -FeatureDirectory $env:SPECIFY_FEATURE_DIRECTORY
        }
    } elseif (Test-Path -LiteralPath $featureJson -PathType Leaf) {
        try {
            $cfg = (Get-Content -LiteralPath $featureJson -Raw -Encoding UTF8) | ConvertFrom-Json
            if ($cfg.feature_directory) {
                $featureDir = if ([System.IO.Path]::IsPathRooted($cfg.feature_directory)) {
                    $cfg.feature_directory
                } else {
                    Join-Path $repoRoot $cfg.feature_directory
                }
            }
        } catch {}
    }

    if (-not $featureDir) {
        [Console]::Error.WriteLine('ERROR: Feature directory not found. Run create-new-feature.ps1 or set SPECIFY_FEATURE_DIRECTORY.')
        if ($ReturnNullOnError) { return $null }
        exit 1
    }

    $currentBranch = if ($env:SPECIFY_FEATURE) { $env:SPECIFY_FEATURE } else { Split-Path -Leaf ($featureDir.TrimEnd('/', '\')) }

    [PSCustomObject]@{
        REPO_ROOT     = $repoRoot
        CURRENT_BRANCH = $currentBranch
        FEATURE_DIR   = $featureDir
        FEATURE_SPEC  = Join-Path $featureDir 'spec.md'
        IMPL_PLAN     = Join-Path $featureDir 'plan.md'
        TASKS         = Join-Path $featureDir 'tasks.md'
    }
}

function Resolve-Template {
    param(
        [Parameter(Mandatory = $true)][string]$TemplateName,
        [Parameter(Mandatory = $true)][string]$RepoRoot
    )
    if ($TemplateName -cnotmatch '^[a-z0-9-]+$') { return $null }
    $base = Join-Path $RepoRoot '.specify/templates'
    $override = Join-Path $base "overrides/$TemplateName.md"
    if (Test-Path -LiteralPath $override -PathType Leaf) { return $override }
    $core = Join-Path $base "$TemplateName.md"
    if (Test-Path -LiteralPath $core -PathType Leaf) { return $core }
    return $null
}

function Resolve-TemplateContent {
    param(
        [Parameter(Mandatory = $true)][string]$TemplateName,
        [Parameter(Mandatory = $true)][string]$RepoRoot
    )
    $path = Resolve-Template -TemplateName $TemplateName -RepoRoot $RepoRoot
    if (-not $path) { return $null }
    return [System.IO.File]::ReadAllText($path, [System.Text.Encoding]::UTF8)
}

# --- Shared scaffold helpers (dot-sourced by vibe.ps1 and the skill scripts) ---

function ConvertTo-PascalIdentifier([string]$Raw, [string]$Fallback) {
    $tokens = @($Raw -split '[^a-zA-Z0-9]+' | Where-Object { $_ })
    if ($tokens.Count -eq 0) { return $Fallback }
    $pascal = ($tokens | ForEach-Object { $_.Substring(0, 1).ToUpperInvariant() + $_.Substring(1) }) -join ''
    if ($pascal -match '^[0-9]') { $pascal = "$Fallback$pascal" }
    return $pascal
}

function ConvertTo-KebabCase([string]$Pascal) {
    return ($Pascal -creplace '([a-z0-9])([A-Z])', '$1-$2').ToLowerInvariant()
}

# A slice named X creates the namespace <App>.Features.X, and an app named X the root namespace X. C# then resolves
# the simple name X to that namespace inside it, so a type the code there uses by name (Math.Clamp, StatusCodes,
# List<>, [Required], ...) stops compiling, in every slice at once. Read from the golden app's C# so the list follows
# the template: slice names are checked against the code under Features/ (the only code inside <App>.Features),
# app names against all of it. The fixed names are namespaces and folders the code relies on.
$script:ReservedNames = @{}
function Get-ReservedNames([string]$Root, [string]$Kind = 'Slice') {
    if ($script:ReservedNames[$Kind]) { return $script:ReservedNames[$Kind] }
    $names = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    'Program', 'Infrastructure', 'Features', 'System', 'Microsoft', 'Tests', 'Xunit', 'AwesomeAssertions', 'Ai', 'AGUI', 'OpenAI', 'OpenTelemetry', 'ModelContextProtocol', 'Scalar' |
        ForEach-Object { [void]$names.Add($_) }
    $golden = Get-GoldenRoot $Root
    $scope = if ($Kind -eq 'Slice') { Join-Path $golden 'src/NovApp/Features' } else { $golden }
    if (Test-Path -LiteralPath $scope -PathType Container) {
        # Type positions (not after a '.', which is member access): Static.Member, Generic<, <Arg, Arg>, [Attribute,
        # new Type(, Type name =, : BaseType. Strings and comments are dropped first.
        # Zero-width context, so neighbours (Results<NoContent, NotFound, ...>) are all found.
        $typeUse = '(?<![.\w])[A-Z]\w*(?=\s*\.\s*[A-Z]|\s*<|\??\s+[a-z_]\w*\s*[=;,)])|(?<=[<,]\s*)[A-Z]\w*(?=\s*[>,])|(?<=[\[,]\s*)[A-Z]\w*(?=\s*[(\],])|(?<=\bnew\s+|:\s*)[A-Z]\w*'
        Get-ChildItem -LiteralPath $scope -Recurse -File -Filter *.cs | Where-Object { $_.FullName -notmatch '[\\/](bin|obj)[\\/]' } | ForEach-Object {
            $code = [System.IO.File]::ReadAllText($_.FullName) -replace '"""[\s\S]*?"""', '""' -replace '@"(?:[^"]|"")*"', '""' -replace '"(?:[^"\\\n]|\\.)*"', '""' -replace '/\*[\s\S]*?\*/', '' -replace '(?m)//.*$', ''
            foreach ($m in [regex]::Matches($code, $typeUse)) {
                if ($m.Value -cnotmatch 'NovApp|Sample') { [void]$names.Add($m.Value) }
            }
        }
    }
    $script:ReservedNames[$Kind] = $names
    return $names
}

function Assert-SliceName([string]$Pascal, [string]$Root = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '../../..')).Path, [string]$Kind = 'Slice') {
    if ((Get-ReservedNames $Root $Kind).Contains($Pascal)) {
        throw "$Kind name '$Pascal' collides with a type or namespace the generated C# uses by name. Pick a more specific name (e.g. '${Pascal}Board', 'Todo${Pascal}')."
    }
}

# Returns the app's wwwroot (src/<App>/wwwroot), ignoring bin/obj publish copies. $null when no app exists.
function Find-WebRoot([string]$Root) {
    $src = Join-Path $Root 'src'
    if (-not (Test-Path -LiteralPath $src -PathType Container)) { return $null }
    Get-ChildItem -LiteralPath $src -Directory |
        ForEach-Object { Join-Path $_.FullName 'wwwroot' } |
        Where-Object { Test-Path -LiteralPath $_ -PathType Container } |
        Select-Object -First 1
}

function Get-CatalogIds([string]$Dir, [string]$Prefix = '') {
    @(Get-ChildItem -LiteralPath $Dir -Filter "$Prefix*.css" -File | ForEach-Object { $_.BaseName.Substring($Prefix.Length) } | Sort-Object)
}

# --- Golden app: .specify/templates/app is a real, compilable NovApp with one 'Sample' slice ---

function Get-GoldenRoot([string]$Root) { Join-Path $Root '.specify/templates/app' }

# Source files of the golden app as forward-slash relative paths (build output and local data skipped).
function Get-GoldenFiles([string]$GoldenRoot) {
    @(Get-ChildItem -LiteralPath $GoldenRoot -Recurse -File |
        ForEach-Object { [System.IO.Path]::GetRelativePath($GoldenRoot, $_.FullName).Replace('\', '/') } |
        Where-Object { $_ -notmatch '(^|/)(bin|obj|Data|TestResults)/' })
}

# The files one feature slice owns (copied per `vibe slice`); everything else is the app shell.
function Test-GoldenSliceFile([string]$Rel) { $Rel -match '(^|/)Features/Sample/|/SampleTests\.cs$|/slice-sample\.js$|(^|/)tests/e2e/sample\.e2e\.mjs$' }

# Copies golden files into $To, renaming NovApp / Sample / sample in paths and contents in a single regex pass
# (so a slice named e.g. 'Resample' is never renamed twice). Existing files are kept. Returns the written paths.
function Copy-Renamed([string]$From, [string]$To, [string[]]$Files, [string]$Project, [string]$Slice, [string]$Slug) {
    $map = [System.Collections.Generic.Dictionary[string, string]]::new([StringComparer]::Ordinal)
    $map['NovApp'] = $Project; $map['Sample'] = $Slice; $map['sample'] = $Slug
    $evaluator = [System.Text.RegularExpressions.MatchEvaluator] { param($m) $map[$m.Value] }
    $utf8 = [System.Text.UTF8Encoding]::new($false)
    foreach ($rel in $Files) {
        $dst = [System.IO.Path]::GetFullPath((Join-Path $To ([regex]::Replace($rel, 'NovApp|Sample|sample', $evaluator))))
        if (Test-Path -LiteralPath $dst) { continue }
        New-Item -ItemType Directory -Path (Split-Path $dst -Parent) -Force | Out-Null
        $text = [System.IO.File]::ReadAllText((Join-Path $From $rel), [System.Text.Encoding]::UTF8)
        [System.IO.File]::WriteAllText($dst, [regex]::Replace($text, 'NovApp|Sample|sample', $evaluator), $utf8)
        $dst
    }
}

# --- Typed slice fields (vibe slice <Name> -Fields "...", vibe new <App> <Slice> -Fields "...") ---
# Spec: comma-separated Name[!][:type]; ! = required. Types (default text):
#   text[(max)] (200) · longtext[(max)] (2000) · int[(min-max)] · decimal[(min-max)] · bool · date · email · url · enum(a|b|c)
#   e.g. "Author!, Year:int(1450-2100), Price:decimal(0-500), Read:bool, Due:date, Genre:enum(fiction|science)"
function ConvertFrom-FieldSpec([string]$Spec, [string]$Slice = 'Sample') {
    $reserved = @('Id', 'Title', 'Notes', 'CreatedAtUtc', 'UpdatedAtUtc', 'Version', 'Apply', 'EqualityContract', "${Slice}Item")
    $inv = [System.Globalization.CultureInfo]::InvariantCulture
    $fields = [System.Collections.Generic.List[object]]::new()
    foreach ($part in @($Spec -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ })) {
        if ($part -notmatch '^(?<name>[A-Za-z][A-Za-z0-9 _-]*?)\s*(?<req>!)?\s*(?::\s*(?<type>[A-Za-z]+)\s*(?:\(\s*(?<arg>[^)]*?)\s*\))?)?$') {
            throw "Field '$part': use Name[!][:type], e.g. Author!, Year:int(1900-2100), Genre:enum(fiction|science)."
        }
        $name = ConvertTo-PascalIdentifier $Matches.name ''
        $type = if ($Matches.type) { $Matches.type.ToLowerInvariant() } else { 'text' }
        $arg = $Matches.arg
        $required = [bool]$Matches.req
        if ($name -cin $reserved) { throw "Field '$name' is built in or reserved (every slice has Title, Notes, Id, Version, CreatedAtUtc, UpdatedAtUtc)." }
        if ($fields | Where-Object { $_.Name -eq $name }) { throw "Field '$name' appears twice." }
        # "DueDate" -> "Due date"; acronyms stay ("Book ISBN").
        $words = @($name -creplace '(?<=[a-z0-9])(?=[A-Z])', ' ' -split ' ')
        $label = (@($words[0]) + @($words | Select-Object -Skip 1 | ForEach-Object { if ($_ -cmatch '^[A-Z][a-z0-9]*$') { $_.ToLowerInvariant() } else { $_ } })) -join ' '
        $field = [ordered]@{ Name = $name; Camel = ConvertTo-JsonName $name; Label = $label; Type = $type; Required = $required; Min = $null; Max = $null; Options = @() }
        switch ($type) {
            { $_ -in 'text', 'longtext' } {
                if (-not $arg) { $field.Max = if ($type -eq 'text') { 200 } else { 2000 } }
                elseif ($arg -match '^\d{1,6}$' -and [int]$arg -ge 1) { $field.Max = [int]$arg }
                else { throw "Field '$name': $type takes a maximum length, e.g. $type(80)." }
            }
            { $_ -in 'int', 'decimal' } {
                if ($arg) {
                    $num = if ($type -eq 'int') { '-?\d{1,9}' } else { '-?\d{1,12}(?:\.\d{1,6})?' }
                    if ($arg -notmatch "^(?<min>$num)\s*(?:\.\.|-)\s*(?<max>$num)$") { throw "Field '$name': give the range as min-max, e.g. $type(1-5)." }
                    $field.Min = [decimal]::Parse($Matches.min, $inv)
                    $field.Max = [decimal]::Parse($Matches.max, $inv)
                    if ($field.Min -gt $field.Max) { throw "Field '$name': the range minimum is above its maximum." }
                }
            }
            { $_ -in 'bool', 'date', 'email', 'url' } { if ($arg) { throw "Field '$name': $type takes no (...)." } }
            'enum' {
                $options = @($arg -split '\|' | ForEach-Object { $_.Trim() } | Where-Object { $_ })
                if (-not $options) { throw "Field '$name': list the options, e.g. enum(low|medium|high)." }
                foreach ($o in $options) { if ($o -notmatch '^[A-Za-z0-9][A-Za-z0-9 ._-]{0,63}$') { throw "Field '$name': option '$o' may use letters, digits, spaces, '.', '_' and '-'." } }
                if (@($options | Select-Object -Unique).Count -ne $options.Count) { throw "Field '$name': an option appears twice." }
                $field.Options = $options
            }
            default { throw "Field '$name': unknown type '$type'. Types: text, longtext, int, decimal, bool, date, email, url, enum(a|b)." }
        }
        $fields.Add([pscustomobject]$field)
    }
    if ($fields.Count -eq 0) { throw 'No fields given. Example: -Fields "Author!, Year:int, Read:bool"' }
    return $fields.ToArray()
}

# System.Text.Json's camelCase (JsonNamingPolicy.CamelCase): "Year" -> "year", "ISBN" -> "isbn", "BookISBN" -> "bookISBN".
function ConvertTo-JsonName([string]$Name) {
    $chars = $Name.ToCharArray()
    for ($i = 0; $i -lt $chars.Length; $i++) {
        if ($i -eq 1 -and -not [char]::IsUpper($chars[$i])) { break }
        if ($i -gt 0 -and $i + 1 -lt $chars.Length -and -not [char]::IsUpper($chars[$i + 1])) { break }
        $chars[$i] = [char]::ToLowerInvariant($chars[$i])
    }
    -join $chars
}

# The C# and JS a field becomes (see Add-SliceFields).
function Get-FieldCode($Field) {
    $inv = [System.Globalization.CultureInfo]::InvariantCulture
    $attrs = [System.Collections.Generic.List[string]]::new()
    if ($Field.Required) { $attrs.Add('Required') }
    switch ($Field.Type) {
        { $_ -in 'text', 'longtext' } { $attrs.Add("StringLength($($Field.Max))") }
        'email' { $attrs.Add('EmailAddress'); $attrs.Add('StringLength(200)') }
        'url' { $attrs.Add('Url'); $attrs.Add('StringLength(2000)') }
        'int' { if ($null -ne $Field.Min) { $attrs.Add("Range($($Field.Min.ToString($inv)), $($Field.Max.ToString($inv)))") } }
        'decimal' { if ($null -ne $Field.Min) { $attrs.Add("Range($($Field.Min.ToString($inv))d, $($Field.Max.ToString($inv))d)") } }
        'enum' { $attrs.Add("AllowedValues($((@($Field.Options | ForEach-Object { '"' + $_ + '"' }) + @(if (-not $Field.Required) { 'null' })) -join ', '))") }
    }
    $type = switch ($Field.Type) { 'int' { 'int?' } 'decimal' { 'decimal?' } 'bool' { 'bool?' } 'date' { 'DateOnly?' } default { 'string?' } }
    $js = @("name: '$($Field.Camel)'", "label: '$($Field.Label)'", "type: '$($Field.Type)'")
    if ($Field.Required) { $js += 'required: true' }
    if ($null -ne $Field.Min) { $js += "min: $($Field.Min.ToString($inv))" }
    if ($null -ne $Field.Max) { $js += "max: $(([decimal]$Field.Max).ToString($inv))" }
    if ($Field.Options.Count) { $js += "options: [$((@($Field.Options | ForEach-Object { "'$_'" })) -join ', ')]" }
    [pscustomobject]@{
        RequestParam = "$(if ($attrs.Count) { '[' + ($attrs -join ', ') + '] ' })$type $($Field.Name) = null"
        ItemParam    = "$type $($Field.Name) = null"
        ApplyLine    = "        $($Field.Name) = request.$($Field.Name)$(if ($type -eq 'string?') { '?.Trim()' }),"
        JsLine       = "  { $($js -join ', ') },"
    }
}

# Writes typed fields into a freshly copied slice: the record, its request and Apply in <Slice>Models.cs, and FIELDS in
# slice-<slug>.js. Everything else (API, validation, AI/MCP tool schema, UI, the field tests) follows from those.
function Add-SliceFields([string]$ModelsPath, [string]$ComponentPath, [object[]]$Fields) {
    $utf8 = [System.Text.UTF8Encoding]::new($false)
    # Property names chosen so none collides with an array member ($array.Item would call IList.Item, not enumerate).
    $code = @($Fields | ForEach-Object { Get-FieldCode $_ })
    $models = [System.IO.File]::ReadAllText($ModelsPath)
    $nl = if ($models.Contains("`r`n")) { "`r`n" } else { "`n" }
    $item = 'int Version = 1)'; $apply = '        UpdatedAtUtc = now,'; $request = '[StringLength(2000)] string? Notes = null);'
    foreach ($anchor in $item, $apply, $request) {
        if ($models.Split($anchor).Count -ne 2) { throw "Can't add fields: '$anchor' is not in $ModelsPath exactly once. Add them by hand (see the remarks on the record)." }
    }
    $models = $models.Replace($item, "int Version = 1,$nl    " + ($code.ItemParam -join ",$nl    ") + ')')
    $models = $models.Replace($apply, ($code.ApplyLine -join $nl) + $nl + $apply)
    $models = $models.Replace($request, "[StringLength(2000)] string? Notes = null,$nl    " + ($code.RequestParam -join ",$nl    ") + ');')
    [System.IO.File]::WriteAllText($ModelsPath, $models, $utf8)

    $js = [System.IO.File]::ReadAllText($ComponentPath)
    $jsNl = if ($js.Contains("`r`n")) { "`r`n" } else { "`n" }
    if ($js.Split('const FIELDS = [];').Count -ne 2) { throw "Can't add fields: 'const FIELDS = [];' is not in $ComponentPath exactly once." }
    [System.IO.File]::WriteAllText($ComponentPath, $js.Replace('const FIELDS = [];', "const FIELDS = [$jsNl" + ($code.JsLine -join $jsNl) + "$jsNl];"), $utf8)
}

# One line per field for the slice spec, e.g. "- **Year**: int, 1450 to 2100, required".
function Format-FieldSpecLines([object[]]$Fields) {
    $inv = [System.Globalization.CultureInfo]::InvariantCulture
    foreach ($f in $Fields) {
        $details = @($f.Type)
        if ($f.Type -in 'text', 'longtext') { $details += "up to $($f.Max) characters" }
        if ($null -ne $f.Min) { $details += "$($f.Min.ToString($inv)) to $($f.Max.ToString($inv))" }
        if ($f.Options.Count) { $details += "one of $($f.Options -join ' / ')" }
        if ($f.Required) { $details += 'required' }
        "- **$($f.Name)**: $($details -join ', ')"
    }
}

# --- Template provenance & upgrade (vibe.ps1 upgrade) ---

function Write-TemplateStamp([string]$AppRoot, [string]$TemplateRoot) {
    $commit = 'unknown'
    if (Get-Command git -ErrorAction SilentlyContinue) {
        $sha = git -C $TemplateRoot rev-parse --short HEAD 2>$null
        if ($LASTEXITCODE -eq 0 -and $sha) { $commit = "$sha".Trim() }
    }
    $stamp = [ordered]@{ source = $TemplateRoot; commit = $commit; date = (Get-Date).ToString('yyyy-MM-dd') } | ConvertTo-Json
    [System.IO.File]::WriteAllText((Join-Path $AppRoot '.specify/template.json'), $stamp, [System.Text.UTF8Encoding]::new($false))
}

function Copy-IfChanged([string]$Source, [string]$Destination) {
    if ((Test-Path -LiteralPath $Destination) -and (Get-FileHash -LiteralPath $Source).Hash -eq (Get-FileHash -LiteralPath $Destination).Hash) { return $false }
    New-Item -ItemType Directory -Path (Split-Path $Destination -Parent) -Force | Out-Null
    Copy-Item -LiteralPath $Source -Destination $Destination -Force
    return $true
}

# Refreshes toolkit-owned files in an app from a newer template. Never touches specs/, .specify/memory/,
# C# sources, index.html, slice-*.js or the user-owned css. Reported, not copied: Program.cs, Infrastructure/,
# Features/Ai/, the .csproj files, css/styles.css and app-ai-assistant.js when they differ, and template files of
# those groups the app doesn't have yet. tokens.css and layout.css are the app's chosen theme and layout: the updated
# catalogs land in themes/ and layouts/, and `vibe theme apply` / `vibe layout apply` re-apply one.
# The app's Claude Code settings (the PostToolUse hook that runs the UI audit after each web edit). Owned by the app once
# created, since people add permissions there: written only when missing. Returns $true when written.
function Add-ClaudeSettings([string]$AppRoot, [string]$TemplateRoot) {
    $src = Join-Path $TemplateRoot '.specify/templates/claude/settings.json'
    $dst = Join-Path $AppRoot '.claude/settings.json'
    if (-not (Test-Path -LiteralPath $src) -or (Test-Path -LiteralPath $dst)) { return $false }
    New-Item -ItemType Directory -Path (Split-Path $dst) -Force | Out-Null
    Copy-Item -LiteralPath $src -Destination $dst
    $true
}

function Invoke-TemplateUpgrade([string]$AppRoot, [string]$TemplateRoot) {
    if (-not (Test-Path -LiteralPath (Join-Path $TemplateRoot '.specify/templates') -PathType Container)) { throw "Not a Nov-XS template: $TemplateRoot" }
    if ((Resolve-Path -LiteralPath $AppRoot).Path -eq (Resolve-Path -LiteralPath $TemplateRoot).Path) { throw 'Run upgrade inside an app, not in the template itself.' }

    $pairs = [System.Collections.Generic.List[object]]::new()
    $add = { param($src, $dst) $pairs.Add([pscustomobject]@{ Src = $src; Dst = $dst }) }
    foreach ($dir in '.agents', '.specify/scripts', '.specify/templates', '.specify/themes', '.specify/layouts', 'docs') {
        $srcDir = Join-Path $TemplateRoot $dir
        if (-not (Test-Path -LiteralPath $srcDir)) { continue }
        # Relative to the template, so a template that itself lives under e.g. D:\Data\ still copies everything.
        Get-ChildItem -LiteralPath $srcDir -Recurse -File | Where-Object { [System.IO.Path]::GetRelativePath($srcDir, $_.FullName) -notmatch '(^|[\\/])(bin|obj|Data|TestResults)[\\/]' } | ForEach-Object {
            & $add $_.FullName (Join-Path (Join-Path $AppRoot $dir) ([System.IO.Path]::GetRelativePath($srcDir, $_.FullName)))
        }
    }
    foreach ($file in 'vibe.ps1', 'AGENTS.md', 'CLAUDE.md') {
        if (Test-Path -LiteralPath (Join-Path $TemplateRoot $file)) { & $add (Join-Path $TemplateRoot $file) (Join-Path $AppRoot $file) }
    }

    $webRoot = Find-WebRoot $AppRoot
    $reportOnly = @()
    if ($webRoot) {
        # Framework web files live at the same wwwroot-relative paths in the golden app and in every app.
        $web = Join-Path (Get-GoldenRoot $TemplateRoot) 'src/NovApp/wwwroot'
        # app-ai-assistant.js speaks the wire protocol of the app-owned Features/Ai endpoint, so it is reported like that
        # endpoint instead of overwritten: an upgrade must never leave a new client talking to an old server.
        $coupled = 'components/app-ai-assistant.js'
        foreach ($rel in @(Get-ChildItem -LiteralPath (Join-Path $web 'components') -Filter 'app-*.js' | ForEach-Object { "components/$($_.Name)" } | Where-Object { $_ -ne $coupled }) +
            @(Get-ChildItem -LiteralPath (Join-Path $web 'js') -Filter '*.js' | ForEach-Object { "js/$($_.Name)" }) + 'css/base.css', 'theme-gallery.html') {
            & $add (Join-Path $web $rel) (Join-Path $webRoot $rel)
        }
        Get-ChildItem -LiteralPath (Join-Path $TemplateRoot '.specify/themes') -Filter '*.css' | ForEach-Object { & $add $_.FullName (Join-Path $webRoot "themes/$($_.Name)") }
        Get-ChildItem -LiteralPath (Join-Path $TemplateRoot '.specify/layouts') -Filter '*.css' | ForEach-Object { & $add $_.FullName (Join-Path $webRoot "layouts/$($_.Name)") }
        foreach ($rel in 'css/styles.css', $coupled) { $reportOnly += [pscustomobject]@{ Src = (Join-Path $web $rel); Dst = (Join-Path $webRoot $rel) } }

        # App-owned C# infrastructure, Program.cs (security wiring) and the .csproj files (package versions) are never
        # overwritten; they are reported when the golden version (renamed to this app) differs. Tests are app-owned and
        # name the app's own slices, so they are not compared.
        $app = Split-Path (Split-Path $webRoot -Parent) -Leaf
        $golden = Get-GoldenRoot $TemplateRoot
        Get-GoldenFiles $golden | Where-Object { $_ -match '^src/NovApp/(Infrastructure/|Features/Ai/|Program\.cs$)|\.csproj$' } | ForEach-Object {
            $reportOnly += [pscustomobject]@{ Src = (Join-Path $golden $_); Dst = (Join-Path $AppRoot $_.Replace('NovApp', $app)); App = $app }
        }
    }

    $updated = @($pairs | Where-Object { Copy-IfChanged $_.Src $_.Dst } | ForEach-Object { [System.IO.Path]::GetRelativePath($AppRoot, $_.Dst) })
    if (Add-ClaudeSettings $AppRoot $TemplateRoot) { $updated += '.claude/settings.json' }
    # Lines that `vibe slice` and the scaffold write on purpose (slice wiring, the app's own UserSecretsId) are not drift.
    $wiring = '(?m)^[ \t]*(using \w+\.Features\.\w+;|builder\.Services\.Add\w+Slice\(\);|app\.Map\w+Endpoints\(\);|<UserSecretsId>[^<]*</UserSecretsId>)[ \t]*\n'
    $text = { param($path, $app) $t = [System.IO.File]::ReadAllText($path).Replace("`r`n", "`n") -replace $wiring, '' -replace '\n{3,}', "`n`n"; if ($app) { $t.Replace('NovApp', $app) } else { $t } }
    $diverged = @($reportOnly | Where-Object { (Test-Path -LiteralPath $_.Dst) -and ((& $text $_.Src $_.App) -cne (& $text $_.Dst)) } |
        ForEach-Object { "$([System.IO.Path]::GetRelativePath($AppRoot, $_.Dst))  (template: $($_.Src))" })
    $missing = @($reportOnly | Where-Object { -not (Test-Path -LiteralPath $_.Dst) } |
        ForEach-Object { "$([System.IO.Path]::GetRelativePath($AppRoot, $_.Dst))  (template: $($_.Src))" })
    Write-TemplateStamp $AppRoot $TemplateRoot
    [pscustomobject]@{ Updated = $updated; Diverged = $diverged; Missing = $missing }
}
