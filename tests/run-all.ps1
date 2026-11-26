<#
  Runs every check that works without a Windows PC:
    - PowerShell syntax of all installer scripts, ASCII-only source files
    - installer decision logic in mocked-Windows scenarios (expected exit codes)
    - all three Plan B stages, plus a tampered-driver run
  Engine unit tests: dotnet run --project tests/EngineTests [-- fixtures-dir]
  Optional: $env:W10CAB = extracted real mtkwl6ex package for the R_* scenarios.
#>
$ErrorActionPreference = 'Stop'
$tests = $PSScriptRoot
$kit = Join-Path (Split-Path -Parent $tests) 'installer'
$failed = 0
# Re-run the same PowerShell that runs this script (a dotnet-tool install is hosted by dotnet).
$self = (Get-Process -Id $PID).Path
$pre = @(); if ((Split-Path -Leaf $self) -match '^dotnet(\.exe)?$') { $pre = @(Join-Path $PSHOME 'pwsh.dll') }
function Invoke-Pwsh { & $self @pre @args }
function Result([bool]$ok, [string]$name, [string]$detail = '') {
    if ($ok) { Write-Host "PASS  $name" -ForegroundColor Green }
    else { Write-Host "FAIL  $name  $detail" -ForegroundColor Red; $script:failed++ }
}

foreach ($f in Get-ChildItem $kit -Recurse -Include *.ps1) {
    $t = $null; $e = $null
    [System.Management.Automation.Language.Parser]::ParseFile($f.FullName, [ref]$t, [ref]$e) | Out-Null
    Result ($e.Count -eq 0) "parse $($f.Name)" (($e | ForEach-Object { "$($_.Extent.StartLineNumber): $($_.Message)" }) -join '; ')
}
foreach ($f in Get-ChildItem $kit -Recurse -File -Include *.ps1, *.bat, *.cs, *.txt) {
    $bad = @([IO.File]::ReadAllBytes($f.FullName) | Where-Object { $_ -gt 127 }).Count
    Result ($bad -eq 0) "ascii $($f.Name)" "$bad non-ASCII bytes (Windows PowerShell 5.1 reads BOM-less files as ANSI)"
}

$expect = [ordered]@{ A_dry_forced = 0; B_no_package = 2; C_already_ok = 0; E_exact = 0; E_exact_nowlan = 6
                      F_win11_only = 2; G_bad_sig = 2; G2_wrong_signer = 2; H_on_win11 = 0 }
if ($env:W10CAB) { $expect.R_real_dry = 0; $expect.R_real_install = 4 }
foreach ($k in $expect.Keys) {
    $out = (Invoke-Pwsh -NoProfile -File (Join-Path $tests 'Mock-Installer.ps1') -Pkg $kit -Scenario $k 2>&1) -join "`n"
    $code = if ($out -match 'EXIT=(\d+)') { [int]$Matches[1] } else { -1 }
    Result ($code -eq $expect[$k]) "installer scenario $k (exit $code)" "expected $($expect[$k])"
}

$pbArgs = @('-NoProfile', '-File', (Join-Path $tests 'Mock-PlanB.ps1'), '-Pkg', $kit)
if ($env:W10CAB) { $pbArgs += @('-W10', $env:W10CAB) }
$out = (Invoke-Pwsh @pbArgs 2>&1) -join "`n"
Result ($out -match 'DONE - Wi-Fi works with Test Mode off' -and $out -match 'ProtectionStatus at end: 1' -and
        $out -match 'icacls' -and $out -match 'added 2 line') 'Plan B: 3 stages, BitLocker resumed, ACL locked'
$out = (Invoke-Pwsh @($pbArgs + '-BadSys') 2>&1) -join "`n"
Result ($out -match 'has no valid MediaTek/Microsoft signature' -and $out -match 'State -> start' -and
        $out -notmatch 'catalog\(v2\)') 'Plan B: tampered driver refused before anything is signed'

if ($failed) { Write-Host "$failed check(s) failed" -ForegroundColor Red; exit 1 }
Write-Host 'All checks passed' -ForegroundColor Green
