<#
.SYNOPSIS
    One-command installer for the Windows Laptop Optimizer.

.DESCRIPTION
    Run from an elevated PowerShell window. Downloads audit.ps1 and optimize.ps1
    from the public GitHub repository, runs the read-only audit, then applies
    the safe laptop optimization defaults.

    Usage:
        irm 'https://raw.githubusercontent.com/akitoohashi29-blip/windows-laptop-optimizer/main/install.ps1' | iex
#>

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

try {
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
} catch {
}

$selfUrl = 'https://raw.githubusercontent.com/akitoohashi29-blip/windows-laptop-optimizer/main/install.ps1'
$currentPrincipal = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
if (-not $currentPrincipal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Write-Host 'Administrator rights are required. Requesting elevation (approve the UAC prompt)...'
    $elevatedCommand = "[Net.ServicePointManager]::SecurityProtocol=[Net.SecurityProtocolType]::Tls12; irm '$selfUrl' | iex"
    $elevatedArgs = "-NoProfile -ExecutionPolicy Bypass -NoExit -Command `"$elevatedCommand`""
    try {
        Start-Process -FilePath 'powershell.exe' -Verb RunAs -ArgumentList $elevatedArgs
    } catch {
        throw "Elevation was cancelled or failed. Open PowerShell as Administrator and run the command again. Error: $($_.Exception.Message)"
    }
    return
}

$repoBase = 'https://raw.githubusercontent.com/akitoohashi29-blip/windows-laptop-optimizer/main'
$workDir = Join-Path $env:TEMP 'WindowsLaptopOptimizer'
New-Item -ItemType Directory -Path $workDir -Force | Out-Null

$scripts = @('audit.ps1', 'optimize.ps1')
foreach ($scriptName in $scripts) {
    $destination = Join-Path $workDir $scriptName
    Write-Host "Downloading $scriptName ..."
    try {
        Invoke-WebRequest -Uri "$repoBase/$scriptName" -OutFile $destination -UseBasicParsing
    } catch {
        throw "Could not download $scriptName from $repoBase. Check your internet connection. Error: $($_.Exception.Message)"
    }
}

Write-Host ""
Write-Host "=================================================="
Write-Host " Step 1/2: Read-only audit"
Write-Host "=================================================="
& (Join-Path $workDir 'audit.ps1')

Write-Host ""
Write-Host "=================================================="
Write-Host " Step 2/2: Safe laptop optimization"
Write-Host "=================================================="
& (Join-Path $workDir 'optimize.ps1')

$desktop = [Environment]::GetFolderPath('Desktop')
if ([string]::IsNullOrWhiteSpace($desktop)) {
    $desktop = Join-Path $env:USERPROFILE 'Desktop'
}

Write-Host ""
Write-Host "=================================================="
Write-Host " Finished"
Write-Host "=================================================="
Write-Host "Reports and logs are on your Desktop:"
Write-Host "  $(Join-Path $desktop 'laptop-audit.txt')"
Write-Host "  $(Join-Path $desktop 'battery-report.html')"
Write-Host "  $(Join-Path $desktop 'laptop-optimization-backup.txt')"
Write-Host "  $(Join-Path $desktop 'laptop-optimize.log')"
Write-Host ""
Write-Host "A reboot is recommended if Windows reports a pending update."
