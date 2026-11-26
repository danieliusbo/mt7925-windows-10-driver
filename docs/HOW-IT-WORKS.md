# How it works: MediaTek MT7925 on Windows 10

This is the technical background for
[mt7925-windows-10-driver](../README.md): what was measured, why the obvious fixes fail,
and exactly what each script does.

## 1. The three ASUS packages, compared

| | Realtek Win10 | Realtek Win11 | MediaTek Win11 (ASUS) | **MediaTek Win10 (Microsoft Update Catalog)** |
|---|---|---|---|---|
| Driver | `rtwlane701.sys` | `rtwlane711.sys` | `mtkwecx.sys` 5.7.0.6054 | **`mtkwl6ex.sys` 3.6.0.1441** |
| Model | NDIS/WDI | WiFiCx | WiFiCx | **NDIS/WDI** |
| KMDF bind version | n/a | n/a | **1.33** | **1.15** |
| INF targets | `NTamd64.10.0` | `...21250` | `...22000`, `...25336` | **`...16299`** |
| Lists `SUBSYS_60001A3B` | n/a | n/a | yes (`MTK7925_MODE5`) | **no** |

The KMDF versions come from the `WDF_BIND_INFO` structure inside each `.sys`. The `KmdfLibrary`
component string is found, its virtual address is followed back to the structure, and the
major/minor fields are read. The ASUS driver also references the `WifiCx` and `NetAdapterCx`
class extensions (UTF-16 strings at offsets around `0x260848`). Windows 10 22H2 has KMDF 1.31
and no WiFiCx, so `mtkwecx.sys` can't start there, whatever its INF says. A community attempt
confirmed this with a test-signed INF edit: Code 37, and the event log said *"Drivers Bind Minor
version is greater than ... Driver Version: 1.33 Kmdf Lib. Version: 1.31"*.

`mtkwl6ex.sys` binds to KMDF 1.15, which every Windows 10 version since 1709 has, and has no
WiFiCx dependency. Its catalog is signed by *Microsoft Windows Hardware Compatibility
Publisher*. The SHA-1 and SHA-256 hashes of the INF and firmware are in that catalog, and the
`.sys` carries its own embedded Authenticode signature (about 30 KB).

Its `[Manufacturer]` section has two lines with the same name. The MT7925 models are in
`MediaTek2.NTAMD64.10.0...16299`, and `MediaTek2.NTAMD64.10.0...22000` is deliberately empty
("win10 only"):

```
%MT7925.DeviceDescExA% = MTK7925_DEFAULT.ndi, PCI\VEN_14C3&DEV_7925&SUBSYS_792514C3
%MT7925.DeviceDescExA% = MTK7925_MODE1.ndi,   PCI\VEN_14C3&DEV_7925&SUBSYS_E123105B
%MT7925.DeviceDescExA% = MTK7925_MODE1.ndi,   PCI\VEN_14C3&DEV_7925&SUBSYS_E137105B
%MT7925.DeviceDescExA% = MTK7925_MODE1.ndi,   PCI\VEN_14C3&DEV_7925&SUBSYS_63731A3B
```

The INF also sets `[ControlFlags] ExcludeFromSelect = *`, which hides every model from
Device Manager's manual *Have Disk* list. So the manual route doesn't work either.

## 2. Choosing a profile (`engine/MT7925Core.cs`, `Planner`)

Profiles (`MODEx`) only differ in registry tuning: country region, roaming thresholds,
Ethernet detection, DMA remapping. The planner picks, in order:

1. **Exact match.** A model whose hardware or compatible ID equals one of the card's IDs.
   Windows would install it by itself.
2. **Same Windows 11 profile.** ASUS's Windows 11 INF maps 26 subsystems to profiles; the
   table is embedded. If the Windows 10 INF has a section with that name, use it.
3. **Sibling.** A card listed in the Windows 10 INF that has the same Windows 11 profile as
   yours. Profile names differ between the INFs: Windows 11 `MODE6` cards are Windows 10
   `MODE1`.
4. **`MTK7925_DEFAULT.ndi`**, MediaTek's reference profile.
5. **The reference card's line (`SUBSYS_792514C3`)**, then the most common MT7925 profile.

