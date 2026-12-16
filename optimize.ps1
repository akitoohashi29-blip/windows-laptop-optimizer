#requires -Version 5.1
<#
.SYNOPSIS
    Safe, reversible-where-possible optimization for a Windows 10/11 laptop.

.DESCRIPTION
    Runs as Administrator. It backs up current startup/services/tasks, attempts
    a System Restore checkpoint, keeps laptop-friendly defaults (Balanced power,
    hibernation, system-managed pagefile), disables telemetry/suggestions/
    Game DVR, cleans caches safely, and finishes with DISM component cleanup.

    Optional switches enable the more aggressive desktop-style tweaks.

.PARAMETER SkipRestorePoint
    Do not attempt to create a System Restore checkpoint.

.PARAMETER SkipDism
    Skip the DISM component store cleanup.

.PARAMETER SkipWindowsUpdateCache
    Do not clear the Windows Update download cache.

.PARAMETER ClearRecycleBin
    Empty the Recycle Bin. Off by default because it permanently deletes files.

.PARAMETER HighPerformance
    Use the High Performance power plan instead of Balanced.

.PARAMETER DisableHibernation
    Disable hibernation and Fast Startup (powercfg /h off).

.PARAMETER DisableReservedStorage
    Disable Reserved Storage (only when no reboot is pending).
#>
[CmdletBinding()]
param(
    [switch]$SkipRestorePoint,
    [switch]$SkipDism,
    [switch]$SkipWindowsUpdateCache,
    [switch]$ClearRecycleBin,
    [switch]$HighPerformance,
    [switch]$DisableHibernation,
    [switch]$DisableReservedStorage
)

$ErrorActionPreference = 'Continue'
$ProgressPreference = 'SilentlyContinue'

$currentPrincipal = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
if (-not $currentPrincipal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    throw 'This script must be run from an elevated PowerShell window (Run as Administrator).'
}

$desktop = [Environment]::GetFolderPath('Desktop')
if ([string]::IsNullOrWhiteSpace($desktop)) {
    $desktop = Join-Path $env:USERPROFILE 'Desktop'
}
if (-not (Test-Path -LiteralPath $desktop)) {
    New-Item -ItemType Directory -Path $desktop -Force | Out-Null
}

$logPath = Join-Path $desktop 'laptop-optimize.log'
$backupPath = Join-Path $desktop 'laptop-optimization-backup.txt'

function Clean-Cache {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Path
    )

    if (-not (Test-Path -LiteralPath $Path)) {
        return
    }

    $items = @(Get-ChildItem -LiteralPath $Path -Force -ErrorAction SilentlyContinue)
    if ($items.Count -eq 0) {
        return
    }

    $beforeMeasure = Get-ChildItem -LiteralPath $Path -Recurse -Force -File -ErrorAction SilentlyContinue |
        Measure-Object -Property Length -Sum
    $before = 0
    if ($beforeMeasure -and $null -ne $beforeMeasure.Sum) {
        $before = [double]$beforeMeasure.Sum
    }

    foreach ($item in $items) {
        Remove-Item -LiteralPath $item.FullName -Recurse -Force -ErrorAction SilentlyContinue
    }

    $afterMeasure = Get-ChildItem -LiteralPath $Path -Recurse -Force -File -ErrorAction SilentlyContinue |
        Measure-Object -Property Length -Sum
    $after = 0
    if ($afterMeasure -and $null -ne $afterMeasure.Sum) {
        $after = [double]$afterMeasure.Sum
    }

    $freedMB = [math]::Max(0, ($before - $after)) / 1MB
    if ($freedMB -ge 0.1) {
        Write-Host ("Cleaned {0}: freed {1:N1} MB" -f $Path, $freedMB)
    }
}

