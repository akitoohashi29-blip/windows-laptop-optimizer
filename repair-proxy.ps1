#requires -Version 5.1
<#
.SYNOPSIS
    Diagnoses and clears stale proxy settings on a Windows 10/11 PC.

.DESCRIPTION
    Run from an elevated PowerShell window while logged in as the affected user.
    This script does not need internet access.

    It backs up the current user's Internet Settings registry key, disables stale
    per-user WinINET proxy/PAC settings, resets the WinHTTP proxy, clears proxy
    environment variables, flushes DNS, and tests direct connectivity. It also
    reports Chrome/Edge proxy policies and browser processes using proxy flags.

    Close all browser windows before reopening them after the repair.
#>
[CmdletBinding()]
param()

$ErrorActionPreference = 'Continue'
$ProgressPreference = 'SilentlyContinue'

$desktop = [Environment]::GetFolderPath('Desktop')
if ([string]::IsNullOrWhiteSpace($desktop)) {
    $desktop = Join-Path $env:USERPROFILE 'Desktop'
}
if (-not (Test-Path -LiteralPath $desktop)) {
    New-Item -ItemType Directory -Path $desktop -Force | Out-Null
}

$logPath = Join-Path $desktop 'proxy-repair.log'
$regBackup = Join-Path $desktop 'proxy-settings-backup.reg'
$inet = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Internet Settings'

$transcriptStarted = $false
try {
    Start-Transcript -Path $logPath -Force | Out-Null
    $transcriptStarted = $true

    Write-Host '=== PROXY DIAGNOSTIC AND REPAIR ==='
    Write-Host 'Close all browser windows before testing again.'
    Write-Host ''

    # Backup current-user proxy registry key (best effort)
    & reg.exe export 'HKCU\Software\Microsoft\Windows\CurrentVersion\Internet Settings' $regBackup /y | Out-Null
    if (Test-Path -LiteralPath $regBackup) {
        Write-Host "Registry backup: $regBackup"
    }

    Write-Host ''
    Write-Host '=== BEFORE ==='
    Get-ItemProperty -Path $inet -ErrorAction SilentlyContinue |
        Select-Object ProxyEnable, ProxyServer, ProxyOverride, AutoConfigURL, AutoDetect |
        Format-List
    netsh.exe winhttp show proxy
    $envProxy = @(Get-ChildItem Env: | Where-Object { $_.Name -match '(?i)proxy' })
    if ($envProxy.Count -gt 0) {
        $envProxy | Format-Table -AutoSize
    } else {
        Write-Host 'No proxy environment variables set.'
    }

    # 1) Clear stale per-user WinINET proxy / PAC configuration
    Set-ItemProperty -Path $inet -Name ProxyEnable -Value 0 -Type DWord -ErrorAction SilentlyContinue
    foreach ($name in 'ProxyServer', 'ProxyOverride', 'AutoConfigURL') {
        Remove-ItemProperty -Path $inet -Name $name -ErrorAction SilentlyContinue
    }
    Set-ItemProperty -Path $inet -Name AutoDetect -Value 0 -Type DWord -ErrorAction SilentlyContinue

    # 2) Clear machine-wide WinHTTP proxy
    netsh.exe winhttp reset proxy | Out-Null

    # 3) Clear proxy environment variables for process, current user, and machine
    $proxyVars = 'HTTP_PROXY', 'HTTPS_PROXY', 'ALL_PROXY', 'NO_PROXY', 'http_proxy', 'https_proxy', 'all_proxy', 'no_proxy'
    foreach ($name in $proxyVars) {
        Remove-Item -Path "Env:$name" -ErrorAction SilentlyContinue
        [Environment]::SetEnvironmentVariable($name, $null, 'Process')
        [Environment]::SetEnvironmentVariable($name, $null, 'User')
        try {
            [Environment]::SetEnvironmentVariable($name, $null, 'Machine')
        } catch {
        }
    }

    # 4) Clear DNS cache
    ipconfig.exe /flushdns | Out-Null

    Write-Host ''
    Write-Host '=== AFTER ==='
    Get-ItemProperty -Path $inet -ErrorAction SilentlyContinue |
        Select-Object ProxyEnable, ProxyServer, ProxyOverride, AutoConfigURL, AutoDetect |
        Format-List
    netsh.exe winhttp show proxy

    # 5) Report browser-level proxy policies (not modified automatically)
    Write-Host ''
    Write-Host '=== BROWSER PROXY POLICIES ==='
    $foundPolicy = $false
    $policyKeys = @(
        'HKCU:\Software\Policies\Google\Chrome',
        'HKLM:\SOFTWARE\Policies\Google\Chrome',
        'HKCU:\Software\Policies\Microsoft\Edge',
        'HKLM:\SOFTWARE\Policies\Microsoft\Edge'
    )
    foreach ($key in $policyKeys) {
        if (-not (Test-Path $key)) {
            continue
        }
        $item = Get-ItemProperty -Path $key -ErrorAction SilentlyContinue
        if (-not $item) {
            continue
        }
        foreach ($valueName in 'ProxyMode', 'ProxyServer', 'ProxyPacUrl') {
            $value = $item.$valueName
            if ($value) {
                Write-Host "$key => $valueName = $value"
                $foundPolicy = $true
            }
        }
    }
    if (-not $foundPolicy) {
        Write-Host 'No Chrome/Edge proxy policies found.'
    }

    Write-Host ''
    Write-Host '=== CONNECTIVITY TESTS (direct) ==='
    try {
        $ipTest = Test-NetConnection -ComputerName '1.1.1.1' -Port 443 -InformationLevel Quiet -WarningAction SilentlyContinue
        Write-Host "TCP 1.1.1.1:443 = $ipTest"
    } catch {
        Write-Host "TCP test failed: $($_.Exception.Message)"
    }
    try {
        $nameTest = Test-NetConnection -ComputerName 'www.msftconnecttest.com' -Port 443 -InformationLevel Quiet -WarningAction SilentlyContinue
        Write-Host "TCP+DNS www.msftconnecttest.com:443 = $nameTest"
    } catch {
        Write-Host "TCP+DNS test failed: $($_.Exception.Message)"
    }
    try {
        $response = Invoke-WebRequest -Uri 'http://www.msftconnecttest.com/connecttest.txt' -UseBasicParsing -TimeoutSec 10 -ErrorAction Stop
        Write-Host "HTTP test = $($response.StatusCode) $($response.Content.Trim())"
    } catch {
        Write-Host "HTTP test failed: $($_.Exception.Message)"
    }

    Write-Host ''
    Write-Host '=== BROWSER PROCESSES WITH PROXY FLAGS ==='
    $browserFlags = @(
        Get-CimInstance Win32_Process -Filter "Name='chrome.exe' OR Name='msedge.exe' OR Name='firefox.exe'" -ErrorAction SilentlyContinue |
            Where-Object { $_.CommandLine -match 'proxy' }
    )
    if ($browserFlags.Count -gt 0) {
        $browserFlags | Select-Object Name, CommandLine | Format-List
    } else {
        Write-Host 'No browser processes using a --proxy flag were found.'
    }

    Write-Host ''
    Write-Host "Log saved to: $logPath"
} finally {
    if ($transcriptStarted) {
        try {
            Stop-Transcript | Out-Null
        } catch {
        }
    }
}
