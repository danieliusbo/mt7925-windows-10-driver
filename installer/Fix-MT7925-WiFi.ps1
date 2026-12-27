<#
.SYNOPSIS
    Fixes the common reasons the MT7925 driver runs but no Wi-Fi shows up, and
    writes a report (MT7925-Report-*.txt) next to this script.

.DESCRIPTION
    Tries, in order, only what is needed:
      - WLAN AutoConfig service stopped/disabled      -> set Automatic, start
      - Wi-Fi network adapter disabled                -> enable
      - Wi-Fi radio off (Airplane mode / Wi-Fi toggle) -> turn on
      - card in an error state, or no Wi-Fi adapter   -> restart the card
    Then records everything needed to diagnose it further.

.PARAMETER NoFix
    Only write the report; change nothing.
#>
[CmdletBinding()]
param([switch]$NoFix)

$ErrorActionPreference = 'Continue'
$here = if ($PSScriptRoot) { $PSScriptRoot } else { Split-Path -Parent $MyInvocation.MyCommand.Path }
$report = Join-Path $here ('MT7925-Report-{0:yyyyMMdd-HHmmss}.txt' -f (Get-Date))
$sb = New-Object System.Text.StringBuilder

function Say([string]$m, [string]$c = 'Gray') {
    Write-Host $m -ForegroundColor $c
    [void]$sb.AppendLine($m)
}
function Section([string]$title, [scriptblock]$body) {
    [void]$sb.AppendLine(''); [void]$sb.AppendLine("===== $title =====")
    try { $out = & $body 2>&1 | Out-String -Width 220 } catch { $out = "ERROR: $($_.Exception.Message)" }
    [void]$sb.AppendLine($out.TrimEnd())
}
function Save { [IO.File]::WriteAllText($report, $sb.ToString(), (New-Object Text.UTF8Encoding($true))) }