function Clear-BrowserCaches {
    param(
        [Parameter(Mandatory = $true)]
        [string]$ProcessName,
        [Parameter(Mandatory = $true)]
        [string]$UserDataPath
    )

    if (-not (Test-Path -LiteralPath $UserDataPath)) {
        return
    }
    if (Get-Process -Name $ProcessName -ErrorAction SilentlyContinue) {
        Write-Host "Skipping $ProcessName caches (browser is running)."
        return
    }

    $profiles = Get-ChildItem -LiteralPath $UserDataPath -Directory -ErrorAction SilentlyContinue |
        Where-Object { $_.Name -eq 'Default' -or $_.Name -like 'Profile *' }
    foreach ($profile in $profiles) {
        foreach ($subDir in 'Cache', 'Code Cache', 'GPUCache') {
            Clean-Cache (Join-Path $profile.FullName $subDir)
        }
    }
    foreach ($subDir in 'ShaderCache', 'GrShaderCache') {
        Clean-Cache (Join-Path $UserDataPath $subDir)
    }
}

$transcriptStarted = $false
try {
    Start-Transcript -Path $logPath -Force | Out-Null
    $transcriptStarted = $true

    # --- Pending reboot detection ---
    $pendingReasons = @()
    if (Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending') {
        $pendingReasons += 'CBS'
    }
    if (Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Auto Update\RebootRequired') {
        $pendingReasons += 'WindowsUpdate'
    }
    $pfro = (Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager' -Name PendingFileRenameOperations -ErrorAction SilentlyContinue).PendingFileRenameOperations
    if ($pfro) {
        $pendingReasons += 'PendingFileRenameOperations'
    }
    $hasPendingReboot = $pendingReasons.Count -gt 0

    # --- 0. Backup current state ---
    "=== LAPTOP OPTIMIZER BACKUP ===" | Out-File -FilePath $backupPath -Encoding UTF8
    "Created: $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')" | Out-File -FilePath $backupPath -Append -Encoding UTF8
    if ($hasPendingReboot) {
        "Pending reboot: $($pendingReasons -join ', ')" | Out-File -FilePath $backupPath -Append -Encoding UTF8
    } else {
        "Pending reboot: none" | Out-File -FilePath $backupPath -Append -Encoding UTF8
    }
    "" | Out-File -FilePath $backupPath -Append -Encoding UTF8

    "=== POWER PLAN ===" | Out-File -FilePath $backupPath -Append -Encoding UTF8
    powercfg /getactivescheme | Out-File -FilePath $backupPath -Append -Encoding UTF8

    "=== STARTUP ===" | Out-File -FilePath $backupPath -Append -Encoding UTF8
    Get-CimInstance Win32_StartupCommand -ErrorAction SilentlyContinue |
        Select-Object Name, Command, Location, User |
        Format-List |
        Out-File -FilePath $backupPath -Append -Encoding UTF8

    "=== AUTO SERVICES ===" | Out-File -FilePath $backupPath -Append -Encoding UTF8
    Get-CimInstance Win32_Service -ErrorAction SilentlyContinue |
        Where-Object { $_.StartMode -eq 'Auto' } |
        Select-Object Name, DisplayName, State, PathName |
        Format-List |
        Out-File -FilePath $backupPath -Append -Encoding UTF8

    "=== NON-MICROSOFT TASKS ===" | Out-File -FilePath $backupPath -Append -Encoding UTF8
    Get-ScheduledTask -ErrorAction SilentlyContinue |
        Where-Object { $_.TaskPath -notlike '\Microsoft\*' } |
        Select-Object State, TaskName, TaskPath |
        Format-List |
        Out-File -FilePath $backupPath -Append -Encoding UTF8

    Write-Host "Backup written to $backupPath"

    # --- 1. Restore point ---
    if ($SkipRestorePoint) {
        Write-Host "Restore point skipped (-SkipRestorePoint)."
    } else {
        try {
            Checkpoint-Computer -Description 'Before laptop optimization' -RestorePointType 'MODIFY_SETTINGS' -ErrorAction Stop
            Write-Host "Restore point created."
        } catch {
            Write-Host "Restore point not created: $($_.Exception.Message)"
        }
    }

    # --- 2. Power plan (Balanced is the laptop-safe default) ---
    if ($HighPerformance) {
        powercfg /setactive 8c5e7fda-e8bf-4a96-9a85-a6e23a8c635c 2>$null
        if ($LASTEXITCODE -eq 0) {
            Write-Host "Power plan set to High Performance."
        } else {
            powercfg /setactive 381b4222-f694-41f0-9685-ff5bb260df2e 2>$null
            Write-Host "High Performance unavailable; power plan set to Balanced."
        }
    } else {
        powercfg /setactive 381b4222-f694-41f0-9685-ff5bb260df2e 2>$null
        Write-Host "Power plan set to Balanced."
    }

    if ($DisableHibernation) {
        powercfg /h off
        Write-Host "Hibernation disabled (also disables Fast Startup)."
    }

    # --- 3. Telemetry ---
    foreach ($svcName in 'DiagTrack', 'dmwappushservice') {
        $svc = Get-Service -Name $svcName -ErrorAction SilentlyContinue
        if ($svc) {
            Stop-Service -Name $svcName -Force -ErrorAction SilentlyContinue
            Set-Service -Name $svcName -StartupType Disabled -ErrorAction SilentlyContinue
            Write-Host "Disabled service: $svcName"
        }
    }
    $dataCollection = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\DataCollection'
    New-Item -Path $dataCollection -Force | Out-Null
    Set-ItemProperty -Path $dataCollection -Name AllowTelemetry -Value 0 -Type DWord
    Write-Host "Telemetry disabled."

    # --- 4. Privacy / suggestions ---
    $advertisingInfo = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\AdvertisingInfo'
    New-Item -Path $advertisingInfo -Force | Out-Null
    Set-ItemProperty -Path $advertisingInfo -Name Enabled -Value 0 -Type DWord

    $contentDelivery = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\ContentDeliveryManager'
    New-Item -Path $contentDelivery -Force | Out-Null
    $contentDeliveryValues = @(
        'SoftLandingEnabled',
        'SystemPaneSuggestionsEnabled',
        'RotatingLockScreenOverlayEnabled',
        'SubscribedContent-310093Enabled',
        'SubscribedContent-338387Enabled',
        'SubscribedContent-338388Enabled',
        'SubscribedContent-338389Enabled',
        'SubscribedContent-353694Enabled',
        'SubscribedContent-353696Enabled',
        'SubscribedContent-338393Enabled',
        'SubscribedContent-353698Enabled'
    )
    foreach ($name in $contentDeliveryValues) {
        Set-ItemProperty -Path $contentDelivery -Name $name -Value 0 -Type DWord -ErrorAction SilentlyContinue
    }

    $cloudContent = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\CloudContent'
    New-Item -Path $cloudContent -Force | Out-Null
    Set-ItemProperty -Path $cloudContent -Name DisableWindowsConsumerFeatures -Value 1 -Type DWord
    Set-ItemProperty -Path $cloudContent -Name DisableSoftLanding -Value 1 -Type DWord

    $explorerAdvanced = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced'
    if (Test-Path $explorerAdvanced) {
        foreach ($name in 'TaskbarDa', 'TaskbarMn', 'ShowCopilotButton', 'Start_IrisRecommendations') {
            Set-ItemProperty -Path $explorerAdvanced -Name $name -Value 0 -Type DWord -ErrorAction SilentlyContinue
        }
    }
    Write-Host "Suggestions and ads disabled."

    # --- 5. Game DVR ---
    $gameConfigStore = 'HKCU:\System\GameConfigStore'
    New-Item -Path $gameConfigStore -Force | Out-Null
    Set-ItemProperty -Path $gameConfigStore -Name GameDVR_Enabled -Value 0 -Type DWord -ErrorAction SilentlyContinue

    $gameDvr = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\GameDVR'
    New-Item -Path $gameDvr -Force | Out-Null
    Set-ItemProperty -Path $gameDvr -Name AppCaptureEnabled -Value 0 -Type DWord -ErrorAction SilentlyContinue
    Set-ItemProperty -Path $gameDvr -Name HistoricalCaptureEnabled -Value 0 -Type DWord -ErrorAction SilentlyContinue
    Write-Host "Game DVR disabled."

    # --- 6. Delivery Optimization ---
    $deliveryOptimization = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\DeliveryOptimization\Config'
    New-Item -Path $deliveryOptimization -Force | Out-Null
    Set-ItemProperty -Path $deliveryOptimization -Name DODownloadMode -Value 0 -Type DWord
    Write-Host "Delivery Optimization set to HTTP-only."

    # --- 7. Remove browser auto-launch / known junk startup entries ---
    $runKeys = @(
        'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Run',
        'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Run',
        'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Run'
    )
    foreach ($key in $runKeys) {
        if (-not (Test-Path $key)) {
            continue
        }
        $props = Get-ItemProperty -Path $key -ErrorAction SilentlyContinue
        if (-not $props) {
            continue
        }
        foreach ($prop in $props.PSObject.Properties) {
            if ($prop.Name -like 'PS*') {
                continue
            }
            if ($prop.Value -isnot [string]) {
                continue
            }
            if ($prop.Value -match 'chrome\.exe|msedge\.exe|firefox\.exe|Web Companion|X-VPN|Speedify') {
                Remove-ItemProperty -Path $key -Name $prop.Name -ErrorAction SilentlyContinue
                Write-Host "Removed startup entry: $($prop.Name)"
            }
        }
    }

    # --- 8. VPN services -> Manual (not uninstalled) ---
    $vpnServices = @(
        'EonVPNGatewayService',
        'EonVPNRoutingService',
        'HappService',
        'RocketTunnelHelper',
        'OpenVPNService',
        'OpenVPNServiceInteractive',
        'agent_ovpnconnect',
        'ovpnhelper_service',
        'Speedify'
    )
    foreach ($svcName in $vpnServices) {
        $svc = Get-Service -Name $svcName -ErrorAction SilentlyContinue
        if (-not $svc) {
            continue
        }
        Stop-Service -Name $svcName -Force -ErrorAction SilentlyContinue
        Set-Service -Name $svcName -StartupType Manual -ErrorAction SilentlyContinue
        Write-Host "Set VPN service to Manual: $svcName"
    }

    # --- 9. Suggestion tasks ---
    Get-ScheduledTask -ErrorAction SilentlyContinue |
        Where-Object { $_.TaskName -like 'PlatformExperiencesHelper*' -or $_.TaskName -like 'SoftLanding*' } |
        ForEach-Object {
            Disable-ScheduledTask -InputObject $_ -ErrorAction SilentlyContinue | Out-Null
            Write-Host "Disabled task: $($_.TaskPath)$($_.TaskName)"
        }
    Write-Host "Suggestion tasks processed."

    # --- 10. Cache cleanup ---
    Clean-Cache 'C:\Windows\Temp'
    Clean-Cache (Join-Path $env:LOCALAPPDATA 'Temp')
    Clean-Cache 'C:\Windows\LiveKernelReports'
    Clean-Cache 'C:\Windows\Minidump'
    Clean-Cache 'C:\ProgramData\Microsoft\Windows\WER\ReportQueue'
    Clean-Cache 'C:\ProgramData\Microsoft\Windows\WER\ReportArchive'
    Clean-Cache (Join-Path $env:LOCALAPPDATA 'Microsoft\Windows\WER\ReportQueue')
    Clean-Cache (Join-Path $env:LOCALAPPDATA 'Microsoft\Windows\WER\ReportArchive')
    Clean-Cache (Join-Path $env:LOCALAPPDATA 'D3DSCache')
    Clean-Cache (Join-Path $env:LOCALAPPDATA 'AMD\DxCache')
    Clean-Cache (Join-Path $env:LOCALAPPDATA 'AMD\DxcCache')
    Clean-Cache (Join-Path $env:LOCALAPPDATA 'AMD\GLCache')
    Clean-Cache (Join-Path $env:LOCALAPPDATA 'NVIDIA\DXCache')
    Clean-Cache (Join-Path $env:LOCALAPPDATA 'NVIDIA\GLCache')

    Get-ChildItem -Path 'C:\Windows\Logs\CBS' -Filter 'CbsPersist_*.cab' -File -ErrorAction SilentlyContinue |
        Remove-Item -Force -ErrorAction SilentlyContinue
    Write-Host "Old CBS logs removed."

    Clear-BrowserCaches -ProcessName 'msedge' -UserDataPath (Join-Path $env:LOCALAPPDATA 'Microsoft\Edge\User Data')
    Clear-BrowserCaches -ProcessName 'chrome' -UserDataPath (Join-Path $env:LOCALAPPDATA 'Google\Chrome\User Data')

    $firefoxProfiles = Join-Path $env:LOCALAPPDATA 'Mozilla\Firefox\Profiles'
    if (Test-Path -LiteralPath $firefoxProfiles) {
        if (Get-Process -Name 'firefox' -ErrorAction SilentlyContinue) {
            Write-Host "Skipping firefox caches (browser is running)."
        } else {
            Get-ChildItem -LiteralPath $firefoxProfiles -Directory -ErrorAction SilentlyContinue | ForEach-Object {
                Clean-Cache (Join-Path $_.FullName 'cache2')
            }
        }
    }

    if ($ClearRecycleBin) {
        try {
            Clear-RecycleBin -Force -ErrorAction Stop
            Write-Host "Recycle Bin cleared."
        } catch {
            Write-Host "Recycle Bin not cleared: $($_.Exception.Message)"
        }
    } else {
        Write-Host "Recycle Bin left untouched (use -ClearRecycleBin to empty it)."
    }

    # --- 11. Windows Update cache (skip if reboot pending) ---
    if ($SkipWindowsUpdateCache) {
        Write-Host "Windows Update cache cleanup skipped (-SkipWindowsUpdateCache)."
    } elseif ($hasPendingReboot) {
        Write-Host "Windows Update cache cleanup skipped: reboot pending ($($pendingReasons -join ', '))."
    } else {
        Stop-Service -Name wuauserv, bits, dosvc -Force -ErrorAction SilentlyContinue
        Remove-Item -Path 'C:\Windows\SoftwareDistribution\Download\*' -Recurse -Force -ErrorAction SilentlyContinue
        Start-Service -Name wuauserv, bits, dosvc -ErrorAction SilentlyContinue
        Write-Host "Windows Update download cache cleared."
    }

    # --- 12. Reserved Storage (optional, needs no pending reboot) ---
    if ($DisableReservedStorage) {
        if ($hasPendingReboot) {
            Write-Host "Reserved Storage disable skipped: reboot pending ($($pendingReasons -join ', '))."
        } else {
            Dism.exe /Online /Set-ReservedStorageState /State:Disabled
            Write-Host "Reserved Storage disabled."
        }
    }

    # --- 13. Component store cleanup ---
    if ($SkipDism) {
        Write-Host "DISM component cleanup skipped (-SkipDism)."
    } else {
        Write-Host "Running DISM component cleanup (can take several minutes)..."
        Dism.exe /Online /Cleanup-Image /StartComponentCleanup
        if ($LASTEXITCODE -ne 0) {
            Write-Host "DISM exited with code $LASTEXITCODE."
        }
    }

    # --- 14. TRIM (SSD/NVMe only) ---
    try {
        $sysPart = Get-Partition -DriveLetter C -ErrorAction Stop | Select-Object -First 1
        $sysDiskNumber = [string]$sysPart.DiskNumber
        $sysDisk = Get-Disk -Number $sysPart.DiskNumber -ErrorAction Stop
        $physDisk = Get-PhysicalDisk -ErrorAction SilentlyContinue |
            Where-Object { [string]$_.DeviceID -eq $sysDiskNumber } |
            Select-Object -First 1

        $isSsd = ($sysDisk.MediaType -eq 'SSD') -or
            ($sysDisk.BusType -eq 'NVMe') -or
            ($physDisk -and ($physDisk.MediaType -eq 'SSD' -or $physDisk.BusType -eq 'NVMe'))

        if ($isSsd) {
            Optimize-Volume -DriveLetter C -ReTrim -ErrorAction Stop | Out-Null
            Write-Host "SSD TRIM completed."
        } else {
            Write-Host "C: is not detected as an SSD/NVMe drive; skipping TRIM."
        }
    } catch {
        Write-Host "TRIM skipped: $($_.Exception.Message)"
    }

    # --- 15. Summary ---
    Write-Host ""
    Write-Host "=== SUMMARY ==="
    Get-Volume -DriveLetter C -ErrorAction SilentlyContinue |
        Select-Object DriveLetter, @{n = 'FreeGB'; e = { [math]::Round($_.SizeRemaining / 1GB, 2) } }, @{n = 'FreePercent'; e = { [math]::Round(100 * $_.SizeRemaining / $_.Size, 1) } } |
        Format-List
    Write-Host "Backup: $backupPath"
    Write-Host "Log: $logPath"
} finally {
    if ($transcriptStarted) {
        try {
            Stop-Transcript | Out-Null
        } catch {
        }
    }
}
