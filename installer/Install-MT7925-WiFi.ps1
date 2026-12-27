<#
.SYNOPSIS
    Installs MediaTek's signed Windows 10 driver on an MT7925 Wi-Fi card
    (e.g. ASUS TUF GAMING B850-PLUS WIFI) without editing or re-signing it.

.DESCRIPTION
    ASUS's MT7925 driver (mtkwecx) is Windows 11 only: it is built on WiFiCx
    and KMDF 1.33, neither of which exists on Windows 10. MediaTek's Windows 10
    driver (mtkwl6ex, from Microsoft Update Catalog / Windows Update) runs on
    Windows 10 but may not list this board's PCI subsystem ID.

    This script:
      1. finds the MT7925 card and the mtkwl6ex package (a .cab, .zip or folder
         in .\driver, or one already in the Windows driver store);
      2. checks the package's Microsoft signature (it is never modified);
      3. installs it normally if its INF lists the card, otherwise binds it to
         the card the way Device Manager's "Have Disk" does;
      4. turns off Wi-Fi power-saving shutdown, starts WLAN AutoConfig and
         reports the result.

    No test signing, no Secure Boot change, no BitLocker risk.

.PARAMETER DriverSource
    Folder, .cab or .zip holding the Windows 10 driver. Default: .\driver

.PARAMETER DryRun
    Detect and plan only; change nothing.

.PARAMETER KeepPowerSaving
    Leave "Allow the computer to turn off this device to save power" as is.
#>
[CmdletBinding()]
param(
    [string]$DriverSource,
    [switch]$DryRun,
    [switch]$KeepPowerSaving
)

$ErrorActionPreference = 'Stop'
$here = if ($PSScriptRoot) { $PSScriptRoot } else { Split-Path -Parent $MyInvocation.MyCommand.Path }
if (-not $DriverSource) { $DriverSource = Join-Path $here 'driver' }
$work = Join-Path $env:TEMP 'MT7925-Win10-WiFi'
$logFile = Join-Path $here ('Install-MT7925-{0:yyyyMMdd-HHmmss}.log' -f (Get-Date))
$logDir2 = Join-Path $env:ProgramData 'MT7925-WiFi'
$logFile2 = Join-Path $logDir2 (Split-Path -Leaf $logFile)
try { New-Item -ItemType Directory -Force -Path $logDir2 | Out-Null } catch { }

function Log([string]$m, [string]$level = 'info') {
    $c = @{ info = 'Gray'; good = 'Green'; warn = 'Yellow'; error = 'Red'; step = 'Cyan' }[$level]
    $line = '[{0:HH:mm:ss}] {1}' -f (Get-Date), $m
    Write-Host $line -ForegroundColor $c
    try { Add-Content -LiteralPath $logFile -Value $line -Encoding UTF8 } catch { }
    try { Add-Content -LiteralPath $logFile2 -Value $line -Encoding UTF8 } catch { }
}
function Leaf([string]$p) { if ($p) { ($p -split '[\\/]')[-1] } }
function Fail([string]$m, [int]$code = 1) { Log $m 'error'; Log "Log file: $logFile"; exit $code }

