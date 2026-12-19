# Shared helpers for the Strata scripts: models.yaml catalog, Docker state, drift checks.
# Dot-source from a script in this folder: . (Join-Path $PSScriptRoot "Strata-Common.ps1")

$Script:StrataHome = $PSScriptRoot
$Script:StrataCatalog = $null

# --- models.yaml -------------------------------------------------------------------------------
# Minimal YAML subset: nested maps by indentation, scalars, quoted strings, [a, b] lists, # comments.
function Read-StrataYamlFile {
    param([string]$Path)

    if (-not (Test-Path -LiteralPath $Path)) {
        throw "Catalog not found: $Path. Restore models.yaml beside the scripts."
    }

    $Entries = @()
    $Number = 0
    foreach ($Raw in [System.IO.File]::ReadLines($Path)) {
        $Number++
        $Line = $Raw
        $InSingle = $false
        $InDouble = $false
        for ($i = 0; $i -lt $Line.Length; $i++) {
            $Char = $Line[$i]
            if ($Char -eq "'" -and -not $InDouble) { $InSingle = -not $InSingle }
            elseif ($Char -eq '"' -and -not $InSingle) { $InDouble = -not $InDouble }
            elseif ($Char -eq '#' -and -not $InSingle -and -not $InDouble) {
                if ($i -eq 0 -or [char]::IsWhiteSpace($Line[$i - 1])) {
                    $Line = $Line.Substring(0, $i)
                    break
                }
            }
        }
        $Trimmed = $Line.Trim()
        if ($Trimmed.Length -eq 0 -or $Trimmed -eq "---") { continue }
        if ($Line -match '^\t') {
            throw "models.yaml line ${Number}: use spaces for indentation, not tabs."
        }
        $Indent = $Line.Length - $Line.TrimStart().Length
        $Entries += [pscustomobject]@{ Indent = $Indent; Text = $Trimmed; Number = $Number }
    }

    $Index = 0
    $Result = Read-StrataYamlMap -Entries $Entries -Index ([ref]$Index) -Indent 0
    if ($Index -lt $Entries.Count) {
        $Bad = $Entries[$Index]
        throw "models.yaml line $($Bad.Number): unexpected line '$($Bad.Text)'."
    }
    return $Result
}

function Read-StrataYamlMap {
    param($Entries, [ref]$Index, [int]$Indent)

    $Map = [ordered]@{}
    while ($Index.Value -lt $Entries.Count) {
        $Entry = $Entries[$Index.Value]
        if ($Entry.Indent -lt $Indent) { break }
        if ($Entry.Indent -gt $Indent) {
            throw "models.yaml line $($Entry.Number): unexpected indentation."
        }
        if ($Entry.Text -notmatch '^([A-Za-z0-9_.-]+):(?:\s+(.*))?$') {
            throw "models.yaml line $($Entry.Number): expected 'key: value', got '$($Entry.Text)'."
        }
        $Key = $Matches[1]
        $Rest = if ($null -ne $Matches[2]) { $Matches[2].Trim() } else { "" }
        if ($Map.Contains($Key)) {
            throw "models.yaml line $($Entry.Number): duplicate key '$Key'."
        }
        $Index.Value++
        if ($Rest.Length -eq 0) {
            if ($Index.Value -lt $Entries.Count -and $Entries[$Index.Value].Indent -gt $Indent) {
                $ChildIndent = $Entries[$Index.Value].Indent
                $Map[$Key] = Read-StrataYamlMap -Entries $Entries -Index $Index -Indent $ChildIndent
            }
            else {
                $Map[$Key] = ""
            }
        }
        else {
            $Map[$Key] = ConvertFrom-StrataYamlScalar -Text $Rest -Number $Entry.Number
        }
    }
    return $Map
}

function ConvertFrom-StrataYamlScalar {
    param([string]$Text, [int]$Number)

    if ($Text -match '^"(.*)"$') { return $Matches[1] }
    if ($Text -match "^'(.*)'$") { return $Matches[1] }
    if ($Text -match '^\[(.*)\]$') {
        $Inner = $Matches[1].Trim()
        if ($Inner.Length -eq 0) { return @() }
        return @($Inner -split ',' | ForEach-Object { ConvertFrom-StrataYamlScalar -Text $_.Trim() -Number $Number })
    }
    if ($Text -match '^(true|false)$') { return ($Matches[1] -eq 'true') }
    if ($Text -match '^-?\d+$') { return [int]$Text }
    if ($Text -match '^[\[\]{}]' -or $Text -match ':\s') {
        throw "models.yaml line ${Number}: quote values that contain ': ' or start with [ {."
    }
    return $Text
}

