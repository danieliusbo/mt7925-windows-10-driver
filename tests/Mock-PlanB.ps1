<#
  Runs all three stages of installer/Install-PlanB-MT7925-WiFi.ps1 against
  mocked Windows commands (bcdedit, BitLocker, scheduled task, certificates,
  pnputil ...), simulating the restarts in between.
  Usage: pwsh tests/Mock-PlanB.ps1 -Pkg installer [-W10 <extracted mtkwl6ex folder>] [-BadSys]
  Without -W10 a synthetic package is used.
#>
param([string]$Pkg, [string]$W10, [switch]$BadSys)
$ErrorActionPreference = 'Stop'
$qa = Split-Path -Parent $MyInvocation.MyCommand.Path
$root = Join-Path $qa 'run_planb'; if (Test-Path $root) { Remove-Item $root -Recurse -Force }
New-Item -ItemType Directory $root | Out-Null
if (-not $W10) {   # synthetic stand-in for MediaTek's package
    $W10 = Join-Path $root 'synthetic'; New-Item -ItemType Directory $W10 | Out-Null
    $inf = @"
[Version]
Signature = "`$Windows NT`$"
Class = Net
ClassGUID = {4d36e972-e325-11ce-bfc1-08002be10318}
Provider = %MediaTek%
CatalogFile = mtkwl6ex.cat
DriverVer = 08/21/2026, 3.06.00.1441
[ControlFlags]
ExcludeFromSelect = *
[Manufacturer]
%MediaTek% = MediaTek2, NTAMD64.10.0...16299, NTAMD64.10.0...22000
[MediaTek2.NTAMD64.10.0...16299]
%MT7925.DeviceDescExA% = MTK7925_DEFAULT.ndi, PCI\VEN_14C3&DEV_7925&SUBSYS_792514C3
%MT7925.DeviceDescExA% = MTK7925_MODE1.ndi, PCI\VEN_14C3&DEV_7925&SUBSYS_63731A3B
[MediaTek2.NTAMD64.10.0...22000]
[strings]
MediaTek = "MediaTek, Inc."
MT7925.DeviceDescExA = "MediaTek Wi-Fi 7 MT7925 Wireless LAN Card"
"@
    [IO.File]::WriteAllText((Join-Path $W10 'mtkwl6ex.inf'), $inf, (New-Object Text.UnicodeEncoding($false, $true)))
    'CAT' | Set-Content (Join-Path $W10 'mtkwl6ex.cat'); 'SYS' | Set-Content (Join-Path $W10 'mtkwl6ex.sys'); 'DLL' | Set-Content (Join-Path $W10 'mtkihvx2.dll')
}
$usb = Join-Path $root 'USB'; New-Item -ItemType Directory $usb | Out-Null
Copy-Item (Join-Path $Pkg '*') $usb -Recurse
Set-Content (Join-Path $usb 'driver/._MediaTek-WiFi-Win10-mtkwl6ex-3.6.0.1441.cab') 'junk'   # macOS metadata file must be ignored
if (-not (Get-ChildItem (Join-Path $usb 'driver') -Filter '*.cab' | Where-Object { $_.Name -notlike '._*' })) { Set-Content (Join-Path $usb 'driver/placeholder-driver.cab') ('x' * 1000) }
$env:ProgramData = Join-Path $root 'ProgramData'; New-Item -ItemType Directory $env:ProgramData | Out-Null
$env:SystemRoot = Join-Path $root 'WINDIR'; $env:SystemDrive = 'C:'; $env:USERDOMAIN = 'PC'; $env:USERNAME = 'user'
New-Item -ItemType Directory (Join-Path $env:SystemRoot "System32") -Force | Out-Null
# fake expand.exe: "expand.exe <cab> -F:* <dest>" -> copy the real extracted driver files
$fake = "$env:SystemRoot\System32\expand.exe"
Set-Content ($fake -replace "\\","/") "#!/bin/sh`nfor last; do :; done`ncp '$W10'/* `"`$last`"/`n"; chmod +x ($fake -replace "\\","/")

