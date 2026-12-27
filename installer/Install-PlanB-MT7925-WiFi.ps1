<#
.SYNOPSIS
    Plan B for the MT7925 on Windows 10: adds this card's ID to MediaTek's
    Windows 10 driver, signs the edited package locally and installs it.
    Runs by itself across two restarts.

.DESCRIPTION
    Use this only if Install-MT7925-WiFi.bat could not attach the unmodified
    driver. Editing the INF breaks Microsoft's catalog signature, so the
    package is re-signed with a certificate made on this PC, and Windows must
    be in Test Mode while it is installed:

      Run 1  (now)          suspend BitLocker for 3 restarts, Test Mode ON,
                            schedule itself to continue after sign-in, restart
      Run 2  (after sign-in) build + sign + install the driver, Test Mode OFF,
                            restart
      Run 3  (after sign-in) check Wi-Fi works without Test Mode, clean up.
                            If the driver only works in Test Mode, Test Mode is
                            switched back on (one more restart) and you are told.

    The driver file itself (mtkwl6ex.sys) is not changed and keeps its own
    Microsoft signature; only the INF (the list of supported cards) and the
    catalog change. Secure Boot must be off (it already is on this PC).
#>
[CmdletBinding()]
param([switch]$Resume)

$ErrorActionPreference = 'Stop'
$here     = if ($PSScriptRoot) { $PSScriptRoot } else { Split-Path -Parent $MyInvocation.MyCommand.Path }
$base     = Join-Path $env:ProgramData 'MT7925-WiFi\PlanB'
$kit      = Join-Path $base 'kit'
$pkg      = Join-Path $base 'package'
$stateFile = Join-Path $base 'state.txt'
$bcdPending = Join-Path $base 'testmode-change-pending'
$taskName = 'MT7925-WiFi-PlanB'
$certSubject = 'CN=MT7925 Wi-Fi local driver signing'
New-Item -ItemType Directory -Force -Path $base | Out-Null
# Plan B later runs files from here as administrator and signs whatever driver
# package it finds, so standard users must not be able to add or change files.
# ProgramData lets any user create files by default: replace the inherited ACL
# with Administrators + SYSTEM only (SIDs, so it works on any Windows language).
$aclRoot = Split-Path $base
$o = icacls $aclRoot /inheritance:r /grant:r '*S-1-5-32-544:(OI)(CI)F' '*S-1-5-18:(OI)(CI)F' /T /C /Q 2>&1
if ($LASTEXITCODE -ne 0) { Write-Host "Could not restrict access to ${aclRoot}: $o" -ForegroundColor Red; exit 1 }
$logFile = Join-Path (Split-Path $base) ('PlanB-{0:yyyyMMdd-HHmmss}.log' -f (Get-Date))