function Get-StrataCatalog {
    if ($Script:StrataCatalog) { return $Script:StrataCatalog }

    $Path = Join-Path $Script:StrataHome "models.yaml"
    $Raw = Read-StrataYamlFile -Path $Path
    if (-not $Raw.Contains("models") -or $Raw.models.Count -eq 0) {
        throw "models.yaml: no models defined. Add at least one entry under 'models:'."
    }

    $Port = if ($Raw.Contains("host_port")) { [int]$Raw.host_port } else { 8899 }
    if ($Port -lt 1 -or $Port -gt 65535) {
        throw "models.yaml: host_port must be between 1 and 65535."
    }
    $Default = if ($Raw.Contains("default_model")) { "$($Raw.default_model)" } else { "" }

    $Models = [ordered]@{}
    foreach ($Id in $Raw.models.Keys) {
        $Entry = $Raw.models[$Id]
        if ($Id -notmatch '^[A-Za-z0-9][A-Za-z0-9_-]*$') {
            throw "models.yaml: model id '$Id' may only use letters, digits, '-' and '_'."
        }
        foreach ($Field in "label", "container", "preset", "image") {
            if (-not $Entry.Contains($Field) -or "$($Entry[$Field])".Trim().Length -eq 0) {
                throw "models.yaml: model '$Id' is missing '$Field'."
            }
        }
        if ($Entry.container -notmatch '^[A-Za-z0-9][A-Za-z0-9_.-]*$') {
            throw "models.yaml: model '$Id' has invalid container name '$($Entry.container)'."
        }
        if (-not $Entry.Contains("env") -or $Entry.env.Count -eq 0) {
            throw "models.yaml: model '$Id' is missing 'env'."
        }
        foreach ($Key in $Entry.env.Keys) {
            if ($Key -notmatch '^[A-Z][A-Z0-9_]*$') {
                throw "models.yaml: model '$Id' env key '$Key' must be UPPER_SNAKE_CASE."
            }
        }
        if (@($Models.Values | Where-Object { $_.container -eq $Entry.container }).Count -gt 0) {
            throw "models.yaml: container '$($Entry.container)' is used by two models."
        }
        $Models[$Id] = $Entry
    }
    if ($Default -and -not $Models.Contains($Default)) {
        throw "models.yaml: default_model '$Default' is not listed under models."
    }

    $Script:StrataCatalog = @{
        Path         = $Path
        DefaultModel = $Default
        HostPort     = $Port
        Models       = $Models
    }
    return $Script:StrataCatalog
}

function Resolve-StrataModelId {
    param($Catalog, [string]$Name)

    if ($Name) {
        foreach ($Id in $Catalog.Models.Keys) {
            if ($Id -ieq $Name) { return $Id }
        }
    }
    $Ids = @($Catalog.Models.Keys) -join ", "
    if (-not $Name) {
        throw "No model given. Pick one of: $Ids (or 'status'). See models.yaml."
    }
    throw "Unknown model '$Name'. Pick one of: $Ids (or 'status'). See models.yaml."
}

# --- Docker ------------------------------------------------------------------------------------
function Test-StrataDocker {
    if (-not (Get-Command docker -ErrorAction SilentlyContinue)) {
        throw "Docker CLI not found. Install Docker Desktop first."
    }
    $Previous = $ErrorActionPreference
    $ErrorActionPreference = "Continue"
    try { docker version --format '{{.Server.Version}}' 2>$null | Out-Null }
    finally { $ErrorActionPreference = $Previous }
    if ($LASTEXITCODE -ne 0) {
        throw "Docker Desktop is not running. Start Docker Desktop, wait for its engine, then rerun."
    }
}

function Get-StrataContainerStatus {
    param([string]$Container)

    $Previous = $ErrorActionPreference
    $ErrorActionPreference = "Continue"
    try {
        $Value = docker inspect --format '{{.State.Status}}' $Container 2>$null
        if ($LASTEXITCODE -ne 0) { return $null }
        return "$Value".Trim()
    }
    finally { $ErrorActionPreference = $Previous }
}

function Get-StrataContainerInfo {
    param([string]$Container)

    $Previous = $ErrorActionPreference
    $ErrorActionPreference = "Continue"
    try {
        $Json = docker inspect $Container 2>$null
        if ($LASTEXITCODE -ne 0 -or -not $Json) { return $null }
        return (@(($Json -join "`n") | ConvertFrom-Json))[0]
    }
    finally { $ErrorActionPreference = $Previous }
}