# ---------------------------------------------------------------------------
# 0. Pre-flight
# ---------------------------------------------------------------------------
Log 'MT7925 Wi-Fi installer for Windows 10' 'step'
if (-not [Environment]::Is64BitProcess) { Fail 'Run this from 64-bit PowerShell (use Install-MT7925-WiFi.bat).' }
$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole(
    [Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $isAdmin -and -not $DryRun) { Fail 'Run as Administrator (double-click Install-MT7925-WiFi.bat).' }

$build = [Environment]::OSVersion.Version.Build
$cv = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion' -ErrorAction SilentlyContinue
Log ("Windows: {0} {1} (build {2}.{3})" -f $cv.ProductName, $cv.DisplayVersion, $build, $cv.UBR)
if ($build -ge 22000) {
    Fail ('This PC runs Windows 11. Use ASUS''s own driver instead: run Install.bat from ' +
          'DRV_WiFi_MTK_MT7925_..._W11_64_....zip.') 0
}
if ($build -lt 16299) { Fail 'Windows 10 version 1709 (build 16299) or newer is required. Update Windows first.' }

try {
    Add-Type -Path (Join-Path $here 'engine\MT7925Core.cs') -IgnoreWarnings
} catch {
    Fail "Could not compile engine\MT7925Core.cs: $($_.Exception.Message)"
}
$selfCheck = [MT7925Fix.Binder]::SelfCheck()
if ($selfCheck) { Fail "Internal check failed: $selfCheck" }

# ---------------------------------------------------------------------------
# 1. Find the card
# ---------------------------------------------------------------------------
function Get-Prop($id, $key) {
    (Get-PnpDeviceProperty -InstanceId $id -KeyName $key -ErrorAction SilentlyContinue).Data
}
function Get-Mt7925 {
    $d = Get-PnpDevice -PresentOnly -ErrorAction SilentlyContinue |
         Where-Object { $_.InstanceId -match '^PCI\\VEN_14C3&DEV_(7925|0717)'  } | Select-Object -First 1
    if (-not $d) { return $null }
    [pscustomobject]@{
        InstanceId  = $d.InstanceId
        Name        = $d.FriendlyName
        Status      = "$($d.Status)"
        Problem     = Get-Prop $d.InstanceId 'DEVPKEY_Device_ProblemCode'
        HardwareIds = @(Get-Prop $d.InstanceId 'DEVPKEY_Device_HardwareIds')
        CompatIds   = @(Get-Prop $d.InstanceId 'DEVPKEY_Device_CompatibleIds')
        DriverInf   = Get-Prop $d.InstanceId 'DEVPKEY_Device_DriverInfPath'
        DriverKey   = Get-Prop $d.InstanceId 'DEVPKEY_Device_Driver'
        DriverVer   = Get-Prop $d.InstanceId 'DEVPKEY_Device_DriverVersion'
        Service     = Get-Prop $d.InstanceId 'DEVPKEY_Device_Service'
    }
}
function Get-OriginalInfName($publishedInf) {
    if (-not $publishedInf) { return $null }
    try {
        $w = Get-WindowsDriver -Online -Driver $publishedInf -ErrorAction Stop | Select-Object -First 1
        return Leaf $w.OriginalFileName
    } catch { return $null }
}

Log 'Looking for the MediaTek MT7925 card ...' 'step'
$dev = Get-Mt7925
if (-not $dev) {
    Fail ('No MediaTek MT7925 card (PCI\VEN_14C3&DEV_7925) found. If this board has the Realtek ' +
          'RTL8922AE card instead, use ASUS''s Realtek Windows 10 driver. Also check the card is ' +
          'enabled in BIOS (Advanced > Onboard Devices).')
}
Log "Card: $($dev.Name)"
Log "Instance: $($dev.InstanceId)"
Log ("Status: {0}  Problem code: {1}  Current driver: {2} {3}" -f $dev.Status, $dev.Problem, $dev.DriverInf, $dev.DriverVer)
$subsys = [MT7925Fix.Planner]::SubsysOf([string[]]$dev.HardwareIds)
Log "Subsystem: SUBSYS_$subsys"

$currentOriginal = Get-OriginalInfName $dev.DriverInf
if ($dev.Status -eq 'OK' -and $currentOriginal -and $currentOriginal -notmatch '^mtkwecx\.inf$') {
    Log "The card already works with $currentOriginal ($($dev.DriverInf)). Nothing to do." 'good'
    Log 'To start over, run Uninstall-MT7925-WiFi.bat first.'
    exit 0
}

# ---------------------------------------------------------------------------
# 2. Find the Windows 10 driver package
# ---------------------------------------------------------------------------
Log 'Looking for the Windows 10 MediaTek driver package ...' 'step'
$searchRoots = New-Object System.Collections.Generic.List[string]

if (Test-Path -LiteralPath $DriverSource) {
    $item = Get-Item -LiteralPath $DriverSource
    $archives = if ($item.PSIsContainer) {
        @(Get-ChildItem -LiteralPath $DriverSource -Recurse -File -Include *.cab, *.zip -ErrorAction SilentlyContinue |
          Where-Object { $_.Name -notlike '._*' })   # skip macOS metadata files
    } else { @($item) }
    if ($item.PSIsContainer) { $searchRoots.Add($item.FullName) }
    if ($archives.Count -gt 0) {
        if (Test-Path $work) { Remove-Item $work -Recurse -Force }
        $n = 0
        foreach ($a in $archives) {
            $n++
            $dest = Join-Path $work ("pkg$n")
            New-Item -ItemType Directory -Force -Path $dest | Out-Null
            Log "Extracting $($a.Name) ..."
            if ($a.Extension -ieq '.cab') {
                $out = & "$env:SystemRoot\System32\expand.exe" $a.FullName -F:* $dest 2>&1
                if ($LASTEXITCODE -ne 0) { Log "expand.exe failed on $($a.Name): $out" 'warn'; continue }
                # Some catalog .cabs hold another .cab inside.
                foreach ($inner in @(Get-ChildItem $dest -Recurse -File -Filter *.cab)) {
                    $d2 = Join-Path $dest ($inner.BaseName + '_x')
                    New-Item -ItemType Directory -Force -Path $d2 | Out-Null
                    & "$env:SystemRoot\System32\expand.exe" $inner.FullName -F:* $d2 2>&1 | Out-Null
                }
            } else {
                try { Expand-Archive -LiteralPath $a.FullName -DestinationPath $dest -Force }
                catch { Log "Could not extract $($a.Name): $($_.Exception.Message)" 'warn'; continue }
            }
            $searchRoots.Add($dest)
        }
    }
} else {
    Log "No '$DriverSource' folder; checking the Windows driver store only." 'warn'
}

$infFiles = New-Object System.Collections.Generic.List[string]
foreach ($r in $searchRoots) {
    Get-ChildItem -LiteralPath $r -Recurse -File -Filter *.inf -ErrorAction SilentlyContinue |
        Where-Object { $_.Name -notlike '._*' } | ForEach-Object { $infFiles.Add($_.FullName) }
}
$storeRoot = Join-Path $env:SystemRoot 'System32\DriverStore\FileRepository'
Get-ChildItem -LiteralPath $storeRoot -Directory -Filter 'mtk*' -ErrorAction SilentlyContinue |
    ForEach-Object { Get-ChildItem -LiteralPath $_.FullName -File -Filter *.inf -ErrorAction SilentlyContinue } |
    ForEach-Object { $infFiles.Add($_.FullName) }

$candidates = @()
foreach ($f in $infFiles) {
    try {
        $raw = [IO.File]::ReadAllText($f)
        if ($raw -notmatch 'DEV_7925') { continue }
        $inf = [MT7925Fix.Inf]::Parse($raw, $f, $build)
    } catch { Log "Skipping unreadable INF $f : $($_.Exception.Message)" 'warn'; continue }

    $name = [IO.Path]::GetFileName($f)
    $mt = [MT7925Fix.Planner]::Mt7925Models($inf)
    if ($mt.Count -eq 0) {
        $why = if ($inf.AllModelsSections.Count -and -not $inf.ApplicableModelsSections.Count) {
            'it is for a newer Windows (' + ($inf.AllModelsSections -join ', ') + ')'
        } else { 'it lists no MT7925 model' }
        Log "  $name v$($inf.DriverVersion) - not usable on Windows 10: $why"
        continue
    }
    if ($inf.Class -ne 'Net') { Log "  $name - not a network driver (Class=$($inf.Class)), skipped"; continue }
    $dir = Split-Path -Parent $f
    $cat = if ($inf.CatalogFile) { Join-Path $dir $inf.CatalogFile } else { $null }
    if (-not $cat -or -not (Test-Path -LiteralPath $cat)) {
        Log "  $name v$($inf.DriverVersion) - its catalog ($($inf.CatalogFile)) is missing, skipped" 'warn'; continue
    }
    $sig = Get-AuthenticodeSignature -LiteralPath $cat
    if ($sig.Status -eq 'Valid' -and "$($sig.SignerCertificate.Subject)" -notmatch 'CN=Microsoft Windows Hardware Compatibility Publisher') {
        Log "  $name v$($inf.DriverVersion) - signed by '$($sig.SignerCertificate.Subject)', not by Microsoft's driver signing; skipped" 'warn'
        continue
    }
    if ($sig.Status -ne 'Valid') {
        Log "  $name v$($inf.DriverVersion) - catalog signature is $($sig.Status), skipped (only untouched, signed packages are used)" 'warn'
        continue
    }
    $inStore = $f.StartsWith($storeRoot, [StringComparison]::OrdinalIgnoreCase)
    Log ("  {0} v{1} ({2} MT7925 models) signed by {3}{4}" -f $name, $inf.DriverVersion, $mt.Count,
         $sig.SignerCertificate.Subject, $(if ($inStore) { ' [driver store]' } else { '' }))
    $candidates += [pscustomobject]@{ Path = $f; Inf = $inf; InStore = $inStore; Signer = $sig.SignerCertificate.Subject }
}

if (-not $candidates) {
    Fail (@'
No usable Windows 10 MediaTek driver package was found.

Get MediaTek's Windows 10 driver (mtkwl6ex) and put the downloaded .cab file in
the "driver" folder next to this script, then run the installer again:
  1. On any PC with internet open
     https://www.catalog.update.microsoft.com/Search.aspx?q=VEN_14C3%26DEV_7925
  2. Pick a "MediaTek, Inc. Net Driver Update" row whose Products column says
     "Windows 10" (for example version 3.6.0.1441), click Download, save the .cab.
  3. Copy the .cab into the "driver" folder and run Install-MT7925-WiFi.bat again.
See README.txt for details.
'@) 2
}

$pick = $candidates | Sort-Object @{ Expression = { $_.Inf.DriverVersion }; Descending = $true },
                                  @{ Expression = { $_.InStore }; Descending = $true } | Select-Object -First 1
$inf = $pick.Inf
Log ("Using {0} version {1} ({2})" -f [IO.Path]::GetFileName($pick.Path), $inf.DriverVersion, $pick.Path) 'good'
if ($inf.ExcludeFromSelectAll) { Log 'Its INF hides all models from manual selection (ExcludeFromSelect = *); handled.' }

# ---------------------------------------------------------------------------
# 3. Plan
# ---------------------------------------------------------------------------
$plan = [MT7925Fix.Planner]::Choose($inf, [string[]]$dev.HardwareIds, [string[]]$dev.CompatIds)
Log ("Plan: {0} install of '{1}' [{2}, {3}] - {4}" -f $plan.Mode, $plan.Model.Description,
     $plan.Model.InstallSection, $plan.Model.HardwareId, $plan.Reason) 'step'

# Staged ASUS Windows 11 packages can never load here; listing them helps diagnosis.
$win11 = @()
try {
    $win11 = @(Get-WindowsDriver -Online -ErrorAction Stop |
               Where-Object { (Leaf $_.OriginalFileName) -ieq 'mtkwecx.inf' } |
               ForEach-Object { $_.Driver })
} catch { }
if ($win11) { Log ("Windows 11 MediaTek driver package(s) present: {0} (will be removed; they cannot run on Windows 10)" -f ($win11 -join ', ')) 'warn' }

$ts = (Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control' -Name SystemStartOptions -ErrorAction SilentlyContinue).SystemStartOptions
if ($ts -match 'TESTSIGNING') { Log 'Note: test signing is ON (left over from another fix?). This installer does not need it.' 'warn' }

if ($DryRun) { Log 'Dry run: no changes made.' 'good'; Log "Log file: $logFile"; exit 0 }

# ---------------------------------------------------------------------------
# 4. Install
# ---------------------------------------------------------------------------
Log 'Restore point (if System Protection is on) ...' 'step'
try {
    Checkpoint-Computer -Description 'Before MT7925 Wi-Fi driver' -RestorePointType DEVICE_DRIVER_INSTALL -ErrorAction Stop
    Log 'Restore point requested (Windows skips it if one was made in the last 24 hours).'
} catch { Log "No restore point: $($_.Exception.Message)" 'warn' }

foreach ($p in $win11) {
    Log "Removing Windows 11 package $p ..."
    $o = pnputil /delete-driver $p /uninstall /force 2>&1
    if ($LASTEXITCODE -ne 0) { Log "  pnputil: $($o -join ' ')" 'warn' }
}

function Invoke-PnpUtil([string[]]$a) {
    $o = & pnputil @a 2>&1
    $code = $LASTEXITCODE
    Log ("pnputil {0} -> exit {1}" -f ($a -join ' '), $code)
    $o | Where-Object { "$_".Trim() } | ForEach-Object { Log "  $_" }
    return $code
}

if ($plan.Mode -eq 'Exact') {
    Log 'Installing (the INF lists this card) ...' 'step'
    $code = Invoke-PnpUtil @('/add-driver', $pick.Path, '/install')
    if ($code -notin 0, 3010, 259) { Fail "pnputil could not install the driver (exit $code)." 3 }
}
else {
    Log 'Adding the package to the driver store (unchanged, Microsoft-signed) ...' 'step'
    $storeInf = $null
    if ($pick.InStore) { $storeInf = $pick.Path }
    else {
        $code = Invoke-PnpUtil @('/add-driver', $pick.Path)
        if ($code -notin 0, 3010, 259) { Fail "pnputil could not stage the driver (exit $code)." 3 }
        $hash = (Get-FileHash -LiteralPath $pick.Path -Algorithm SHA256).Hash
        $leaf = [IO.Path]::GetFileName($pick.Path)
        $storeInf = Get-ChildItem -LiteralPath $storeRoot -Directory -Filter "$leaf*" -ErrorAction SilentlyContinue |
            ForEach-Object { Join-Path $_.FullName $leaf } |
            Where-Object { (Test-Path -LiteralPath $_) -and (Get-FileHash -LiteralPath $_ -Algorithm SHA256).Hash -eq $hash } |
            Select-Object -First 1
    }
    if (-not $storeInf) { Fail 'The package was staged but its driver-store copy could not be found.' 3 }
    Log "Driver store copy: $storeInf"

    # Each method is checked by looking at the card afterwards: a real install
    # gives it an INF and a driver service. ("Success" with neither = Windows
    # installed the NULL driver, which is what DiInstallDevice did on an ASUS
    # SUBSYS_60001A3B card.)
    $r = $null; $bound = $false
    foreach ($method in [MT7925Fix.Binder]::Methods) {
        Log "Binding '$($plan.Model.InstallSection)' to the card with $method ..." 'step'
        try {
            $r = [MT7925Fix.Binder]::Install($dev.InstanceId, $storeInf, $plan.Model.InstallSection, $plan.Model.HardwareId, $method)
        } catch {
            Log "  $method failed: $($_.Exception.Message)" 'warn'
            continue
        }
        $r.Log -split "`r?`n" | Where-Object { $_ } | ForEach-Object { Log $_ }
        if (-not $r.Success) { Log "  $method was refused (details above)." 'warn'; continue }
        Start-Sleep -Seconds 3
        $chk = Get-Mt7925
        if ($chk -and $chk.DriverInf -and $chk.Service) {
            Log ("Driver bound with {0}: {1} (service {2}){3}" -f $method, $chk.DriverInf, $chk.Service,
                 $(if ($r.RebootRequired) { ' - a restart is required' } else { '' })) 'good'
            $bound = $true
            break
        }
        Log "  $method reported success, but the card still has no driver (Windows put the NULL driver on it). Trying the next method." 'warn'
    }
    if (-not $bound) {
        Log 'Windows would not attach the unmodified driver to this card with any method.' 'error'
        Log 'Plan B adds this card to the driver''s list and installs it in Test Mode (2 automatic restarts).' 'warn'
        $planB = Join-Path $here 'Install-PlanB-MT7925-WiFi.bat'
        if ((Test-Path -LiteralPath $planB) -and (Read-Host 'Type Y and press Enter to run Plan B now') -match '^\s*[Yy]') {
            Start-Process -FilePath $planB
            exit 4
        }
        Fail 'Not installed. Run Install-PlanB-MT7925-WiFi.bat (see README.txt, "Plan B").' 4
    }
}

# ---------------------------------------------------------------------------
# 5. Settle, tune, verify
# ---------------------------------------------------------------------------
Invoke-PnpUtil @('/scan-devices') | Out-Null
$ok = $false
for ($i = 0; $i -lt 15 -and -not $ok; $i++) {
    Start-Sleep -Seconds 2
    $dev = Get-Mt7925
    $ok = $dev -and $dev.Status -eq 'OK'
}

if ($dev -and -not $KeepPowerSaving -and $dev.DriverKey) {
    # PnPCapabilities = 0x18 unticks "Allow the computer to turn off this device
    # to save power". Others reported MT7925 drops on Windows 10 with it on.
    $key = "HKLM:\SYSTEM\CurrentControlSet\Control\Class\$($dev.DriverKey)"
    if (Test-Path $key) {
        Set-ItemProperty -Path $key -Name PnPCapabilities -Value 24 -Type DWord
        Log 'Power saving shutdown for the card disabled (PnPCapabilities = 24).'
        if ($ok) {
            Invoke-PnpUtil @('/restart-device', $dev.InstanceId) | Out-Null
            Start-Sleep -Seconds 5
            $dev = Get-Mt7925; $ok = $dev -and $dev.Status -eq 'OK'
        }
    }
}

try {
    $svc = Get-Service WlanSvc -ErrorAction Stop
    if ($svc.StartType -eq 'Disabled') { Set-Service WlanSvc -StartupType Automatic }
    if ($svc.Status -ne 'Running') { Start-Service WlanSvc }
} catch { Log "WLAN AutoConfig service: $($_.Exception.Message)" 'warn' }

Log '=== RESULT ===' 'step'
Log ("Card: {0}  Status: {1}  Problem: {2}  Driver: {3} {4}" -f $dev.Name, $dev.Status, $dev.Problem, $dev.DriverInf, $dev.DriverVer)
# "Driver running" is not enough: Windows must also create the Wi-Fi network
# adapter and WLAN AutoConfig must pick it up. Wait for both.
$adapter = $null; $wlan = $false
if ($ok) {
    for ($i = 0; $i -lt 15 -and -not $wlan; $i++) {
        $adapter = Get-NetAdapter -IncludeHidden -ErrorAction SilentlyContinue |
                   Where-Object { $_.PnPDeviceID -eq $dev.InstanceId } | Select-Object -First 1
        # netsh labels are translated, but every interface prints its GUID.
        $wlan = ((netsh wlan show interfaces) -join "`n") -match '[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}'
        if (-not $wlan) { Start-Sleep -Seconds 2 }
    }
    Log ("Network adapter: {0}" -f $(if ($adapter) { "$($adapter.Name) ($($adapter.InterfaceDescription)) status $($adapter.Status)" } else { 'NOT CREATED' }))
    Log ("Wi-Fi interface (WLAN AutoConfig): {0}" -f $(if ($wlan) { 'yes' } else { 'NO' }))
}
if ($ok -and $wlan) {
    Log 'SUCCESS - Wi-Fi is available. Pick your network from the list.' 'good'
    try { Start-Process 'ms-availablenetworks:' } catch { }   # opens the Wi-Fi network list
    if ($r -and $r.RebootRequired) { Log 'Restart Windows once to finish.' 'warn' }
    Log "Log file: $logFile"
    exit 0
}
if ($ok) {
    Log 'The driver is running, but Windows does not show a Wi-Fi interface yet.' 'warn'
    Log 'Run Fix-MT7925-WiFi.bat now: it fixes the usual causes and writes a report file.' 'warn'
    Log "Log file: $logFile"
    exit 6
}
$code = $dev.Problem
Log "The card is not running yet (Device Manager error code $code)." 'error'
switch ($code) {
    { $_ -in 1, 14 } { Log 'Restart Windows, then check Device Manager again.' 'warn' }
    10 { Log 'Code 10: the driver started but the card did not answer. Restart; if it stays, this driver build does not support this card revision.' 'warn' }
    31 { Log 'Code 31: the driver refused the card. Try another Windows 10 driver version (put a different .cab in driver\).' 'warn' }
    { $_ -in 37, 39 } { Log "Code ${code}: the driver could not load. Look in Event Viewer > Windows Logs > System for 'mtkwl6ex'." 'warn' }
    52 { Log 'Code 52: signature problem - should not happen with an unmodified package. Make sure you did not edit the driver files.' 'warn' }
    default { Log 'Restart Windows and check Device Manager. Send the log file if you ask for help.' 'warn' }
}
Log 'To undo: run Uninstall-MT7925-WiFi.bat.'
Log "Log file: $logFile"
exit 5
