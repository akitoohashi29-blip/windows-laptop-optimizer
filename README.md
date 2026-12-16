# Windows Laptop Optimizer

One-command, audit-first cleanup and tuning for a Windows 10/11 laptop.

## Install and run (single command)

Open **PowerShell** (normal or Administrator) and paste this single command:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -Command "[Net.ServicePointManager]::SecurityProtocol=[Net.SecurityProtocolType]::Tls12; irm 'https://raw.githubusercontent.com/akitoohashi29-blip/windows-laptop-optimizer/main/install.ps1' | iex"
```

If PowerShell is not elevated, the installer asks for Administrator rights via UAC and continues in an elevated window. The installer downloads `audit.ps1` and `optimize.ps1` from this repository, runs the read-only audit, then applies the safe laptop optimization defaults.

Requirements: Windows 10 or 11, an Administrator-capable account, and an internet connection. Run it while logged in as the laptop user whose profile you want to tune (the privacy/HKCU tweaks apply to the account that runs the script).

## What it does

1. **Audit (read-only)**
   - Hardware, Windows version/build, battery, disks and disk health
   - Startup items, non-Microsoft auto services and scheduled tasks
   - Installed apps over 100 MB
   - Pending reboot state, Defender, power settings, pagefile
   - Saves `laptop-audit.txt` and `battery-report.html` to the Desktop

2. **Backup and restore point**
   - Saves startup entries, auto services, non-Microsoft tasks and the active power plan to `laptop-optimization-backup.txt` on the Desktop
   - Attempts to create a System Restore checkpoint before changes

3. **Laptop-safe optimization defaults**
   - Balanced power plan
   - Keeps hibernation / Fast Startup and the system-managed pagefile
   - Disables telemetry (`DiagTrack`, `dmwappushservice`, `AllowTelemetry=0`)
   - Disables Windows suggestions/ads and Game DVR
   - Sets Delivery Optimization to HTTP-only
   - Removes known browser auto-launch and junk VPN startup entries
   - Stops known third-party VPN services and sets them to Manual (does not uninstall apps)
   - Disables suggestion scheduled tasks (`PlatformExperiencesHelper*`, `SoftLanding*`)
   - Cleans safe temp/cache locations: Windows Temp, user Temp, crash dumps, WER reports, GPU shader/DX caches, old CBS logs, and browser caches for closed browsers
   - Leaves the Recycle Bin untouched by default
   - Clears the Windows Update download cache when no reboot is pending
   - Runs DISM component cleanup (`/StartComponentCleanup`, without `/ResetBase`)
   - Trims C: only if it is detected as SSD/NVMe

It does **not** uninstall apps, remove personal files, alter the pagefile by default, or touch any relay/VPN infrastructure.

## Output files on the Desktop

| File | Purpose |
| --- | --- |
| `laptop-audit.txt` | Full audit output |
| `battery-report.html` | Windows battery report |
| `laptop-optimization-backup.txt` | Pre-change startup, services, tasks and power plan |
| `laptop-optimize.log` | Full optimization log and freed-space summary |

## Optional switches

The one-line installer uses the safe defaults. To enable optional tweaks, download `optimize.ps1` manually and run it from an elevated PowerShell window:

```powershell
Invoke-WebRequest 'https://raw.githubusercontent.com/akitoohashi29-blip/windows-laptop-optimizer/main/optimize.ps1' -OutFile "$env:TEMP\optimize.ps1" -UseBasicParsing
powershell -NoProfile -ExecutionPolicy Bypass -File "$env:TEMP\optimize.ps1"
```

Available switches:

| Switch | Effect |
| --- | --- |
| `-HighPerformance` | Use the High Performance power plan (more heat/battery drain) |
| `-DisableHibernation` | Disable hibernation and Fast Startup (frees disk space equal to ~40% of RAM); desktop-style tweak |
| `-DisableReservedStorage` | Disable Reserved Storage (skipped automatically if a reboot is pending) |
| `-ClearRecycleBin` | Empty the Recycle Bin (off by default because it deletes files) |
| `-SkipDism` | Skip DISM component cleanup |
| `-SkipWindowsUpdateCache` | Skip Windows Update cache cleanup |
| `-SkipRestorePoint` | Skip the System Restore checkpoint attempt |

Example:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File "$env:TEMP\optimize.ps1" -HighPerformance -DisableHibernation
```

## Stale proxy repair (works offline)

The optimizer stops known third-party VPN services and sets them to Manual, but it does **not** change proxy settings. If a browser reports `ERR_PROXY_CONNECTION_FAILED` even though no proxy is configured, run `repair-proxy.ps1` from an elevated PowerShell window while logged in as the affected user:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -Command "irm 'https://raw.githubusercontent.com/akitoohashi29-blip/windows-laptop-optimizer/main/repair-proxy.ps1' | iex"
```

If the PC has no internet, copy `repair-proxy.ps1` onto it and run it locally instead (the script itself needs no internet). It backs up `HKCU\Software\Microsoft\Windows\CurrentVersion\Internet Settings`, clears stale WinINET/WinHTTP proxy and PAC settings, clears proxy environment variables, flushes DNS, and runs direct connectivity tests. Close all browser windows and reopen them afterward. If a browser still fails, check its extensions and shortcut for `--proxy-server` flags, and check Firefox's own Network Settings proxy mode.

## Rollback notes

- **Restore point:** If System Protection is enabled, open System Restore (`rstrui.exe`) and choose "Before laptop optimization".
- **Startup / services / tasks:** Compare with `laptop-optimization-backup.txt` on the Desktop.
- **Power plan:** Balanced: `powercfg /setactive 381b4222-f694-41f0-9685-ff5bb260df2e`; High Performance: `powercfg /setactive 8c5e7fda-e8bf-4a96-9a85-a6e23a8c635c`.
- **Telemetry service:** `Set-Service DiagTrack -StartupType Automatic; Start-Service DiagTrack`.
- **Hibernation:** `powercfg /h on`.
- **Reserved Storage:** `Dism /Online /Set-ReservedStorageState /State:Enabled`.
- **Run audit again** after a reboot to verify free space, disk health and startup items.

## Notes

- A pending reboot can prevent full cleanup (Windows Update cache and Reserved Storage are skipped). Reboot and run the command again if you want those completed.
- DISM component cleanup can take several minutes; this is normal.
- Review `laptop-audit.txt` if you want to decide which large installed apps to uninstall manually.
- Provided as-is under the MIT License. Review the scripts before running them on any machine.