# Compares a parsed `docker inspect` object with the catalog entry. Returns human-readable differences.
function Compare-StrataContainer {
    param(
        $Info,
        $Model,
        [int]$HostPort,
        [string]$ApiKey,
        [string]$DataDirectory
    )

    $Reasons = @()
    if (-not $Info) { return @("not created") }

    if ($Info.Config.Image -ne $Model.image) {
        $Reasons += "image $($Info.Config.Image) -> $($Model.image)"
    }

    $ActualEnv = @{}
    foreach ($Entry in @($Info.Config.Env)) {
        $Pair = "$Entry" -split '=', 2
        if ($Pair.Count -eq 2) { $ActualEnv[$Pair[0]] = $Pair[1] }
    }
    $ExpectedEnv = @{}
    foreach ($Key in $Model.env.Keys) { $ExpectedEnv[$Key] = "$($Model.env[$Key])" }
    $ExpectedEnv["PRESET"] = "$($Model.preset)"
    $ExpectedEnv["API_KEY"] = $ApiKey
    foreach ($Key in $ExpectedEnv.Keys) {
        $Actual = $ActualEnv[$Key]
        $Expected = $ExpectedEnv[$Key]
        # Strata's launcher defaults PRESET to "docker", so older containers omit it.
        if ($Key -eq "PRESET" -and $Expected -eq "docker" -and -not $ActualEnv.ContainsKey("PRESET")) { continue }
        if ($null -eq $Actual) { $Reasons += "missing $Key"; continue }
        if ($Actual -ne $Expected) {
            if ($Key -eq "API_KEY") { $Reasons += "API_KEY differs" }
            else { $Reasons += "$Key=$Actual -> $Expected" }
        }
    }

    $PortOk = $false
    if ($Info.HostConfig.PortBindings) {
        $Binding = $Info.HostConfig.PortBindings.'8080/tcp'
        foreach ($Candidate in @($Binding)) {
            if ($Candidate -and "$($Candidate.HostPort)" -eq "$HostPort" -and @("0.0.0.0", "") -contains "$($Candidate.HostIp)") {
                $PortOk = $true
            }
        }
    }
    if (-not $PortOk) { $Reasons += "port -> 0.0.0.0:${HostPort}" }

    $WantedSource = $DataDirectory.Replace("\", "/").TrimEnd("/")
    $MountSeen = $false
    foreach ($Mount in @($Info.Mounts)) {
        if ($Mount.Destination -eq "/data") {
            $MountSeen = $true
            $Source = "$($Mount.Source)".Replace("\", "/").TrimEnd("/")
            if ($Source -ine $WantedSource) { $Reasons += "data $Source -> $WantedSource" }
        }
    }
    if (-not $MountSeen) { $Reasons += "missing /data mount" }

    return $Reasons
}

function Get-StrataDrift {
    param($Model, [int]$HostPort, [string]$ApiKey, [string]$DataDirectory)

    $Info = Get-StrataContainerInfo -Container $Model.container
    return @(Compare-StrataContainer -Info $Info -Model $Model -HostPort $HostPort -ApiKey $ApiKey -DataDirectory $DataDirectory)
}

# --- Host helpers ------------------------------------------------------------------------------
function Get-StrataApiKey {
    param([string]$KeyFile)

    if (-not (Test-Path -LiteralPath $KeyFile)) {
        throw "API key not found: $KeyFile. Run Install-Strata.ps1 once to create it."
    }
    $Key = (Get-Content -LiteralPath $KeyFile -Raw).Trim()
    if ($Key.Length -lt 16) {
        throw "API key in $KeyFile looks truncated. Run Install-Strata.ps1 -RegenerateApiKey, then recreate the containers."
    }
    return $Key
}

# Strata's downloader uses HF_TOKEN for Hugging Face requests. Prefer the hf CLI login, then env, then ~/.env.
function Get-StrataHfToken {
    $Hf = Get-Command hf -ErrorAction SilentlyContinue
    if ($Hf) {
        $Previous = $ErrorActionPreference
        $ErrorActionPreference = "Continue"
        try {
            $Token = "$(& $Hf.Source auth token 2>$null)".Trim()
            if ($LASTEXITCODE -eq 0 -and $Token -match '^hf_\S+$') {
                # hf auth token returns a stored token even when Hugging Face rejects it.
                $Who = "$(& $Hf.Source auth whoami 2>&1)"
                if ($Who -notmatch 'Invalid user token') { return $Token }
                Write-Host "Hint: Hugging Face rejected the stored 'hf' token. Run 'hf auth login --force' to refresh it." -ForegroundColor Yellow
            }
        }
        finally { $ErrorActionPreference = $Previous }
    }
    if ("$env:HF_TOKEN" -match '^hf_\S+$') { return "$env:HF_TOKEN".Trim() }
    $EnvFile = Join-Path $HOME ".env"
    if (Test-Path -LiteralPath $EnvFile) {
        $Line = Get-Content -LiteralPath $EnvFile -ErrorAction SilentlyContinue |
            Where-Object { $_ -match '^\s*(HF_TOKEN|HUGGING_FACE_HUB_TOKEN)\s*=' } |
            Select-Object -First 1
        if ($Line -and $Line -match '^\s*(?:HF_TOKEN|HUGGING_FACE_HUB_TOKEN)\s*=\s*[''"]?([^''"\s]+)') {
            if ($Matches[1] -match '^hf_\S+$') { return $Matches[1] }
        }
    }
    return $null
}
