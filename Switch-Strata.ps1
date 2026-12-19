[CmdletBinding()]
param(
    [Parameter(Position = 0)]
    [string]$Model = "status",
    [int]$HostPort = 0,
    [switch]$SkipWait
)

$ErrorActionPreference = "Stop"
. (Join-Path $PSScriptRoot "Strata-Common.ps1")

$Catalog = Get-StrataCatalog
if ($HostPort -le 0) { $HostPort = $Catalog.HostPort }
$DataDirectory = Join-Path $PSScriptRoot "strata-data"
$DockerDataDirectory = $DataDirectory.Replace("\", "/")
$KeyFile = Join-Path (Join-Path $PSScriptRoot "strata-config") "api-key.txt"

if (-not (Get-Command docker -ErrorAction SilentlyContinue)) {
    throw "Docker CLI not found. Install Docker Desktop first."
}

if ($Model -ieq "status") {
    foreach ($Id in $Catalog.Models.Keys) {
        $Entry = $Catalog.Models[$Id]
        $State = Get-StrataContainerStatus $Entry.container
        "{0,-8} {1,-15} {2}" -f $Id, $Entry.container, $(if ($State) { $State } else { "not created" })
    }
    exit 0
}

$Model = Resolve-StrataModelId -Catalog $Catalog -Name $Model
$Target = $Catalog.Models[$Model]
Test-StrataDocker
$ApiKey = Get-StrataApiKey -KeyFile $KeyFile

function Wait-StrataPortFree([int]$Port) {
    $Deadline = (Get-Date).AddSeconds(60)
    while ((Get-Date) -lt $Deadline) {
        if (-not (Get-NetTCPConnection -LocalPort $Port -State Listen -ErrorAction SilentlyContinue | Select-Object -First 1)) {
            return
        }
        Start-Sleep -Seconds 2
    }
    $Listener = Get-NetTCPConnection -LocalPort $Port -State Listen -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($Listener) {
        $Process = Get-Process -Id $Listener.OwningProcess -ErrorAction SilentlyContinue
        $ProcessName = if ($Process) { $Process.ProcessName } else { "unknown" }
        throw "Port $Port is still held by PID $($Listener.OwningProcess) ($ProcessName). Stop that process, or change host_port in models.yaml and rerun."
    }
}

# Stop whichever other model is running; only the target may hold the GPU and port.
foreach ($OtherId in $Catalog.Models.Keys) {
    $Other = $Catalog.Models[$OtherId]
    if ($Other.container -eq $Target.container) { continue }
    $OtherState = Get-StrataContainerStatus $Other.container
    if ($OtherState -in @("running", "restarting", "paused")) {
        Write-Host "Stopping $($Other.container) ($OtherId) ..."
        docker stop -t 120 $Other.container | Out-Null
        if ($LASTEXITCODE -ne 0) { throw "Could not stop $($Other.container). Check: docker ps -a" }
    }
}

$State = Get-StrataContainerStatus $Target.container
if ($State) {
    $Drift = @(Get-StrataDrift -Model $Target -HostPort $HostPort -ApiKey $ApiKey -DataDirectory $DataDirectory)
    if ($Drift.Count -gt 0) {
        Write-Host "$($Target.container) differs from models.yaml ($($Drift -join '; ')); recreating ..."
        if ($State -in @("running", "restarting", "paused")) {
            docker stop -t 120 $Target.container | Out-Null
        }
        docker rm $Target.container | Out-Null
        if ($LASTEXITCODE -ne 0) { throw "Could not remove $($Target.container). Check: docker ps -a" }
        $State = $null
    }
}

if ($State -eq "running") {
    Write-Host "$($Target.container) is already running."
}
else {
    Wait-StrataPortFree -Port $HostPort
    if (-not $State) {
        Write-Host "Creating $($Target.container) for $Model ($($Target.label)) ..."
        Write-Host "First start may download the model. Watch it: docker logs -f $($Target.container)"
        $DockerArgs = @(
            "run", "-d",
            "--name", $Target.container,
            "--restart", "unless-stopped",
            "--gpus", "all",
            "-p", "0.0.0.0:${HostPort}:8080",
            "--ulimit", "memlock=-1:-1",
            "--shm-size", "2g",
            "--stop-timeout", "120",
            "--mount", "type=bind,source=$DockerDataDirectory,target=/data",
            "-e", "PRESET=$($Target.preset)",
            "-e", "API_KEY=$ApiKey"
        )

        # Strata's downloader signs in to Hugging Face when HF_TOKEN is set.
        $HfToken = Get-StrataHfToken
        if ($HfToken) {
            $DockerArgs += @("-e", "HF_TOKEN=$HfToken")
        }
        else {
            Write-Host "Hint: no Hugging Face token found. Run 'hf auth login' to avoid anonymous download limits." -ForegroundColor Yellow
        }

        foreach ($Entry in $Target.env.GetEnumerator()) {
            $DockerArgs += @("-e", "$($Entry.Key)=$($Entry.Value)")
        }
        $DockerArgs += $Target.image

        docker @DockerArgs | Out-Null
        if ($LASTEXITCODE -ne 0) { throw "Could not create $($Target.container). Check: docker ps -a" }
    }
    else {
        if ($State -notin @("exited", "created")) {
            docker stop -t 120 $Target.container | Out-Null
        }
        Write-Host "Starting $($Target.container) ..."
        docker start $Target.container | Out-Null
        if ($LASTEXITCODE -ne 0) { throw "Could not start $($Target.container). Check: docker logs --tail 100 $($Target.container)" }
    }
}

if ($SkipWait) {
    Write-Host "Active: $($Target.container). Watch it: docker logs -f $($Target.container)"
    exit 0
}

Write-Host "Waiting for http://127.0.0.1:$HostPort/v1/models ..."
$Deadline = (Get-Date).AddHours(12)
while ((Get-Date) -lt $Deadline) {
    try {
        $Models = Invoke-RestMethod `
            -Uri "http://127.0.0.1:$HostPort/v1/models" `
            -Headers @{ Authorization = "Bearer $ApiKey" } `
            -TimeoutSec 8

        if ($Models.data -and $Models.data.Count -gt 0) {
            Write-Host "Serving: $($Models.data[0].id) on http://127.0.0.1:$HostPort/v1 ($($Target.container), $Model)" -ForegroundColor Green
            exit 0
        }
    }
    catch {
        # The model server may still be downloading or initializing.
    }

    $State = Get-StrataContainerStatus $Target.container
    if ($State -ne "running") {
        throw "$($Target.container) is $State before the API was ready. Check: docker logs --tail 100 $($Target.container)"
    }

    Write-Host "[$(Get-Date -Format 'HH:mm:ss')] container $State - waiting for model API ..."
    Start-Sleep -Seconds 15
}

throw "Timed out waiting for the model API on port $HostPort. Check: docker logs --tail 200 $($Target.container)"
