<#
  Runs installer/Install-MT7925-WiFi.ps1 against mocked Windows commands
  (PnP, pnputil, signatures, netsh ...) so its decision logic can be tested on
  any OS with PowerShell 7. SetupAPI binding itself cannot run outside Windows.
  Usage: pwsh tests/Mock-Installer.ps1 -Pkg installer -Scenario A_dry_forced
  R_* scenarios need $env:W10CAB = folder with the real, extracted mtkwl6ex package.
#>
param([string]$Pkg, [string]$Scenario)
$ErrorActionPreference = 'Stop'
$qa = Split-Path -Parent $MyInvocation.MyCommand.Path
$root = Join-Path $qa "run_$Scenario"
if (Test-Path $root) { Remove-Item $root -Recurse -Force }
New-Item -ItemType Directory $root | Out-Null
# --- copy package, patch only environment probes that cannot work on macOS ---
Copy-Item (Join-Path $Pkg '*') $root -Recurse
Remove-Item (Join-Path $root 'driver/*.cab') -ErrorAction SilentlyContinue   # expand.exe is Windows-only
$sr = Join-Path $root 'WINDIR'; New-Item -ItemType Directory $sr | Out-Null
$store = Join-Path $sr 'System32\DriverStore\FileRepository'   # one dir with literal backslashes on macOS
New-Item -ItemType Directory $store | Out-Null
$env:ProgramData = Join-Path $root 'ProgramData'; New-Item -ItemType Directory $env:ProgramData | Out-Null
function global:Read-Host { param($p) 'n' }
$env:SystemRoot = $sr; $env:TEMP = Join-Path $root 'TEMP'; New-Item -ItemType Directory $env:TEMP | Out-Null
$src = Get-Content (Join-Path $root 'Install-MT7925-WiFi.ps1') -Raw
$src = $src -replace "`r`n", "`n"
$src = $src.Replace('[Environment]::OSVersion.Version.Build', '$global:MockBuild')
$src = $src.Replace("([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole(`n    [Security.Principal.WindowsBuiltInRole]::Administrator)", '$true')
$src = $src.Replace("'engine\MT7925Core.cs'", "'engine/MT7925Core.cs'")
Set-Content (Join-Path $root 'Install-MT7925-WiFi.ps1') $src

# --- synthetic Windows 10 package -------------------------------------------
function New-Pkg([string]$dir, [bool]$withAsus, [string]$infName = 'mtkwl6ex.inf', [string]$sections = 'NTAMD64.10.0...16299') {
    New-Item -ItemType Directory -Force $dir | Out-Null
    $asus = if ($withAsus) { "%MT7925.Desc% = MTK7925_MODE5.ndi, PCI\VEN_14C3&DEV_7925&SUBSYS_60001A3B`r`n" } else { '' }
    $sec = ($sections -split ',')[0]
    $inf = @"
[Version]
Signature   = "`$Windows NT`$"
Class       = Net
ClassGUID   = {4d36e972-e325-11ce-bfc1-08002be10318}
Provider    = %MediaTek%
CatalogFile = mtkwl6ex.cat
DriverVer   = 03/01/2026,3.6.0.1441
[ControlFlags]
ExcludeFromSelect = *
[Manufacturer]
%MediaTek% = MediaTek, $sections
[MediaTek.$sec]
%MT7925.Desc% = MTK7925_MODE1.ndi,   PCI\VEN_14C3&DEV_7925&SUBSYS_E0FF17AA
%MT7925.Desc% = MTK7925_DEFAULT.ndi, PCI\VEN_14C3&DEV_7925&SUBSYS_792514C3
$asus[Strings]
MediaTek = "MediaTek, Inc."
MT7925.Desc = "MediaTek Wi-Fi 7 MT7925 Wireless LAN Card"
"@
    [IO.File]::WriteAllText((Join-Path $dir $infName), $inf, (New-Object Text.UnicodeEncoding($false, $true)))
    Set-Content (Join-Path $dir 'mtkwl6ex.cat') 'CAT'; Set-Content (Join-Path $dir 'mtkwl6ex.sys') 'SYS'
}

