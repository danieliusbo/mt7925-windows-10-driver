<#
.SYNOPSIS
    Undoes Install-MT7925-WiFi.ps1: removes the MediaTek driver from the MT7925
    card and deletes that driver package from the driver store.
.PARAMETER AllMediaTek
    Also delete every other staged mtkwl6ex / mtkwecx package.
#>
[CmdletBinding()]
param([switch]$AllMediaTek)

$ErrorActionPreference = 'Stop'
function Leaf([string]$p) { if ($p) { ($p -split '[\\/]')[-1] } }
function Log([string]$m, [string]$c = 'Gray') { Write-Host ('[{0:HH:mm:ss}] {1}' -f (Get-Date), $m) -ForegroundColor $c }

$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole(
    [Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $isAdmin) { Log 'Run as Administrator (double-click Uninstall-MT7925-WiFi.bat).' Red; exit 1 }

$targets = New-Object System.Collections.Generic.List[string]
$d = Get-PnpDevice -PresentOnly -ErrorAction SilentlyContinue |
     Where-Object { $_.InstanceId -match '^PCI\\VEN_14C3&DEV_(7925|0717)'  } | Select-Object -First 1
if ($d) {
    $inf = (Get-PnpDeviceProperty -InstanceId $d.InstanceId -KeyName 'DEVPKEY_Device_DriverInfPath' -ErrorAction SilentlyContinue).Data
    Log "Card: $($d.FriendlyName)  Status: $($d.Status)  Driver: $inf"
    if ($inf -match '^oem\d+\.inf$') { $targets.Add($inf) }
    elseif ($inf) { Log "The card uses an in-box driver ($inf); nothing of ours to remove." Yellow }
} else { Log 'No MediaTek DEV_7925/DEV_0717 card found.' Yellow }

if ($AllMediaTek) {
    Get-WindowsDriver -Online | Where-Object {
        (Leaf $_.OriginalFileName) -imatch '^mtkw(l6ex|ecx)\.inf$' } |
        ForEach-Object { if (-not $targets.Contains($_.Driver)) { $targets.Add($_.Driver) } }
}

foreach ($t in $targets) {
    $orig = try { Leaf (Get-WindowsDriver -Online -Driver $t -ErrorAction Stop | Select-Object -First 1).OriginalFileName } catch { '?' }
    if ($orig -notmatch '^mtk') { Log "Skipping $t ($orig): not a MediaTek package." Yellow; continue }
    Log "Removing $t ($orig) ..." Cyan
    pnputil /delete-driver $t /uninstall /force
}
pnputil /scan-devices | Out-Null
# Plan B leftovers: resume task, state, local signing certificate (public part only).
Unregister-ScheduledTask -TaskName 'MT7925-WiFi-PlanB' -Confirm:$false -ErrorAction SilentlyContinue
$pb = Join-Path $env:ProgramData 'MT7925-WiFi\PlanB'
if (Test-Path $pb) { Remove-Item (Join-Path $pb 'state.txt') -Force -ErrorAction SilentlyContinue }
foreach ($store in 'Root', 'TrustedPublisher') {
    Get-ChildItem "Cert:\LocalMachine\$store" -ErrorAction SilentlyContinue |
        Where-Object { $_.Subject -eq 'CN=MT7925 Wi-Fi local driver signing' } |
        ForEach-Object { Remove-Item $_.PSPath -ErrorAction SilentlyContinue; Log "Removed Plan B certificate from $store." }
}
$opts = (Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control' -Name SystemStartOptions -ErrorAction SilentlyContinue).SystemStartOptions
if ($opts -match 'TESTSIGNING') { Log 'Note: Test Mode is ON. To turn it off: bcdedit /set testsigning off, then restart (suspend BitLocker first if it is on).' Yellow }
Log 'Done. The card will show as an unknown "Network Controller" again until a driver is installed.' Green