function Log([string]$m, [string]$level = 'info') {
    $c = @{ info = 'Gray'; good = 'Green'; warn = 'Yellow'; error = 'Red'; step = 'Cyan' }[$level]
    $line = '[{0:HH:mm:ss}] {1}' -f (Get-Date), $m
    Write-Host $line -ForegroundColor $c
    try { Add-Content -LiteralPath $logFile -Value $line -Encoding UTF8 } catch { }
}
function Get-State {
    $s = if (Test-Path $stateFile) { (Get-Content $stateFile -Raw).Trim() } else { 'start' }
    if ($s -eq 'done') { 'start' } else { $s }
}
function Set-State([string]$s) { Set-Content -Path $stateFile -Value $s; Log "State -> $s" }
# Largest real .cab in kit\driver (skips macOS '._' metadata files).
function Get-DriverCab {
    Get-ChildItem (Join-Path $kit 'driver') -Filter *.cab -File -ErrorAction SilentlyContinue |
        Where-Object { $_.Name -notlike '._*' } | Sort-Object Length -Descending | Select-Object -First 1
}
function Leaf([string]$p) { if ($p) { ($p -split '[\\/]')[-1] } }
function Test-TestModeActive {
    $o = (Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control' -Name SystemStartOptions -ErrorAction SilentlyContinue).SystemStartOptions
    [bool]($o -match '(^|\s)TESTSIGNING(\s|$)')
}
function Set-TestMode([bool]$on) {
    $v = if ($on) { 'on' } else { 'off' }
    $o = bcdedit /set testsigning $v 2>&1
    if ($LASTEXITCODE -ne 0) { throw "bcdedit /set testsigning $v failed: $o" }
    Set-Content -Path $bcdPending -Value $v
    Log "Test Mode set to $v (takes effect after restart)."
}
function Get-Card {
    $d = Get-PnpDevice -PresentOnly -ErrorAction SilentlyContinue |
         Where-Object { $_.InstanceId -match '^PCI\\VEN_14C3&DEV_(7925|0717)'  } | Select-Object -First 1
    if (-not $d) { return $null }
    $p = { param($k) (Get-PnpDeviceProperty -InstanceId $d.InstanceId -KeyName $k -ErrorAction SilentlyContinue).Data }
    [pscustomobject]@{
        InstanceId = $d.InstanceId; Name = $d.FriendlyName; Status = "$($d.Status)"
        Problem = & $p 'DEVPKEY_Device_ProblemCode'; HardwareIds = @(& $p 'DEVPKEY_Device_HardwareIds')
        CompatIds = @(& $p 'DEVPKEY_Device_CompatibleIds'); DriverInf = & $p 'DEVPKEY_Device_DriverInfPath'
        Service = & $p 'DEVPKEY_Device_Service'
    }
}
function Test-Wlan {
    ((netsh wlan show interfaces) -join "`n") -match '[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}'
}
function Wait-Wifi([int]$seconds = 40) {
    for ($i = 0; $i -lt $seconds / 2; $i++) {
        $c = Get-Card
        if ($c -and $c.Status -eq 'OK' -and $c.Service -and (Test-Wlan)) { return $true }
        Start-Sleep -Seconds 2
    }
    return $false
}
# Slow sign-in: if the card itself reports no error, keep waiting instead of
# concluding that the driver needs Test Mode.
function Wait-Wifi-IfCardHealthy([int]$seconds) {
    $c = Get-Card
    if (-not $c -or $c.Status -ne 'OK' -or -not $c.Service) { return $false }
    Log 'The card has no error yet Wi-Fi is not up; waiting a little longer ...'
    return (Wait-Wifi $seconds)
}
function Register-Resume {
    $ps1 = Join-Path $kit 'Install-PlanB-MT7925-WiFi.ps1'
    $user = "$env:USERDOMAIN\$env:USERNAME"
    $act = New-ScheduledTaskAction -Execute "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe" `
           -Argument "-NoProfile -ExecutionPolicy Bypass -File `"$ps1`" -Resume"
    $trg = New-ScheduledTaskTrigger -AtLogOn -User $user
    $pri = New-ScheduledTaskPrincipal -UserId $user -LogonType Interactive -RunLevel Highest
    Register-ScheduledTask -TaskName $taskName -Action $act -Trigger $trg -Principal $pri -Force | Out-Null
    Log "Will continue automatically after you sign in again (task '$taskName')."
}
function Unregister-Resume { Unregister-ScheduledTask -TaskName $taskName -Confirm:$false -ErrorAction SilentlyContinue }
function Restart-Now([string]$why) {
    Log $why 'step'
    Write-Host ''
    Read-Host 'Save your work, then press Enter to restart now' | Out-Null
    Restart-Computer -Force
    exit 0
}
$blFlag = Join-Path $base 'bitlocker-suspended-by-planb'
# Only call this when no boot-configuration change is waiting for the next
# restart; otherwise BitLocker would ask for the recovery key at that restart.
# (If it is never called, BitLocker resumes by itself after 3 restarts.)
function Resume-BitLockerIfSuspended {
    if (-not (Test-Path $blFlag)) { return }
    Remove-Item $blFlag -Force -ErrorAction SilentlyContinue
    try {
        $v = Get-CimInstance -Namespace 'root\cimv2\Security\MicrosoftVolumeEncryption' -ClassName Win32_EncryptableVolume -ErrorAction Stop |
             Where-Object { $_.DriveLetter -eq $env:SystemDrive } | Select-Object -First 1
        if ($v -and $v.ConversionStatus -ne 0 -and $v.ProtectionStatus -eq 0) {
            manage-bde -protectors -enable $env:SystemDrive | Out-Null
            Log 'BitLocker protection resumed.'
        }
    } catch { }
}
function Finish([string]$m, [string]$level, [int]$code, [switch]$BootChangePending) {
    Unregister-Resume
    if (-not $BootChangePending -and -not (Test-Path $bcdPending)) { Resume-BitLockerIfSuspended }
    Log $m $level
    Log "Log file: $logFile"
    Read-Host 'Press Enter to close' | Out-Null
    exit $code
}

# Failure while in Test Mode: switch it off again and stop.
function Stop-Install([string]$m) {
    try { Set-TestMode $false } catch { Log $_.Exception.Message 'error' }
    Set-State 'start'
    Finish "$m Nothing was installed; Test Mode is switched off at the next restart. Please send the log file." 'error' 1 -BootChangePending
}

# ---------------------------------------------------------------------------
$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole(
    [Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $isAdmin) { Log 'Run as Administrator (double-click Install-PlanB-MT7925-WiFi.bat).' 'error'; exit 1 }
# A Test Mode change counts as done once Windows has restarted with it.
if (Test-Path $bcdPending) {
    $want = (Get-Content $bcdPending -Raw).Trim()
    if (($want -eq 'on') -eq (Test-TestModeActive)) { Remove-Item $bcdPending -Force }
}
$state = Get-State
Log "MT7925 Plan B - stage '$state'" 'step'

$card = Get-Card
if (-not $card) { Finish 'No MT7925 card found (PCI\VEN_14C3&DEV_7925).' 'error' 1 }
Log "Card: $($card.Name)  Status: $($card.Status)  Driver: $($card.DriverInf)  Service: $($card.Service)"

switch ($state) {
# ===========================================================================
'start' {
    if ([Environment]::OSVersion.Version.Build -ge 22000) { Finish 'This PC runs Windows 11: use ASUS''s own driver.' 'error' 1 }
    if ($card.Status -eq 'OK' -and $card.Service -and (Test-Wlan)) { Finish 'Wi-Fi already works. Nothing to do.' 'good' 0 }

    $sb = $false; try { $sb = [bool](Confirm-SecureBootUEFI) } catch { }
    if ($sb) {
        Finish ('Secure Boot is ON, so Test Mode cannot be used. In the BIOS (press Del at start-up, then F7): ' +
                'Boot > Secure Boot > OS Type = "Other OS". Save, start Windows, run Plan B again.') 'warn' 2
    }

    # Work from a copy on C: - the USB stick may be gone after the restart.
    if (-not $here.StartsWith($kit, [StringComparison]::OrdinalIgnoreCase)) {
        if (Test-Path $kit) { Remove-Item $kit -Recurse -Force }
        New-Item -ItemType Directory -Force -Path $kit | Out-Null
        Get-ChildItem -LiteralPath $here | Where-Object { $_.Name -notlike '._*' -and $_.Name -ne '.DS_Store' -and ($_.Name -notmatch '\.(log|txt)$' -or $_.Name -eq 'README.txt') } |
            Copy-Item -Destination $kit -Recurse -Force
        Log "Copied the kit to $kit"
    }
    if (-not (Get-DriverCab)) {
        Finish 'The driver .cab is missing from the "driver" folder.' 'error' 1
    }

    # BitLocker: changing Test Mode alters the boot configuration, which makes
    # BitLocker ask for the recovery key unless it is suspended first.
    try {
        $v = Get-CimInstance -Namespace 'root\cimv2\Security\MicrosoftVolumeEncryption' -ClassName Win32_EncryptableVolume -ErrorAction Stop |
             Where-Object { $_.DriveLetter -eq $env:SystemDrive } | Select-Object -First 1
    } catch { $v = $null }
    if ($v -and $v.ProtectionStatus -eq 1) {
        Log 'BitLocker is on: suspending it for the next 3 restarts (it turns itself back on afterwards).' 'warn'
        $o = manage-bde -protectors -disable $env:SystemDrive -RebootCount 3 2>&1
        if ($LASTEXITCODE -ne 0) {
            Finish ("Could not suspend BitLocker ($o). Stopping, so Windows does not ask for the recovery key. " +
                    'Get the key first: https://account.microsoft.com/devices/recoverykey') 'error' 1
        }
        Set-Content -Path $blFlag -Value (Get-Date -Format s)
        Log 'BitLocker suspended.' 'good'
    } else { Log 'BitLocker protection is not active on the Windows drive.' }

    Set-TestMode $true
    Register-Resume
    Set-State 'install'
    Restart-Now 'Step 1 of 3 done. Windows must restart into Test Mode; Plan B continues by itself after you sign in.'
}
# ===========================================================================
'install' {
    if (-not (Test-TestModeActive)) {
        Set-TestMode $false
        Set-State 'start'
        Finish ('Test Mode did not turn on (is Secure Boot back on?). Nothing was installed. ' +
                'Turn Secure Boot off in the BIOS and run Plan B again.') 'error' 2 -BootChangePending
    }
    Log 'Test Mode is active.' 'good'
    try {

    # --- unpack the original package ---------------------------------------
    if (Test-Path $pkg) { Remove-Item $pkg -Recurse -Force }
    New-Item -ItemType Directory -Force -Path $pkg | Out-Null
    $cab = Get-DriverCab
    & "$env:SystemRoot\System32\expand.exe" $cab.FullName -F:* $pkg | Out-Null
    $inf = Get-ChildItem $pkg -Recurse -Filter mtkwl6ex.inf | Select-Object -First 1
    if (-not $inf) { Stop-Install 'mtkwl6ex.inf not found in the driver .cab.' }
    $dir = $inf.DirectoryName
    Log "Unpacked $($cab.Name) to $dir"

    # Only ever patch MediaTek's genuine package: Microsoft-signed catalog, and
    # MediaTek/Microsoft signatures embedded in the driver binaries.
    $origCat = Get-AuthenticodeSignature -LiteralPath (Join-Path $dir 'mtkwl6ex.cat')
    if ($origCat.Status -ne 'Valid' -or "$($origCat.SignerCertificate.Subject)" -notmatch 'CN=Microsoft Windows Hardware Compatibility Publisher') {
        Stop-Install "The driver package is not Microsoft-signed ($($origCat.Status), $($origCat.SignerCertificate.Subject))."
    }
    foreach ($bin in @(Get-ChildItem $dir -File | Where-Object { $_.Extension -in '.sys', '.dll' })) {
        $bs = Get-AuthenticodeSignature -LiteralPath $bin.FullName
        if ($bs.Status -ne 'Valid' -or "$($bs.SignerCertificate.Subject)" -notmatch 'MediaTek|Microsoft') {
            Stop-Install "$($bin.Name) has no valid MediaTek/Microsoft signature ($($bs.Status))."
        }
        Log "  $($bin.Name): signed by $($bs.SignerCertificate.Subject)"
    }
    Log 'Original package signatures verified.' 'good'

    # --- add this card's IDs to the INF ------------------------------------
    Add-Type -Path (Join-Path $kit 'engine\MT7925Core.cs') -IgnoreWarnings
    $build = [Environment]::OSVersion.Version.Build
    $text = [IO.File]::ReadAllText($inf.FullName)
    $parsed = [MT7925Fix.Inf]::Parse($text, $inf.FullName, $build)
    $plan = [MT7925Fix.Planner]::Choose($parsed, [string[]]$card.HardwareIds, [string[]]$card.CompatIds)
    if ($plan.Mode -eq 'None') { Stop-Install "This driver has no MT7925 entry: $($plan.Reason)" }
    $ids = @($card.HardwareIds | Where-Object { $_ -match 'SUBSYS_[0-9A-Fa-f]{8}' })   # with and without &REV_xx
    $added = 0
    $newText = [MT7925Fix.InfPatch]::AddIds($text, $plan.Model.HardwareId, [string[]]$ids, [ref]$added)
    Log ("Profile {0} (copied from {1}); added {2} line(s): {3}" -f $plan.Model.InstallSection, $plan.Model.HardwareId, $added, ($ids -join ', '))
    if ($plan.Mode -ne 'Exact' -and $added -eq 0) { Stop-Install 'Could not add the card to the INF.' }
    [IO.File]::WriteAllText($inf.FullName, $newText, (New-Object Text.UnicodeEncoding($false, $true)))

    # --- new catalog, signed with a one-time local certificate -------------
    $cat = Join-Path $dir 'mtkwl6ex.cat'
    if (Test-Path $cat) { Remove-Item $cat -Force }
    $tmpCat = Join-Path $base 'mtkwl6ex.cat'
    if (Test-Path $tmpCat) { Remove-Item $tmpCat -Force }
    New-FileCatalog -Path $dir -CatalogFilePath $tmpCat -CatalogVersion 2 | Out-Null
    Move-Item $tmpCat $cat -Force

    Get-ChildItem Cert:\LocalMachine\My | Where-Object { $_.Subject -eq $certSubject } |
        ForEach-Object { Remove-Item "Cert:\LocalMachine\My\$($_.Thumbprint)" -DeleteKey -ErrorAction SilentlyContinue }
    $cert = New-SelfSignedCertificate -Subject $certSubject -Type CodeSigningCert -CertStoreLocation 'Cert:\LocalMachine\My' `
            -HashAlgorithm SHA256 -KeyExportPolicy NonExportable -NotAfter (Get-Date).AddYears(10)
    foreach ($storeName in 'Root', 'TrustedPublisher') {
        $st = New-Object Security.Cryptography.X509Certificates.X509Store($storeName, 'LocalMachine')
        $st.Open('ReadWrite'); $st.Add($cert); $st.Close()
    }
    $sig = Set-AuthenticodeSignature -FilePath $cat -Certificate $cert -HashAlgorithm SHA256
    # The private key is only needed for this one signature.
    Remove-Item "Cert:\LocalMachine\My\$($cert.Thumbprint)" -DeleteKey -ErrorAction SilentlyContinue
    if ($sig.Status -ne 'Valid') { Stop-Install "Signing the catalog failed ($($sig.Status))." }
    Log 'Catalog rebuilt and signed (signing key deleted afterwards).' 'good'

    # --- remove the unmodified copy staged by the first installer, install --
    try {
        Get-WindowsDriver -Online -ErrorAction Stop | Where-Object { (Leaf $_.OriginalFileName) -ieq 'mtkwl6ex.inf' } |
            ForEach-Object { Log "Removing staged $($_.Driver) ($($_.Version))"; pnputil /delete-driver $_.Driver /force | Out-Null }
    } catch { }
    $o = pnputil /add-driver $inf.FullName /install 2>&1
    Log "pnputil /add-driver -> exit $LASTEXITCODE"
    $o | Where-Object { "$_".Trim() } | ForEach-Object { Log "  $_" }
    pnputil /scan-devices | Out-Null

    if (-not (Wait-Wifi 40)) {
        $c = Get-Card
        Log ("Card after install: Status {0}  Problem {1}  Driver {2}  Service {3}" -f $c.Status, $c.Problem, $c.DriverInf, $c.Service) 'error'
        Set-TestMode $false
        Set-State 'start'
        Finish 'The driver did not start on this card. Test Mode is switched off at the next restart. Please send the log file.' 'error' 3 -BootChangePending
    }
    } catch { Stop-Install "Unexpected error: $($_.Exception.Message)" }
    Log 'Wi-Fi works (in Test Mode).' 'good'
    try {
        $k = "HKLM:\SYSTEM\CurrentControlSet\Control\Class\" + (Get-PnpDeviceProperty -InstanceId $card.InstanceId -KeyName 'DEVPKEY_Device_Driver').Data
        Set-ItemProperty -Path $k -Name PnPCapabilities -Value 24 -Type DWord
        Log 'Power-saving shutdown for the card disabled.'
    } catch { }

    Set-TestMode $false
    Set-State 'verify'
    Restart-Now 'Step 2 of 3 done. Restarting to leave Test Mode; Plan B checks Wi-Fi by itself after you sign in.'
}
# ===========================================================================
'verify' {
    if ((Wait-Wifi 60) -or (Wait-Wifi-IfCardHealthy 120)) {
        Set-State 'done'
        try { Start-Process 'ms-availablenetworks:' } catch { }
        Finish 'DONE - Wi-Fi works with Test Mode off. Pick your network from the list.' 'good' 0
    }
    $c = Get-Card
    Log ("Without Test Mode the card shows: Status {0}  Problem {1}" -f $c.Status, $c.Problem) 'warn'
    Set-TestMode $true
    Set-State 'keep-testmode'
    Restart-Now 'This PC needs Test Mode for the driver. Switching it back on; one more restart.'
}
# ===========================================================================
'keep-testmode' {
    if (Wait-Wifi 60) {
        Set-State 'done'
        try { Start-Process 'ms-availablenetworks:' } catch { }
        Finish ('DONE - Wi-Fi works, but only while Test Mode is on (a "Test Mode" note stays in the corner of the ' +
                'screen). Do not turn Test Mode off, or Wi-Fi stops.') 'warn' 0
    }
    Set-TestMode $false
    Set-State 'start'
    Finish 'The driver does not work on this card even in Test Mode. Test Mode is switched off at the next restart. Please send the log file.' 'error' 3 -BootChangePending
}
default { Set-State 'start'; Finish "Unknown state '$state' - reset. Run Plan B again." 'warn' 1 }
}
