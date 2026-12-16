#requires -Version 5.1
<#
.SYNOPSIS
    Read-only audit of a Windows 10/11 laptop before optimization.

.DESCRIPTION
    Collects hardware, disk health, startup items, non-Microsoft services and
    scheduled tasks, large installed apps, pending reboot state, Defender
    status, power configuration, and a battery report.

    This script makes no changes to the system.

.PARAMETER OutputPath
    Optional path for the text transcript. Defaults to Desktop\laptop-audit.txt.
#>
[CmdletBinding()]
param(
    [string]$OutputPath
)

$ErrorActionPreference = 'Continue'
$ProgressPreference = 'SilentlyContinue'

$desktop = [Environment]::GetFolderPath('Desktop')
if ([string]::IsNullOrWhiteSpace($desktop)) {
    $desktop = Join-Path $env:USERPROFILE 'Desktop'
}
if (-not (Test-Path -LiteralPath $desktop)) {
    New-Item -ItemType Directory -Path $desktop -Force | Out-Null
}
if ([string]::IsNullOrWhiteSpace($OutputPath)) {
    $OutputPath = Join-Path $desktop 'laptop-audit.txt'
}

$transcriptStarted = $false
try {
    Start-Transcript -Path $OutputPath -Force | Out-Null
    $transcriptStarted = $true

    Write-Host "=== SYSTEM ==="
    Get-CimInstance Win32_ComputerSystem -ErrorAction SilentlyContinue |
        Select-Object Manufacturer, Model, SystemType, @{n = 'RAM_GB'; e = { [math]::Round($_.TotalPhysicalMemory / 1GB, 1) } } |
        Format-List
    Get-CimInstance Win32_Processor -ErrorAction SilentlyContinue |
        Select-Object Name, NumberOfCores, NumberOfLogicalProcessors |
        Format-List
    Get-CimInstance Win32_OperatingSystem -ErrorAction SilentlyContinue |
        Select-Object Caption, Version, BuildNumber, LastBootUpTime |
        Format-List
    Get-CimInstance Win32_Battery -ErrorAction SilentlyContinue |
        Select-Object Name, EstimatedChargeRemaining, BatteryStatus |
        Format-List

    Write-Host "=== DISKS ==="
    Get-PhysicalDisk -ErrorAction SilentlyContinue |
        Select-Object FriendlyName, MediaType, BusType, HealthStatus, OperationalStatus, @{n = 'SizeGB'; e = { [math]::Round($_.Size / 1GB, 1) } } |
        Format-Table -AutoSize

    Get-PhysicalDisk -ErrorAction SilentlyContinue | ForEach-Object {
        $disk = $_
        $counter = $disk | Get-StorageReliabilityCounter -ErrorAction SilentlyContinue
        if ($counter) {
            [pscustomobject]@{
                DeviceId     = $disk.DeviceID
                FriendlyName = $disk.FriendlyName
                Temperature  = $counter.Temperature
                Wear         = $counter.Wear
                PowerOnHours = $counter.PowerOnHours
            }
        }
    } | Format-Table -AutoSize

    Get-Volume -ErrorAction SilentlyContinue |
        Where-Object { $_.DriveLetter } |
        Select-Object DriveLetter, FileSystemLabel, FileSystem, @{n = 'SizeGB'; e = { [math]::Round($_.Size / 1GB, 1) } }, @{n = 'FreeGB'; e = { [math]::Round($_.SizeRemaining / 1GB, 1) } } |
        Format-Table -AutoSize

    Write-Host "=== STARTUP ==="
    Get-CimInstance Win32_StartupCommand -ErrorAction SilentlyContinue |
        Select-Object Name, Command, Location, User |
        Format-Table -AutoSize -Wrap

    Write-Host "=== NON-MICROSOFT AUTO SERVICES ==="
    Get-CimInstance Win32_Service -ErrorAction SilentlyContinue |
        Where-Object { $_.StartMode -eq 'Auto' -and $_.PathName -notmatch 'Microsoft|Windows' } |
        Select-Object State, Name, DisplayName, PathName |
        Format-Table -AutoSize -Wrap

    Write-Host "=== NON-MICROSOFT TASKS ==="
    Get-ScheduledTask -ErrorAction SilentlyContinue |
        Where-Object { $_.TaskPath -notlike '\Microsoft\*' } |
        Select-Object State, TaskName, TaskPath |
        Sort-Object TaskPath, TaskName |
        Format-Table -AutoSize

    Write-Host "=== INSTALLED APPS OVER 100 MB ==="
    $uninstallKeys = @(
        'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*',
        'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*',
        'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*'
    )
    Get-ItemProperty -Path $uninstallKeys -ErrorAction SilentlyContinue |
        Where-Object { $_.DisplayName -and $_.EstimatedSize -gt 102400 } |
        Select-Object DisplayName, DisplayVersion, Publisher, @{n = 'GB'; e = { [math]::Round($_.EstimatedSize / 1MB, 2) } }, InstallLocation |
        Sort-Object GB -Descending |
        Format-Table -AutoSize -Wrap

    Write-Host "=== PENDING REBOOT ==="
    $pending = @()
    if (Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending') {
        $pending += 'CBS'
    }
    if (Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Auto Update\RebootRequired') {
        $pending += 'WindowsUpdate'
    }
    $pfro = (Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager' -Name PendingFileRenameOperations -ErrorAction SilentlyContinue).PendingFileRenameOperations
    if ($pfro) {
        $pending += 'PendingFileRenameOperations'
    }
    if ($pending.Count -gt 0) {
        Write-Host "Pending reboot: $($pending -join ', ')"
    } else {
        Write-Host "No pending reboot detected."
    }

    Write-Host "=== DEFENDER ==="
    try {
        Get-MpComputerStatus -ErrorAction Stop |
            Select-Object RealTimeProtectionEnabled, AntivirusEnabled, QuickScanEndTime, FullScanEndTime |
            Format-List
    } catch {
        Write-Host "Defender status unavailable: $($_.Exception.Message)"
    }

    Write-Host "=== POWER ==="
    powercfg /getactivescheme
    powercfg /a
    $hibernateEnabled = (Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\Power' -Name HibernateEnabled -ErrorAction SilentlyContinue).HibernateEnabled
    Write-Host "HibernateEnabled registry value: $hibernateEnabled"

    Write-Host "=== PAGEFILE ==="
    Get-CimInstance Win32_PageFileUsage -ErrorAction SilentlyContinue |
        Select-Object Name, AllocatedBaseSize, CurrentUsage, PeakUsage |
        Format-Table -AutoSize
    Get-CimInstance Win32_ComputerSystem -ErrorAction SilentlyContinue |
        Select-Object AutomaticManagedPagefile |
        Format-List

    Write-Host "=== BATTERY REPORT ==="
    $batteryReport = Join-Path $desktop 'battery-report.html'
    powercfg /batteryreport /output $batteryReport
    if (Test-Path -LiteralPath $batteryReport) {
        Write-Host "Battery report: $batteryReport"
    } else {
        Write-Host "Battery report was not generated (a battery may not be present)."
    }
} finally {
    if ($transcriptStarted) {
        Write-Host ""
        Write-Host "Audit saved to $OutputPath"
        try {
            Stop-Transcript | Out-Null
        } catch {
        }
    }
}