# --- mocks --------------------------------------------------------------------
$global:MockBuild = 19045
$global:DevOK = $false; $global:DevInf = $null
$global:SigStatus = 'Valid'; $global:Signer = 'CN=Microsoft Windows Hardware Compatibility Publisher'
function global:Get-ItemProperty { param($Path, $Name, $ErrorAction)
    if ($Path -like '*CurrentVersion') { return [pscustomobject]@{ ProductName = 'Windows 10 Pro'; DisplayVersion = '22H2'; UBR = 6456 } }
    return [pscustomobject]@{ SystemStartOptions = ' NOEXECUTE=OPTIN' } }
function global:Get-PnpDevice { param([switch]$PresentOnly, $ErrorAction)
    [pscustomobject]@{ InstanceId = 'PCI\VEN_8086&DEV_1234\0'; FriendlyName = 'Other'; Status = 'OK' }
    [pscustomobject]@{ InstanceId = 'PCI\VEN_14C3&DEV_7925&SUBSYS_60001A3B&REV_00\4&ABC&0&00E4'
        FriendlyName = $(if ($global:DevOK) { 'MediaTek Wi-Fi 7 MT7925 Wireless LAN Card' } else { 'Network Controller' })
        Status = $(if ($global:DevOK) { 'OK' } else { 'Error' }) } }
function global:Get-PnpDeviceProperty { param($InstanceId, $KeyName, $ErrorAction)
    $v = switch ($KeyName) {
        'DEVPKEY_Device_ProblemCode'   { if ($global:DevOK) { 0 } else { 28 } }
        'DEVPKEY_Device_HardwareIds'   { @('PCI\VEN_14C3&DEV_7925&SUBSYS_60001A3B&REV_00','PCI\VEN_14C3&DEV_7925&SUBSYS_60001A3B','PCI\VEN_14C3&DEV_7925&CC_028000','PCI\VEN_14C3&DEV_7925&CC_0280') }
        'DEVPKEY_Device_CompatibleIds' { @('PCI\VEN_14C3&DEV_7925&REV_00','PCI\VEN_14C3&DEV_7925','PCI\VEN_14C3&CC_028000','PCI\VEN_14C3','PCI\CC_028000') }
        'DEVPKEY_Device_DriverInfPath' { $global:DevInf }
        'DEVPKEY_Device_Driver'        { if ($global:DevOK) { '{4d36e972-e325-11ce-bfc1-08002be10318}\0012' } }
        'DEVPKEY_Device_DriverVersion' { if ($global:DevOK) { '3.6.0.1441' } }
    }
    [pscustomobject]@{ Data = $v } }
function global:Get-WindowsDriver { param([switch]$Online, $Driver, $ErrorAction)
    if ($Driver) { return [pscustomobject]@{ Driver = $Driver; OriginalFileName = 'C:\x\mtkwl6ex.inf' } }
    @([pscustomobject]@{ Driver = 'oem42.inf'; OriginalFileName = 'C:\Windows\System32\DriverStore\FileRepository\mtkwecx.inf_amd64_1\mtkwecx.inf' }) }
function global:Get-AuthenticodeSignature { param($LiteralPath)
    [pscustomobject]@{ Status = $global:SigStatus; SignerCertificate = [pscustomobject]@{ Subject = $global:Signer } } }
function global:Checkpoint-Computer { param($Description, $RestorePointType, $ErrorAction) }
function global:Get-Service { [pscustomobject]@{ StartType = 'Automatic'; Status = 'Running' } }
function global:Start-Sleep { }
$global:WlanUp = $true
function global:netsh { if ($global:WlanUp) { '    Name                   : Wi-Fi'; '    GUID                   : 0f1e2d3c-4b5a-6978-8796-a5b4c3d2e1f0'; '    State                  : disconnected' } else { 'There is no wireless interface on the system.' } }
function global:Get-NetAdapter { param([switch]$IncludeHidden, $ErrorAction)
    if ($global:DevOK) { [pscustomobject]@{ Name = 'Wi-Fi'; InterfaceDescription = 'MediaTek Wi-Fi 7 MT7925 Wireless LAN Card'; Status = 'Disconnected'; PnPDeviceID = 'PCI\VEN_14C3&DEV_7925&SUBSYS_60001A3B&REV_00\4&ABC&0&00E4' } } }
