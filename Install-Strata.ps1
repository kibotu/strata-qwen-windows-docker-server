#requires -RunAsAdministrator
<#
.SYNOPSIS
One-time Windows setup for Strata: checks Docker/GPU/storage, creates the shared API key,
configures the firewall, then starts a model from models.yaml through Switch-Strata.ps1.
Safe to rerun: existing key, data, containers and firewall rule are reused or updated.
#>
[CmdletBinding()]
param(
    [string]$Model = "",
    [int]$HostPort = 0,
    [int]$MinimumFreeGB = 60,
    [switch]$SkipGpuTest,
    [switch]$SkipWait,
    [switch]$RegenerateApiKey,
    [switch]$AllowSystemDrive
)

$ErrorActionPreference = "Stop"
. (Join-Path $PSScriptRoot "Strata-Common.ps1")

try {
    $Catalog = Get-StrataCatalog
    if (-not $Model) { $Model = $Catalog.DefaultModel }
    $Model = Resolve-StrataModelId -Catalog $Catalog -Name $Model
}
catch {
    Write-Host "`nERROR: $($_.Exception.Message)" -ForegroundColor Red
    exit 1
}

if ($HostPort -le 0) { $HostPort = $Catalog.HostPort }
$Target = $Catalog.Models[$Model]
$ContainerName = $Target.container
$Image = $Target.image

# All Strata data and configuration live beside this script.
$ScriptDirectory = $PSScriptRoot
$DataDirectory = Join-Path $ScriptDirectory "strata-data"
$ConfigDirectory = Join-Path $ScriptDirectory "strata-config"
$KeyFile = Join-Path $ConfigDirectory "api-key.txt"
$FirewallRuleName = "Strata API TCP $HostPort"