$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole(
    [Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $isAdmin) { Say 'Run as Administrator (double-click Fix-MT7925-WiFi.bat).' Red; exit 1 }

# ---------------------------------------------------------------------------
function Get-Card {
    Get-PnpDevice -PresentOnly -ErrorAction SilentlyContinue |
        Where-Object { $_.InstanceId -match '^PCI\\VEN_14C3&DEV_(7925|0717)'  } | Select-Object -First 1
}
function P($id, $k) { (Get-PnpDeviceProperty -InstanceId $id -KeyName $k -ErrorAction SilentlyContinue).Data }
function Get-WifiAdapter($card) {
    if (-not $card) { return $null }
    Get-NetAdapter -IncludeHidden -ErrorAction SilentlyContinue |
        Where-Object { $_.PnPDeviceID -eq $card.InstanceId } | Select-Object -First 1
}
function Test-WlanInterface {
    # Labels are translated on non-English Windows, but each interface prints its GUID.
    $o = (netsh wlan show interfaces) -join "`n"
    return $o -match '[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}'
}

# WinRT radio access (Airplane mode / Wi-Fi toggle). Windows PowerShell 5.1 only.
$script:asTask = $null
function Get-WifiRadio {
    try {
        Add-Type -AssemblyName System.Runtime.WindowsRuntime
        if (-not $script:asTask) {
            $script:asTask = [System.WindowsRuntimeSystemExtensions].GetMethods() | Where-Object {
                $_.Name -eq 'AsTask' -and $_.GetParameters().Count -eq 1 -and
                $_.GetParameters()[0].ParameterType.Name -eq 'IAsyncOperation`1' } | Select-Object -First 1
        }
        $null = [Windows.Devices.Radios.Radio,Windows.System.Devices,ContentType=WindowsRuntime]
        $t = $script:asTask.MakeGenericMethod([System.Collections.Generic.IReadOnlyList[Windows.Devices.Radios.Radio]]).Invoke(
                $null, @([Windows.Devices.Radios.Radio]::GetRadiosAsync()))
        $t.Wait(5000) | Out-Null
        return @($t.Result | Where-Object { "$($_.Kind)" -eq 'WiFi' })
    } catch { return @() }
}
function Set-RadioOn($radio) {
    $t = $script:asTask.MakeGenericMethod([Windows.Devices.Radios.RadioAccessStatus]).Invoke(
            $null, @([Windows.Devices.Radios.Radio]::RequestAccessAsync()))
    $t.Wait(5000) | Out-Null
    $t2 = $script:asTask.MakeGenericMethod([Windows.Devices.Radios.RadioAccessStatus]).Invoke(
            $null, @($radio.SetStateAsync([Windows.Devices.Radios.RadioState]::On)))
    $t2.Wait(5000) | Out-Null
    return "$($t2.Result)"
}

# ---------------------------------------------------------------------------
Say 'MT7925 Wi-Fi fix & diagnose' Cyan
$card = Get-Card
if (-not $card) { Say 'No MT7925 card found (PCI\VEN_14C3&DEV_7925).' Red }
else { Say ("Card: {0}  Status: {1}  Problem: {2}" -f $card.FriendlyName, $card.Status, (P $card.InstanceId 'DEVPKEY_Device_ProblemCode')) }

$needRestart = $false
$actions = New-Object System.Collections.Generic.List[string]
if (-not $NoFix -and $card) {
    # 1. WLAN AutoConfig
    try {
        $svc = Get-Service WlanSvc -ErrorAction Stop
        if ($svc.StartType -ne 'Automatic') { Set-Service WlanSvc -StartupType Automatic; $actions.Add('WLAN AutoConfig set to Automatic') }
        if ($svc.Status -ne 'Running') { Start-Service WlanSvc; $actions.Add('WLAN AutoConfig started') }
    } catch { $actions.Add("WLAN AutoConfig: $($_.Exception.Message)") }

    # 2. Card in error state or no network adapter -> restart the card
    $ad = Get-WifiAdapter $card
    if ("$($card.Status)" -ne 'OK' -or -not $ad) {
        $actions.Add('Restarted the card (it ' + $(if ("$($card.Status)" -ne 'OK') { 'had an error' } else { 'had no network adapter' }) + ')')
        $o = pnputil /restart-device "$($card.InstanceId)" 2>&1
        if ($LASTEXITCODE -ne 0) {
            Disable-PnpDevice -InstanceId $card.InstanceId -Confirm:$false -ErrorAction SilentlyContinue
            Start-Sleep -Seconds 3
            Enable-PnpDevice -InstanceId $card.InstanceId -Confirm:$false -ErrorAction SilentlyContinue
        }
        Start-Sleep -Seconds 8
        $card = Get-Card; $ad = Get-WifiAdapter $card
    }

    # 3. Adapter disabled
    if ($ad -and "$($ad.AdminStatus)" -eq 'Down' -and "$($ad.Status)" -eq 'Disabled') {
        Enable-NetAdapter -Name $ad.Name -Confirm:$false -ErrorAction SilentlyContinue
        $actions.Add("Enabled network adapter '$($ad.Name)'")
        Start-Sleep -Seconds 4
    }

    # 4. Radio off
    foreach ($r in (Get-WifiRadio)) {
        if ("$($r.State)" -ne 'On') {
            $res = try { Set-RadioOn $r } catch { $_.Exception.Message }
            $actions.Add("Wi-Fi radio '$($r.Name)' was $($r.State); turn on -> $res")
        }
    }
    Start-Sleep -Seconds 3
}

$card = Get-Card
$ad = Get-WifiAdapter $card
$wlan = Test-WlanInterface
Say ''
if ($actions.Count) { Say 'Fixes applied:' Cyan; $actions | ForEach-Object { Say "  - $_" } }
elseif (-not $NoFix) { Say 'Nothing obvious to fix.' }

if ($wlan) {
    Say 'RESULT: Windows now sees a Wi-Fi interface. Opening the network list...' Green
    try { Start-Process 'ms-availablenetworks:' } catch { }
} elseif ($ad) {
    Say ("RESULT: the Wi-Fi adapter exists ('{0}', status {1}) but WLAN AutoConfig does not use it yet." -f $ad.Name, $ad.Status) Yellow
    Say 'RESTART Windows now. If there is still no Wi-Fi after that, send the report file.' Yellow
    $needRestart = $true
} else {
    Say 'RESULT: the driver is on the card but Windows has not created a Wi-Fi adapter.' Yellow
    Say 'RESTART Windows now. If there is still no Wi-Fi after that, run this tool again and send the report file.' Yellow
    $needRestart = $true
}

# ---------------------------------------------------------------------------
# Report
# ---------------------------------------------------------------------------
Say ''
Say 'Writing report ...'
[void]$sb.AppendLine(''); [void]$sb.AppendLine("Report time: $(Get-Date -Format s)")

Section 'Windows' {
    $cv = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion'
    "{0} {1} build {2}.{3} {4}" -f $cv.ProductName, $cv.DisplayVersion, $cv.CurrentBuildNumber, $cv.UBR, $env:PROCESSOR_ARCHITECTURE
    'Boot options: ' + (Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control').SystemStartOptions
    try { 'Secure Boot: ' + (Confirm-SecureBootUEFI) } catch { 'Secure Boot: unknown' }
}
Section 'MT7925 card (PnP)' {
    if (-not $card) { 'not found'; return }
    $id = $card.InstanceId
    [pscustomobject][ordered]@{
        InstanceId       = $id
        Name             = $card.FriendlyName
        Status           = "$($card.Status)"
        ProblemCode      = P $id 'DEVPKEY_Device_ProblemCode'
        ProblemStatus    = P $id 'DEVPKEY_Device_ProblemStatus'
        Class            = P $id 'DEVPKEY_Device_Class'
        ClassGuid        = P $id 'DEVPKEY_Device_ClassGuid'
        Service          = P $id 'DEVPKEY_Device_Service'
        DriverInf        = P $id 'DEVPKEY_Device_DriverInfPath'
        DriverInfSection = P $id 'DEVPKEY_Device_DriverInfSection'
        MatchingId       = P $id 'DEVPKEY_Device_MatchingDeviceId'
        DriverVersion    = P $id 'DEVPKEY_Device_DriverVersion'
        DriverKey        = P $id 'DEVPKEY_Device_Driver'
        UpperFilters     = (P $id 'DEVPKEY_Device_UpperFilters') -join ', '
        LowerFilters     = (P $id 'DEVPKEY_Device_LowerFilters') -join ', '
        HardwareIds      = (P $id 'DEVPKEY_Device_HardwareIds') -join ', '
    } | Format-List
}
Section 'Driver registry key' {
    if (-not $card) { return }
    $k = P $card.InstanceId 'DEVPKEY_Device_Driver'
    if (-not $k) { 'no driver key'; return }
    $p = Get-ItemProperty "HKLM:\SYSTEM\CurrentControlSet\Control\Class\$k"
    $names = 'DriverDesc', 'ProviderName', 'DriverVersion', 'InfPath', 'InfSection', 'MatchingDeviceId', 'NetCfgInstanceId',
             '*IfType', '*MediaType', '*PhysicalMediaType', 'Characteristics', 'PnPCapabilities', 'NdiServiceName'
    foreach ($n in $names) { '{0,-20} {1}' -f $n, $p.$n }
    $ndi = Get-ItemProperty "HKLM:\SYSTEM\CurrentControlSet\Control\Class\$k\Ndi" -ErrorAction SilentlyContinue
    '{0,-20} {1}' -f 'Ndi\Service', $ndi.Service
    $ihv = Get-ItemProperty "HKLM:\SYSTEM\CurrentControlSet\Control\Class\$k\Ndi\IHVExtensions" -ErrorAction SilentlyContinue
    '{0,-20} {1}' -f 'IHV ExtensibilityDLL', $ihv.ExtensibilityDLL
}
Section 'Driver service' {
    if (-not $card) { return }
    $s = P $card.InstanceId 'DEVPKEY_Device_Service'
    if ($s) { sc.exe query $s; sc.exe qc $s }
    foreach ($f in 'mtkwl6ex.sys', 'vwifibus.sys') {
        $path = Join-Path $env:SystemRoot "System32\drivers\$f"
        if (Test-Path $path) { "{0} {1}" -f $f, (Get-Item $path).VersionInfo.FileVersion } else { "$f MISSING" }
    }
    $dll = Join-Path $env:SystemRoot 'System32\mtkihvx2.dll'
    "mtkihvx2.dll " + $(if (Test-Path $dll) { 'present' } else { 'MISSING' })
}
Section 'Network adapters (incl. hidden)' {
    Get-NetAdapter -IncludeHidden | Sort-Object Name |
        Format-Table Name, InterfaceDescription, Status, AdminStatus, MediaType, PhysicalMediaType, PnPDeviceID -AutoSize
}
Section 'netsh wlan show drivers' { netsh wlan show drivers }
Section 'netsh wlan show interfaces' { netsh wlan show interfaces }
Section 'netsh wlan show settings' { netsh wlan show settings }
Section 'Radios' { Get-WifiRadio | ForEach-Object { "{0} kind={1} state={2}" -f $_.Name, $_.Kind, $_.State } }
Section 'Services' { Get-Service WlanSvc, Wcmsvc, NlaSvc, netprofm, Dhcp -ErrorAction SilentlyContinue | Format-Table Name, Status, StartType -AutoSize }
Section 'System event log (last 3 hours: driver, PnP, NDIS, WLAN)' {
    Get-WinEvent -FilterHashtable @{ LogName = 'System'; StartTime = (Get-Date).AddHours(-3) } -ErrorAction SilentlyContinue |
        Where-Object { $_.ProviderName -match 'mtk|MediaTek|NDIS|Kernel-PnP|WLAN|Netwtw|vwifi|Service Control Manager|UserPnp|DeviceSetupManager' -or
                       $_.Message -match 'mtkwl6ex|MT7925|VEN_14C3' } |
        Select-Object -First 80 | Format-Table TimeCreated, Id, LevelDisplayName, ProviderName, Message -Wrap
}
Section 'WLAN-AutoConfig log (last 40)' {
    Get-WinEvent -LogName 'Microsoft-Windows-WLAN-AutoConfig/Operational' -MaxEvents 40 -ErrorAction SilentlyContinue |
        Format-Table TimeCreated, Id, LevelDisplayName, Message -Wrap
}
Section 'setupapi.dev.log (MT7925 entries)' {
    $log = Join-Path $env:SystemRoot 'INF\setupapi.dev.log'
    if (-not (Test-Path $log)) { 'not found'; return }
    $lines = Get-Content $log -Tail 6000
    $hit = -1
    for ($i = $lines.Count - 1; $i -ge 0; $i--) { if ($lines[$i] -match 'VEN_14C3&DEV_7925' -and $lines[$i] -match '>>>') { $hit = $i; break } }
    if ($hit -lt 0) { 'no recent section for the card'; return }
    $lines[$hit..([Math]::Min($lines.Count - 1, $hit + 250))]
}
Section 'Installer logs' {
    $dirs = @($here, (Join-Path $env:ProgramData 'MT7925-WiFi')) | Where-Object { Test-Path -LiteralPath $_ }
    Get-ChildItem -LiteralPath $dirs -Filter '*.log' | Sort-Object LastWriteTime | ForEach-Object {
        "--- $($_.Name)"; Get-Content $_.FullName
    }
}
Save
Say "Report saved: $report" Green
Say 'To get help: copy this report file to a USB stick (or take photos of it) and send it.'
if ($needRestart -and -not $NoFix) {
    $k = Read-Host 'Type R and press Enter to restart Windows now (anything else = later)'
    if ($k -match '^\s*[Rr]') { Restart-Computer -Force }
}
