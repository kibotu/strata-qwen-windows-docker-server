# Self-check for models.yaml parsing and container drift detection. No Docker calls.
$ErrorActionPreference = "Stop"
. (Join-Path $PSScriptRoot "Strata-Common.ps1")

$Checks = 0
function Assert([bool]$Condition, [string]$Message) {
    if (-not $Condition) { throw "FAIL: $Message" }
    $script:Checks++
}

$Catalog = Get-StrataCatalog
Assert ($Catalog.Models.Count -ge 2) "catalog has models"
Assert ($Catalog.HostPort -eq 8899) "default host_port parsed"
Assert ($Catalog.Models.Contains("qwen4")) "qwen4 present"
Assert ($Catalog.Models["qwen4"].env.CONTEXT -eq 1048576) "integer env value parsed"
Assert ($Catalog.Models["qwen38"].env.STRATA_SET -match "vram-reserve-mib=1856") "quoted env value parsed"
Assert ((Resolve-StrataModelId -Catalog $Catalog -Name "QWEN4") -eq "qwen4") "model ids resolve case-insensitively"

$Key = "0123456789abcdef0123456789abcdef"
$DataDir = "E:\strata\strata-data"
$Model = $Catalog.Models["qwen38"]

function New-FakeInfo($Model, [int]$Port, [string]$Key, [string]$DataDir) {
    $EnvList = @("PRESET=$($Model.preset)", "API_KEY=$Key")
    foreach ($Name in $Model.env.Keys) { $EnvList += "$Name=$($Model.env[$Name])" }
    return ([pscustomobject]@{
        Config = @{ Image = $Model.image; Env = $EnvList }
        HostConfig = @{ PortBindings = @{ '8080/tcp' = @(@{ HostIp = "0.0.0.0"; HostPort = "$Port" }) } }
        Mounts = @(@{ Source = $DataDir; Destination = "/data" })
    } | ConvertTo-Json -Depth 8 | ConvertFrom-Json)
}

$Info = New-FakeInfo $Model 8899 $Key $DataDir
$Drift = @(Compare-StrataContainer -Info $Info -Model $Model -HostPort 8899 -ApiKey $Key -DataDirectory $DataDir)
Assert ($Drift.Count -eq 0) "matching container has no drift (got: $($Drift -join '; '))"

# The launcher defaults PRESET to "docker"; an older container without it still matches.
$Info.Config.Env = @($Info.Config.Env | Where-Object { $_ -notlike "PRESET=*" })
$Drift = @(Compare-StrataContainer -Info $Info -Model $Model -HostPort 8899 -ApiKey $Key -DataDirectory $DataDir)
Assert ($Drift.Count -eq 0) "missing PRESET=docker is tolerated (got: $($Drift -join '; '))"

$Info.Config.Image = "ghcr.io/niko1221/strata:0.0.1"
$Info.HostConfig.PortBindings.'8080/tcp'[0].HostPort = "9000"
$Info.Config.Env = @($Info.Config.Env -replace '^MODEL=.*$', 'MODEL=Wrong') -replace '^API_KEY=.*$', 'API_KEY=deadbeefdeadbeefdeadbeefdeadbeef'
$Info.Mounts[0].Source = "C:/other"
$Drift = @(Compare-StrataContainer -Info $Info -Model $Model -HostPort 8899 -ApiKey $Key -DataDirectory $DataDir)
$Joined = $Drift -join "; "
Assert ($Joined -match "image ") "image drift reported"
Assert ($Joined -match "MODEL=Wrong") "env drift reported"
Assert ($Joined -match "API_KEY differs" -and $Joined -notmatch "deadbeef") "API key drift reported without leaking keys"
Assert ($Joined -match "port ") "port drift reported"
Assert ($Joined -match "data C:/other") "mount drift reported"

Write-Host "All $Checks checks passed."