function Patch([string]$p) {
    $s = (Get-Content $p -Raw) -replace "`r`n", "`n"
    $s = $s.Replace("([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole(`n    [Security.Principal.WindowsBuiltInRole]::Administrator)", '$true')
    $s = $s.Replace("'engine\MT7925Core.cs'", "'engine/MT7925Core.cs'")
    $s = $s.Replace('[Environment]::OSVersion.Version.Build', '19045')
    $s = $s.Replace("Get-ChildItem Cert:\LocalMachine\My", "@()")
    $s = $s.Replace("`$st = New-Object Security.Cryptography.X509Certificates.X509Store(`$storeName, 'LocalMachine')`n        `$st.Open('ReadWrite'); `$st.Add(`$cert); `$st.Close()", "`$global:Calls += `"trust:`$storeName `"")
    $s = $s.Replace("Remove-Item `"Cert:\LocalMachine\My\`$(`$cert.Thumbprint)`" -DeleteKey -ErrorAction SilentlyContinue", "`$global:Calls += 'delkey '")
    $s = $s.Replace("Join-Path `$kit 'driver'", "Join-Path `$kit 'driver'")
    $s = $s.Replace("Read-Host 'Press Enter to close' | Out-Null`n    exit `$code", "throw `"EXIT `$code`"")
    $s = $s.Replace("Restart-Computer -Force`n    exit 0", "Restart-Computer -Force`n    throw 'EXIT 0'")
    Set-Content $p $s
}
Patch (Join-Path $usb 'Install-PlanB-MT7925-WiFi.ps1')

$global:Calls = ''; $global:TestMode = $false; $global:Bitlocker = 1; $global:DevInf = $null; $global:Service = $null
function global:Get-ItemProperty { param($Path, $Name, $ErrorAction) [pscustomobject]@{ SystemStartOptions = $(if ($global:TestMode) { ' TESTSIGNING NOEXECUTE=OPTIN' } else { ' NOEXECUTE=OPTIN' }) } }
function global:Get-PnpDevice { param([switch]$PresentOnly, $ErrorAction) [pscustomobject]@{ InstanceId = 'PCI\VEN_14C3&DEV_7925&SUBSYS_60001A3B&REV_00\6&769BCDD&0&00580011'; FriendlyName = 'Network Controller'; Status = 'OK' } }
function global:Get-PnpDeviceProperty { param($InstanceId, $KeyName, $ErrorAction)
    $v = switch ($KeyName) {
        'DEVPKEY_Device_ProblemCode' { 0 }
        'DEVPKEY_Device_HardwareIds' { @('PCI\VEN_14C3&DEV_7925&SUBSYS_60001A3B&REV_00','PCI\VEN_14C3&DEV_7925&SUBSYS_60001A3B','PCI\VEN_14C3&DEV_7925&CC_028000','PCI\VEN_14C3&DEV_7925&CC_0280') }
        'DEVPKEY_Device_CompatibleIds' { @('PCI\VEN_14C3&DEV_7925&REV_00','PCI\VEN_14C3&DEV_7925','PCI\VEN_14C3&CC_028000','PCI\VEN_14C3','PCI\CC_028000') }
        'DEVPKEY_Device_DriverInfPath' { $global:DevInf }
        'DEVPKEY_Device_Service' { $global:Service }
        'DEVPKEY_Device_Driver' { '{4d36e972-e325-11ce-bfc1-08002be10318}\0012' } }
    [pscustomobject]@{ Data = $v } }
