# Moves Docker Desktop's WSL2 data disks off C: onto E: and rebuilds Strata.
# Run this in a normal PowerShell window, NOT from the agent that is served by Strata.
#
# Rollback (any step below):
#   docker desktop stop; wsl --shutdown
#   Copy-Item "$env:APPDATA\Docker\settings-store.json.bak" "$env:APPDATA\Docker\settings-store.json" -Force
#   Remove-Item E:\docker -Recurse -Force
#   Rename-Item "$env:LOCALAPPDATA\Docker\wsl-old-on-c" wsl
#   docker desktop start

[CmdletBinding()]
param(
    [string]$TargetRoot = "E:\docker",
    [switch]$Reinstall
)

$ErrorActionPreference = "Stop"

$WslRoot = Join-Path $env:LOCALAPPDATA "Docker\wsl"
$StagingName = "wsl-old-on-c"
$Staging = Join-Path (Split-Path $WslRoot -Parent) $StagingName
$SettingsFile = Join-Path $env:APPDATA "Docker\settings-store.json"

function Step([string]$Message) { Write-Host "`n==> $Message" -ForegroundColor Cyan }
function Fail([string]$Message) {
    Write-Host "`nERROR: $Message" -ForegroundColor Red
    Write-Host "Settings backup: $SettingsFile.bak  Old disks: $Staging"
    Write-Host "If the engine is down, restart it with: docker desktop start"
    exit 1
}

# Docker and wsl write progress and errors to stderr; with ErrorActionPreference Stop
# that must not abort the script.
function Invoke-Native {
    param([scriptblock]$Command)

    $PreviousEap = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        & $Command 2>&1 | ForEach-Object { $_.ToString() }
    }
    finally {
        $ErrorActionPreference = $PreviousEap
    }
}

Step "Stopping Docker Desktop and WSL - the model answering this session goes down"
if (-not (Get-Command docker -ErrorAction SilentlyContinue)) { Fail "docker CLI not found." }

Invoke-Native { docker desktop stop }
Invoke-Native { wsl --shutdown }
Start-Sleep -Seconds 10

Step "Pointing Docker Desktop at $TargetRoot"

if (-not (Test-Path $SettingsFile)) { Fail "Settings file not found: $SettingsFile" }
if (Test-Path $Staging) { Fail "$Staging already exists. Delete it or move it first." }

New-Item -ItemType Directory -Path $TargetRoot -Force | Out-Null

$Settings = Get-Content -LiteralPath $SettingsFile -Raw | ConvertFrom-Json
Copy-Item -LiteralPath $SettingsFile -Destination "$SettingsFile.bak" -Force

# Docker accepts the legacy key and the current one; the unknown one is ignored.
$Settings | Add-Member -NotePropertyName CustomWslDistroDir -NotePropertyValue $TargetRoot -Force
$Settings | Add-Member -NotePropertyName WslDataFolder -NotePropertyValue $TargetRoot -Force

# Go parses this file: a UTF-8 BOM from Set-Content breaks the Docker backend.
[System.IO.File]::WriteAllText(
    $SettingsFile,
    ($Settings | ConvertTo-Json -Depth 8),
    (New-Object System.Text.UTF8Encoding($false))
)

Step "Unregistering the docker-desktop distro so no stale WSL registration points at C:"

Invoke-Native { wsl --unregister docker-desktop }
Start-Sleep -Seconds 5

Step "Setting the old C: disks aside for rollback"

if (Test-Path $WslRoot) {
    Rename-Item -LiteralPath $WslRoot -NewName $StagingName
    Write-Host "Renamed $WslRoot to $Staging"
}

Step "Starting Docker Desktop"

Invoke-Native { docker desktop start }

$Deadline = (Get-Date).AddMinutes(8)
$Ok = $false
do {
    Start-Sleep -Seconds 5
    $PreviousEap = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try { $ServerVersion = docker version --format '{{.Server.Version}}' 2>$null }
    finally { $ErrorActionPreference = $PreviousEap }
    $Ok = ($LASTEXITCODE -eq 0)
} while (-not $Ok -and (Get-Date) -lt $Deadline)

if (-not $Ok) { Fail "Docker engine did not start within 8 minutes." }

Write-Host "Engine: $ServerVersion"

Step "Verifying the disks really are on E:"

$NewDisks = @(Get-ChildItem -LiteralPath $TargetRoot -Recurse -Filter *.vhdx -ErrorAction SilentlyContinue)

if (-not $NewDisks) { Fail "No .vhdx under $TargetRoot. Docker ignored the setting - roll back and use Settings > Resources > Advanced > Disk image location." }
if (Test-Path $WslRoot) { Fail "Docker re-created $WslRoot. The setting was ignored - roll back and use the GUI setting." }

$NewDisks |
    Select-Object Name, @{ Name = "GB"; Expression = { [math]::Round($_.Length / 1GB, 2) } }, FullName |
    Format-Table -AutoSize

Step "Deleting the old C: disks"

Remove-Item -LiteralPath $Staging -Recurse -Force -ErrorAction Stop

Get-PSDrive C | ForEach-Object { Write-Host "C: free now $([math]::Round($_.Free / 1GB, 1)) GB" }

Step "Rebuilding the Strata container"

if ($Reinstall) {
    & (Join-Path $PSScriptRoot "Install-Strata.ps1")
}
else {
    Write-Host "Images and containers were wiped by design. Run:"
    Write-Host "  E:\strata\Install-Strata.ps1"
    Write-Host "The model files on E:\strata\strata-data are reused; images are pulled again when install or a switch needs them."
}