# Docker Desktop handles Windows paths more reliably with forward slashes.
$DockerDataDirectory = $DataDirectory.Replace("\", "/")

function Step([string]$Message) {
    Write-Host "`n==> $Message" -ForegroundColor Cyan
}

function Fail([string]$Message) {
    Write-Host "`nERROR: $Message" -ForegroundColor Red
    exit 1
}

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

function New-ApiKey {
    $Bytes = New-Object byte[] 32
    $Rng = [Security.Cryptography.RandomNumberGenerator]::Create()
    try {
        $Rng.GetBytes($Bytes)
    }
    finally {
        $Rng.Dispose()
    }

    return -join ($Bytes | ForEach-Object { $_.ToString("x2") })
}

Write-Host "==========================================" -ForegroundColor Green
Write-Host "       STRATA WINDOWS INSTALLER"
Write-Host "==========================================" -ForegroundColor Green
Write-Host "Model         : $Model ($($Target.label))"
Write-Host "Container     : $ContainerName"
Write-Host "Image         : $Image"
Write-Host "Script folder : $ScriptDirectory"
Write-Host "Model folder  : $DataDirectory"
Write-Host "Config folder : $ConfigDirectory"
Write-Host "API port      : $HostPort"

# ------------------------------------------------------------
# 1. PowerShell execution policy
# ------------------------------------------------------------

Step "Checking PowerShell execution policy"

$Policies = Get-ExecutionPolicy -List
$MachinePolicy = ($Policies | Where-Object Scope -eq "MachinePolicy").ExecutionPolicy
$UserPolicy = ($Policies | Where-Object Scope -eq "UserPolicy").ExecutionPolicy

if ($MachinePolicy -and $MachinePolicy -ne "Undefined") {
    Write-Host "MachinePolicy is enforced: $MachinePolicy" -ForegroundColor Yellow
}

if ($UserPolicy -and $UserPolicy -ne "Undefined") {
    Write-Host "UserPolicy is enforced: $UserPolicy" -ForegroundColor Yellow
}

if (
    (-not $MachinePolicy -or $MachinePolicy -eq "Undefined") -and
    (-not $UserPolicy -or $UserPolicy -eq "Undefined")
) {
    try {
        Set-ExecutionPolicy -Scope CurrentUser -ExecutionPolicy RemoteSigned -Force
        Write-Host "CurrentUser execution policy set to RemoteSigned." -ForegroundColor Green
    }
    catch {
        Write-Host "Could not change CurrentUser policy: $($_.Exception.Message)" -ForegroundColor Yellow
    }
}

if ($PSCommandPath) {
    Unblock-File -LiteralPath $PSCommandPath -ErrorAction SilentlyContinue
}

# ------------------------------------------------------------
# 2. Check available storage on the script's drive
# ------------------------------------------------------------

Step "Checking available disk space"

$DriveRoot = [System.IO.Path]::GetPathRoot($ScriptDirectory)

if ($DriveRoot -notmatch '^[A-Za-z]:') {
    Fail "This script must run from a local Windows drive. Current location: $ScriptDirectory"
}

# Model files land beside this script and can exceed 100 GB.
if ($DriveRoot.TrimEnd('\') -ieq $env:SystemDrive -and -not $AllowSystemDrive) {
    Fail "This script is on the system drive ($DriveRoot), so Strata data would be written to $DataDirectory and fill C:. Move the Strata folder to a data drive, or rerun with -AllowSystemDrive if C: has the space."
}

$Drive = Get-PSDrive -Name $DriveRoot.Substring(0, 1) -ErrorAction Stop
$FreeGB = [math]::Round($Drive.Free / 1GB, 1)

Write-Host "Available space on $DriveRoot : $FreeGB GB"

if ($FreeGB -lt $MinimumFreeGB) {
    Fail "Only $FreeGB GB is free on this drive. At least $MinimumFreeGB GB is required by this script. Free space or rerun with a lower -MinimumFreeGB value if you have verified your storage requirements."
}

# ------------------------------------------------------------
# 3. Check Docker and NVIDIA
# ------------------------------------------------------------

Step "Checking Docker"

if (-not (Get-Command docker -ErrorAction SilentlyContinue)) {
    Fail "Docker CLI not found. Install Docker Desktop first."
}

try {
    Test-StrataDocker
}
catch {
    Fail $_.Exception.Message
}

Step "Checking where Docker stores images"

$DockerDistros = @(Get-ChildItem "HKCU:\Software\Microsoft\Windows\CurrentVersion\Lxss" -ErrorAction SilentlyContinue |
    ForEach-Object { Get-ItemProperty $_.PSPath } |
    Where-Object { $_.DistributionName -like "docker-desktop*" })

if (-not $DockerDistros) {
    Fail "Could not locate Docker Desktop's WSL disk, so its storage location cannot be verified. Move it with Move-DockerDataToE.ps1 or Settings > Resources > Advanced > Disk image location, then retry."
}

$SystemDriveLetter = $env:SystemDrive.TrimEnd(':')

# The registry records the WSL distro; Docker Desktop's settings record the data folder.
# Either can point at C:, so check both.
$DockerStoragePaths = @(
    $DockerDistros | ForEach-Object { $_.BasePath -replace '^\\\\\?\\', '' }
)

$DockerSettingsFile = Join-Path $env:APPDATA "Docker\settings-store.json"

if (Test-Path $DockerSettingsFile) {
    try {
        $DockerSettings = Get-Content -LiteralPath $DockerSettingsFile -Raw | ConvertFrom-Json

        foreach ($SettingName in "CustomWslDistroDir", "WslDataFolder") {
            $SettingValue = $DockerSettings.$SettingName

            if ($SettingValue -and $DockerStoragePaths -notcontains $SettingValue) {
                $DockerStoragePaths += $SettingValue
            }
        }
    }
    catch {
        Write-Host "Could not read $DockerSettingsFile; relying on the WSL registry only." -ForegroundColor Yellow
    }
}

foreach ($DockerStoragePath in $DockerStoragePaths) {
    $DockerDriveLetter = [System.IO.Path]::GetPathRoot($DockerStoragePath).Substring(0, 1)

    if ($DockerDriveLetter -ieq $SystemDriveLetter) {
        Fail "Docker storage is on ${DockerDriveLetter}: ($DockerStoragePath). Pulling the Strata image would fill C:. Run Move-DockerDataToE.ps1 first, or change Settings > Resources > Advanced > Disk image location, then retry."
    }
}

Write-Host "Docker storage: $($DockerStoragePaths -join ', ')" -ForegroundColor Green

Step "Checking NVIDIA driver"

if (-not (Get-Command nvidia-smi -ErrorAction SilentlyContinue)) {
    Fail "nvidia-smi not found. Install a current NVIDIA Windows driver."
}

nvidia-smi

if ($LASTEXITCODE -ne 0) {
    Fail "NVIDIA driver check failed."
}

# ------------------------------------------------------------
# 4. Create data folders
# ------------------------------------------------------------

Step "Creating folders beside this script"

New-Item -ItemType Directory -Path $DataDirectory -Force | Out-Null
New-Item -ItemType Directory -Path $ConfigDirectory -Force | Out-Null

# ------------------------------------------------------------
# 5. Pull Strata image
# ------------------------------------------------------------

Step "Pulling Strata image ($Image)"

docker pull $Image

if ($LASTEXITCODE -ne 0) {
    Fail "Docker image download failed. Check your network and the image name in models.yaml."
}

# ------------------------------------------------------------
# 6. Test NVIDIA GPU inside Docker
# ------------------------------------------------------------

if (-not $SkipGpuTest) {
    Step "Testing NVIDIA GPU inside Docker"

    docker run --rm --gpus all $Image nvidia-smi

    if ($LASTEXITCODE -ne 0) {
        Fail "Docker cannot access your NVIDIA GPU. Check Docker Desktop WSL2 GPU support and NVIDIA drivers."
    }
}

# ------------------------------------------------------------
# 7. Migrate existing named volume if necessary
# ------------------------------------------------------------

Step "Checking existing Strata data"

$ExistingVolume = @(docker volume ls --format '{{.Name}}' |
    Where-Object { $_ -eq "strata-data" })

$FolderHasData = (Get-ChildItem -LiteralPath $DataDirectory -Force |
    Measure-Object).Count -gt 0

if ($ExistingVolume -and -not $FolderHasData) {

    Step "Migrating existing Docker volume into the script folder"

    Write-Host "Copying existing data. This can take some time."

    docker run --rm `
        --mount "type=volume,source=strata-data,target=/from,readonly" `
        --mount "type=bind,source=$DockerDataDirectory,target=/to" `
        alpine:3.20 `
        sh -c 'cp -a /from/. /to/'

    if ($LASTEXITCODE -ne 0) {
        Fail "Volume migration failed. The original Docker volume has not been deleted."
    }

    Write-Host "Existing data copied successfully." -ForegroundColor Green
}
elseif ($ExistingVolume -and $FolderHasData) {
    Write-Host "Script-folder data already exists. Leaving the old Docker volume untouched." -ForegroundColor Yellow
}

# ------------------------------------------------------------
# 8. Preserve or create API key (shared by every model)
# ------------------------------------------------------------

Step "Preparing API key"

$ApiKey = $null

if (Test-Path $KeyFile) {
    $SavedKey = Get-Content -LiteralPath $KeyFile -Raw

    if ($SavedKey) {
        $ApiKey = $SavedKey.Trim()
    }
}

if ($RegenerateApiKey) {
    $ApiKey = New-ApiKey
    Write-Host "New API key generated. Containers will be recreated on their next start." -ForegroundColor Yellow
}
elseif (-not $ApiKey -or $ApiKey.Length -lt 16) {
    $ApiKey = New-ApiKey
    Write-Host "API key created at $KeyFile" -ForegroundColor Green
}
else {
    Write-Host "Reusing API key at $KeyFile" -ForegroundColor Green
}

Set-Content -LiteralPath $KeyFile -Value $ApiKey -NoNewline -Encoding ASCII

Invoke-Native {
    icacls.exe $KeyFile /inheritance:r `
        /grant:r "${env:USERNAME}:(R)" "Administrators:(F)"
} | Out-Null

if ($LASTEXITCODE -ne 0) {
    Write-Host "Could not restrict API key file permissions automatically." -ForegroundColor Yellow
}

# ------------------------------------------------------------
# 9. Windows Firewall: LAN and Tailscale only
# ------------------------------------------------------------

Step "Configuring Windows Firewall"

try {
    Get-NetFirewallRule -DisplayName $FirewallRuleName `
        -ErrorAction SilentlyContinue |
        Remove-NetFirewallRule -ErrorAction SilentlyContinue

    New-NetFirewallRule `
        -DisplayName $FirewallRuleName `
        -Direction Inbound `
        -Action Allow `
        -Protocol TCP `
        -LocalPort $HostPort `
        -RemoteAddress @("LocalSubnet", "100.64.0.0/10") `
        -Profile Any `
        -Enabled True | Out-Null

    Write-Host "Firewall rule '$FirewallRuleName' created for LAN and Tailscale." -ForegroundColor Green
}
catch {
    Write-Host "Firewall rule creation failed: $($_.Exception.Message)" -ForegroundColor Yellow
}

# ------------------------------------------------------------
# 10. Start (or switch to) the model container
# ------------------------------------------------------------

Step "Starting Strata for $Model"

try {
    & (Join-Path $ScriptDirectory "Switch-Strata.ps1") -Model $Model -HostPort $HostPort -SkipWait:$SkipWait
    if ($LASTEXITCODE -ne 0) {
        Fail "Switch-Strata.ps1 exited with code $LASTEXITCODE."
    }
}
catch {
    Fail $_.Exception.Message
}

# ------------------------------------------------------------
# 11. Final information
# ------------------------------------------------------------

Step "Summary"

Write-Host "Model          : $Model ($($Target.label))"
Write-Host "Container      : $ContainerName"
Write-Host "Image          : $Image"
Write-Host "Model/data     : $DataDirectory"
Write-Host "Configuration  : $KeyFile"
Write-Host "Local API      : http://127.0.0.1:$HostPort/v1"
Write-Host "LAN API        : http://<WINDOWS-LAN-IP>:$HostPort/v1"

Write-Host "`nUseful commands:"
Write-Host "  docker logs -f $ContainerName"
Write-Host "  .\Switch-Strata.ps1 status"
Write-Host "  .\Switch-Strata.ps1 <model>       # model ids: $(@($Catalog.Models.Keys) -join ', ')"

Write-Host "`nFrom another machine on your LAN: use http://<WINDOWS-LAN-IP>:$HostPort/v1 (find the IP with ipconfig)."
Write-Host "Away from home: install Tailscale on both devices, then run: tailscale serve --bg $HostPort"
Write-Host "Use the HTTPS hostname Tailscale prints, followed by /v1. Do not port-forward this API on your router."

Write-Host "`nIMPORTANT: Strata model data is stored in $DataDirectory."
Write-Host "Docker image layers live in Docker Desktop's disk image, which this script verified is off C:."
Write-Host "Tuning, OpenCode setup and troubleshooting: see switch.md."