function global:Get-CimInstance { [pscustomobject]@{ DriveLetter = 'C:'; ProtectionStatus = $global:Bitlocker; ConversionStatus = 1 } }
function global:manage-bde { $global:Calls += "manage-bde $($args -join ' ') | "; if ($args -contains '-disable') { $global:Bitlocker = 0 } else { $global:Bitlocker = 1 }; $global:LASTEXITCODE = 0 }
function global:bcdedit { $global:Calls += "bcdedit $($args -join ' ') | "; $global:PendingTM = ($args[-1] -eq 'on'); $global:LASTEXITCODE = 0 }
function global:Confirm-SecureBootUEFI { $false }
function global:New-ScheduledTaskAction { param($Execute, $Argument) "ACT:$Argument" }
function global:New-ScheduledTaskTrigger { param([switch]$AtLogOn, $User) "TRG" }
function global:New-ScheduledTaskPrincipal { param($UserId, $LogonType, $RunLevel) "PRI" }
function global:Register-ScheduledTask { param($TaskName, $Action, $Trigger, $Principal, [switch]$Force) $global:Calls += "task+ $Action | " }
function global:Unregister-ScheduledTask { param($TaskName, $Confirm, $ErrorAction) $global:Calls += 'task- | ' }
function global:Read-Host { param($p) '' }
function global:Restart-Computer { param([switch]$Force) $global:Calls += 'RESTART | '; $global:TestMode = $global:PendingTM }
function global:Start-Sleep { }
function global:Start-Process { }
function global:Get-WindowsDriver { param([switch]$Online, $ErrorAction) @([pscustomobject]@{ Driver = 'oem12.inf'; OriginalFileName = 'C:\x\mtkwl6ex.inf'; Version = '3.6.0.1441' }) }
function global:New-FileCatalog { param($Path, $CatalogFilePath, $CatalogVersion) Set-Content $CatalogFilePath 'NEWCAT'; $global:Calls += "catalog(v$CatalogVersion) | " }
function global:New-SelfSignedCertificate { param($Subject, $Type, $CertStoreLocation, $HashAlgorithm, $KeyExportPolicy, $NotAfter) $global:Calls += "cert($Type,$KeyExportPolicy) | "; [pscustomobject]@{ Thumbprint = 'ABCDEF' } }
function global:icacls { $global:Calls += "icacls $($args[1]) | "; $global:LASTEXITCODE = 0 }
function global:Get-AuthenticodeSignature { param($LiteralPath)
    $subj = if ($LiteralPath -like '*.cat') { 'CN=Microsoft Windows Hardware Compatibility Publisher' } else { 'CN=MediaTek Inc.' }
    $st = if ($BadSys -and $LiteralPath -like '*.sys') { 'HashMismatch' } else { 'Valid' }
    [pscustomobject]@{ Status = $st; SignerCertificate = [pscustomobject]@{ Subject = $subj } } }
function global:Set-AuthenticodeSignature { param($FilePath, $Certificate, $HashAlgorithm) [pscustomobject]@{ Status = 'Valid' } }
function global:Set-ItemProperty { $global:Calls += 'PnPCapabilities | ' }
function global:netsh { if ($global:Service) { '    GUID : 0f1e2d3c-4b5a-6978-8796-a5b4c3d2e1f0' } else { 'There is no wireless interface on the system.' } }
function global:pnputil { $a = $args; $global:Calls += "pnputil $($a[0]) $(if ($a[1]) { Split-Path -Leaf "$($a[1])" }) $($a[2]) | "
    if ($a[0] -eq '/add-driver') { $global:PatchedInf = $a[1]; $global:DevInf = 'oem13.inf'; $global:Service = 'mtkwl6ex' }
    $global:LASTEXITCODE = 0 }

foreach ($run in $(if ($BadSys) { 1..2 } else { 1..3 })) {
    $script = if ($run -eq 1) { Join-Path $usb 'Install-PlanB-MT7925-WiFi.ps1' } else { Join-Path $env:ProgramData 'MT7925-WiFi/PlanB/kit/Install-PlanB-MT7925-WiFi.ps1' }
    "------ RUN $run ($(Split-Path -Leaf (Split-Path $script)))  TestMode active=$global:TestMode"
    $global:Calls = ''
    try { & $script } catch { "-> $($_.Exception.Message)" }
    "CALLS: $global:Calls"
    "STATE: " + (Get-Content (Join-Path $env:ProgramData 'MT7925-WiFi/PlanB/state.txt') -Raw).Trim()
    if ($run -eq 2 -and -not $BadSys) {
        $t = [IO.File]::ReadAllText($global:PatchedInf)
        "PATCHED INF lines with 60001A3B: " + ([regex]::Matches($t, 'SUBSYS_60001A3B')).Count
        ($t -split "`n" | Where-Object { $_ -match 'DEV_7925' }) | ForEach-Object { "   $_" }
        "CAT: " + (Get-Content (Join-Path (Split-Path $global:PatchedInf) 'mtkwl6ex.cat') -Raw).Trim()
        "BitLocker flag present: " + (Test-Path (Join-Path $env:ProgramData 'MT7925-WiFi/PlanB/bitlocker-suspended-by-planb'))
    }
}
"BitLocker ProtectionStatus at end: $global:Bitlocker"