function global:pnputil {
    $a = $args; Write-Output "MOCK pnputil $($a -join ' ')"
    if ($a[0] -eq '/add-driver') {
        $srcInf = $a[1]; $leaf = Split-Path $srcInf -Leaf
        $dst = Join-Path $store "$($leaf)_amd64_0123456789abcdef"; New-Item -ItemType Directory -Force $dst | Out-Null
        Copy-Item (Join-Path (Split-Path $srcInf) '*') $dst
        if ($a -contains '/install') { $global:DevOK = $true; $global:DevInf = 'oem77.inf' }
    }
    $global:LASTEXITCODE = 0 }

switch ($Scenario) {
    'A_dry_forced' { New-Pkg (Join-Path $root 'driver/mtkwl6ex') $false; $argsX = @{ DryRun = $true } }
    'B_no_package' { $argsX = @{} }
    'C_already_ok' { $global:DevOK = $true; $global:DevInf = 'oem77.inf'; $argsX = @{} }
    'D_forced_bind'{ New-Pkg (Join-Path $root 'driver/pkg') $false; $argsX = @{} }
    'E_exact'      { New-Pkg (Join-Path $root 'driver/pkg') $true;  $argsX = @{} }
    'F_win11_only' { New-Pkg (Join-Path $root 'driver/pkg') $false 'mtkwecx.inf' 'NTAMD64.10.0...22000'; $argsX = @{} }
    'G_bad_sig'    { New-Pkg (Join-Path $root 'driver/pkg') $false; $global:SigStatus = 'HashMismatch'; $argsX = @{} }
    'R_real_dry'   { Copy-Item $env:W10CAB (Join-Path $root 'driver/mtkwl6ex') -Recurse; $argsX = @{ DryRun = $true } }
    'R_real_install' { Copy-Item $env:W10CAB (Join-Path $root 'driver/mtkwl6ex') -Recurse; $argsX = @{} }
    'E_exact_nowlan' { New-Pkg (Join-Path $root 'driver/pkg') $true; $global:WlanUp = $false; $argsX = @{} }
    'FIX'          { $global:DevOK = $true; $global:DevInf = 'oem77.inf'; $global:WlanUp = $false
                     $f = (Get-Content (Join-Path $root 'Fix-MT7925-WiFi.ps1') -Raw) -replace "`r`n", "`n"
                     $f = $f.Replace("([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole(`n    [Security.Principal.WindowsBuiltInRole]::Administrator)", '$true')
                     $f = $f.Replace("Read-Host 'Type R", "'later' # Read-Host 'Type R")
                     Set-Content (Join-Path $root 'Fix-MT7925-WiFi.ps1') $f
                     function global:Get-Service { [pscustomobject]@{ StartType = 'Manual'; Status = 'Stopped' } }
                     function global:Set-Service { $global:FixLog += 'Set-Service ' }
                     function global:Start-Service { $global:FixLog += 'Start-Service ' }
                     & (Join-Path $root 'Fix-MT7925-WiFi.ps1'); "FIXCALLS=$global:FixLog"; Get-ChildItem $root -Filter 'MT7925-Report-*.txt' | % { "REPORT=$($_.Name) bytes=$($_.Length)"; Get-Content $_.FullName | Select-String '=====' }
                     return }
    'G2_wrong_signer' { New-Pkg (Join-Path $root 'driver/pkg') $false; $global:Signer = 'CN=Some Other Publisher'; $argsX = @{} }
    'H_on_win11'   { $global:MockBuild = 22631; $argsX = @{} }
}
& (Join-Path $root 'Install-MT7925-WiFi.ps1') @argsX
"EXIT=$LASTEXITCODE"