For ASUS `SUBSYS_60001A3B` (Windows 11: `MODE5`, with Wide/MLO dual-link tuning that
Windows 10 can't use anyway), this resolves to `MTK7925_DEFAULT.ndi`. For the Lenovo
`E0FF17AA`, it picks `MODE1`, the same profile the community fix chose by hand.

The INF parser follows SetupAPI rules: duplicate sections merge, `;` comments outside quotes
are stripped, `\` continues a line, `%strings%` resolve from `[Strings]` (case-insensitive),
and `NTamd64.Major.Minor.ProductType.SuiteMask.Build` decorations are scored so the most
specific section valid for the running build wins.

## 3. Attaching an unmodified driver to an unlisted card (`Binder`)

Windows matches drivers to devices by Hardware ID. Attaching a signed driver to a device it
doesn't list is allowed (that's *Have Disk*), but it has to go through the right path.

The first version called `DiInstallDevice` with the selected driver node. Windows'
`setupapi.dev.log` on the test PC showed what happened:

```
>>>  [Device Install (DiInstallDevice) - PCI\VEN_14C3&DEV_7925&SUBSYS_60001A3B&REV_00\...]
!    dvi:      Installing NULL driver!
!    dvi:                Device not started (unknown reason): Device has no problem.
```

`DiInstallDevice` hands the job to the Plug and Play service, which rebuilds the driver list
from the device's own IDs, finds nothing for an unlisted card and installs the **NULL driver**.
The card then shows *Status OK* with no driver and no service, which is easy to mistake for
success.

The current binder therefore:

1. Opens the device and sets its class to *Net* (`SPDRP_CLASSGUID`). An unknown device has
   no class.
2. Builds a **class** driver list from just this INF (`DI_ENUMSINGLEINF`, `DriverPath` =
   the driver-store copy) with `DI_FLAGSEX_ALLOWEXCLUDEDDRVS`, so `ExcludeFromSelect` models
   are offered.
3. Finds the node for the chosen section and hardware ID (`SetupDiGetDriverInfoDetail`), then
   selects the driver and the device.
4. Installs, trying in order:
   - `ClassInstaller`: in-process `DIF_ALLOW_INSTALL` → `DIF_INSTALLDEVICEFILES` →
     `DIF_REGISTER_COINSTALLERS` → `DIF_INSTALLINTERFACES` → `DIF_INSTALLDEVICE`, through
     the Net class installer;
   - `InstallSelectedDriver` (`newdev.dll`, what Device Manager uses);
   - `DiInstallDevice`, last.
5. After each method, **verifies** that the device now has an INF (`oemNN.inf`) and a driver
   service. "API returned TRUE" isn't trusted on its own.

Struct layouts (`SP_DEVINFO_DATA` 32 bytes, `SP_DEVINSTALL_PARAMS_W` 584,
`SP_DRVINFO_DATA_V2_W` 1568, `SP_DRVINFO_DETAIL_DATA_W` 1584 on x64) are self-checked before
any call.

## 4. Plan B: adding the card to the INF (`Install-PlanB-MT7925-WiFi.ps1`)

If Windows refuses every method, the only route left is to make the INF list the card.
That changes the INF's hash, so the Microsoft catalog no longer matches it, and a new
catalog has to be signed locally and installed in Test Mode. Plan B is a small state machine
in `C:\ProgramData\MT7925-WiFi\PlanB\state.txt`. A logon-triggered scheduled task carries it
across restarts.

| State | Actions |
|---|---|
| `start` | Lock the folder ACL. Copy the kit to `C:` (the USB stick may be gone after the restart). Check Secure Boot is off. **Suspend BitLocker for 3 restarts** (`manage-bde -protectors -disable C: -RebootCount 3`); a boot-configuration change would otherwise trigger recovery. `bcdedit /set testsigning on`. Register the resume task. Restart. |
| `install` | Confirm Test Mode is really active (`SystemStartOptions` contains `TESTSIGNING`). Unpack the `.cab`. **Verify** the catalog's signer is Microsoft and the `.sys`/`.dll` have valid MediaTek/Microsoft signatures. Insert two lines (`...SUBSYS_xxxxxxxx&REV_xx` and without `REV`) right after the chosen profile's line, keeping formatting and line endings. `New-FileCatalog` (SHA-256). Sign with a new non-exportable certificate, trust its public part in `Root` + `TrustedPublisher`, **delete the private key**. `pnputil /add-driver /install`. Wait for a real WLAN interface. `bcdedit /set testsigning off`. Restart. |
| `verify` | Wait for Wi-Fi with Test Mode off. If the card has no error but Wi-Fi is slow, keep waiting. Only if the card reports an error is Test Mode turned back on (`keep-testmode`). Finish: remove the task, resume BitLocker. |

Every failure in `install` turns Test Mode back off. BitLocker is only resumed by Plan B if
Plan B suspended it **and** no Test Mode change is waiting for a restart (marker file
`testmode-change-pending`). Otherwise the next boot would ask for the recovery key. The
reboot counter re-enables it automatically anyway.

## 5. What "working" means

The installer reports success only when all three hold:

- the card's PnP status is OK **with** a driver INF and service;
- a network adapter exists for the card's instance ID;
- `netsh wlan show interfaces` lists an interface GUID (language-independent).

## 6. Testing without a Windows PC

- `tests/EngineTests`: INF parser, planner, decoration scoring, INF patcher. Synthetic INFs
  always; the real ASUS/MediaTek INFs too when a fixtures folder is supplied. Compiled as
  **C# 5** with warnings as errors, the same compiler level Windows PowerShell 5.1's
  `Add-Type` uses.
- `tests/Mock-Installer.ps1`: runs the real installer script with mocked PnP, pnputil, DISM,
  Authenticode and netsh, for 9 scenarios (11 with the real package), checking exit codes.
- `tests/Mock-PlanB.ps1`: runs all three Plan B stages with mocked bcdedit, BitLocker,
  scheduled tasks, certificates and restarts, plus a tampered-`.sys` run that must be refused
  before anything is signed.
- `tests/run-all.ps1`: all of the above plus syntax and ASCII-only checks (Windows
  PowerShell 5.1 reads BOM-less scripts as ANSI).

The SetupAPI calls themselves only run on real Windows.
