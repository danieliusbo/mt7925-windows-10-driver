# MediaTek MT7925 Wi-Fi driver for Windows 10 (ASUS TUF GAMING B850-PLUS WIFI)

[![Tests](https://github.com/danieliusbo/mt7925-windows-10-driver/actions/workflows/tests.yml/badge.svg)](https://github.com/danieliusbo/mt7925-windows-10-driver/actions/workflows/tests.yml)
![Windows 10 22H2](https://img.shields.io/badge/Windows%2010-22H2%20%2F%2019045-0078D6)
![MediaTek MT7925](https://img.shields.io/badge/MediaTek-MT7925%20Wi--Fi%207-orange)
[![License: MIT](https://img.shields.io/badge/license-MIT-green)](LICENSE)

**Get Wi-Fi working on Windows 10 with the MediaTek MT7925 (Wi-Fi 7) card.** ASUS and
MediaTek only publish a Windows 11 driver for it. This is a free, open-source installer
that puts **MediaTek's own Microsoft-signed Windows 10 driver** (`mtkwl6ex`) on the card,
with one double-click and no internet connection on the PC.

> **Confirmed working:** ASUS TUF GAMING B850-PLUS WIFI, card `PCI\VEN_14C3&DEV_7925&SUBSYS_60001A3B`,
> Windows 10 Pro 22H2 (build 19045), MediaTek driver 3.6.0.1441, November 2026.

Unofficial community project. Not affiliated with, endorsed by, or supported by ASUS,
MediaTek, AzureWave or Microsoft.

---

## Is this your problem?

- Device Manager shows **"Network Controller"** under *Other devices* with a yellow mark,
  **Code 28** ("The drivers for this device are not installed").
- Its Hardware ID starts with **`PCI\VEN_14C3&DEV_7925`** (`14C3` = MediaTek, `7925` = MT7925).
- The taskbar shows only Ethernet; `netsh wlan show drivers` says
  *"There is no wireless interface on the system."*
- On the ASUS support page, with **Windows 10 64-bit** selected, the only Wi-Fi driver is
  the **Realtek RTL8922AE** one, and the MediaTek package
  (`DRV_WiFi_MTK_MT7925_..._W11_64_...zip`) refuses to install or fails with Code 10/31/37.

Boards like the ASUS TUF GAMING B850-PLUS WIFI ship with **either** a Realtek RTL8922AE or a
MediaTek MT7925 card depending on revision. This project is for the **MediaTek** one.

To find your ID: Device Manager → *Network Controller* → Properties → Details →
*Hardware Ids*.

## Quick start

1. **Download the installer:** [latest release](https://github.com/danieliusbo/mt7925-windows-10-driver/releases/latest) →
   `MT7925-Win10-WiFi.zip`.
2. **Download MediaTek's Windows 10 driver** (free, from Microsoft; it can't be bundled
   for licensing reasons) on any computer:
   [Microsoft Update Catalog: VEN_14C3&DEV_7925](https://www.catalog.update.microsoft.com/Search.aspx?q=VEN_14C3%26DEV_7925)
   → **"MediaTek, Inc. Net Driver Update (3.6.0.1441)"** whose *Products* column says
   **Windows 10** (not Windows 11) → *Download* → the `.cab` link.
   Tested file: 12,000,421 bytes, SHA-256
   `a4160e011b361776cc57c7bfc4a2a0de6a1910be8cd64049938ab850ae2c9d1c`.
3. Extract the zip, put the `.cab` (as is, no need to unpack it) into its `driver` folder, and
   copy the folder to the PC (a USB stick is fine).
4. On the PC, double-click **`Install-MT7925-WiFi.bat`** and click **Yes** on the Windows
   prompt.
5. When it says **SUCCESS**, the Wi-Fi list opens. Pick your network.

If the installer can't attach the driver, it offers **Plan B**: type `Y`, press Enter at each
restart, sign in as usual, and it finishes by itself (see [How it works](#how-it-works)).

| Tool | When to use it |
|------|----------------|
| `Install-MT7925-WiFi.bat` | Normal install. Run this first. |
| `Install-PlanB-MT7925-WiFi.bat` | If the installer says it can't attach the driver. Two automatic restarts. |
| `Fix-MT7925-WiFi.bat` | Driver installed but no Wi-Fi in the taskbar. It fixes common causes and writes a report. |
| `Uninstall-MT7925-WiFi.bat` | Undo everything. |

## Why the official ASUS / MediaTek Windows 11 driver can't work on Windows 10

The ASUS package (`mtkwecx.sys` 5.7.0.6054) was checked byte by byte:

- **It is a WiFiCx driver.** It binds to the `WifiCx` and `NetAdapterCx` class extensions,
  which only exist in Windows 11.
- **It needs KMDF 1.33.** Its `WDF_BIND_INFO` asks for Kernel-Mode Driver Framework 1.33,
  and Windows 10 22H2 ships 1.31. Windows logs *"Drivers Bind Minor version is greater than
  the minor version of the currently Loaded KMDF library"*, and there is no KMDF 1.33
  redistributable for Windows 10.
- **Its INF only targets Windows 11** (`NTAMD64.10.0...22000` and `...25336`).
- **Editing it breaks Microsoft's signature**, and it still wouldn't load.

MediaTek's **Windows 10** driver for the same chip, `mtkwl6ex.sys` 3.6.0.1441, is a
different driver. It's an NDIS/WDI miniport, binds to **KMDF 1.15**, and has no WiFiCx
dependency. Microsoft publishes it on Windows Update, but its INF only lists four MT7925 cards
(`SUBSYS_792514C3`, `E123105B`, `E137105B`, `63731A3B`), and ASUS's AzureWave module
(`SUBSYS_60001A3B`) isn't one of them. That gap is what this installer closes.

## How it works

**Main installer: the driver stays 100% unmodified.**

1. It finds the MT7925 card and its exact Hardware IDs.
2. It finds MediaTek's Windows 10 package (the `.cab` in `driver\`, or one already in the
   Windows driver store) and checks that its catalog is signed by *Microsoft Windows Hardware
   Compatibility Publisher*. Anything else is refused.
3. It reads the INF and picks the closest settings profile for your card. That's the one
   ASUS's Windows 11 driver uses for your `SUBSYS`, if the Windows 10 INF has it, or one
   shared with a listed card; otherwise MediaTek's `MTK7925_DEFAULT` profile.
4. If the INF already lists the card, it installs it normally (`pnputil /add-driver /install`).
5. Otherwise it sets the device's class to *Network adapters*, builds a driver list from that
   one INF (including models hidden by `ExcludeFromSelect`), selects the profile and
   installs it in-process through the Net class installer. This is what Device Manager's
   **Have Disk** does. It tries three SetupAPI methods and checks after each that a real
   driver, not Windows' "NULL driver", actually landed.
6. It turns off Wi-Fi power-saving shutdown, makes sure *WLAN AutoConfig* is running, and
   reports **SUCCESS** only when Windows shows a real Wi-Fi interface.

**Plan B: only if Windows refuses step 5.** It adds your card's two Hardware IDs to the INF
next to the profile chosen above, rebuilds the catalog, signs it with a one-time
certificate made on your PC, and installs it in Windows **Test Mode**:

| Run | What happens |
|-----|--------------|
| 1 | Locks its working folder to administrators. Suspends BitLocker for 3 restarts so it won't ask for the recovery key. Turns Test Mode on and schedules itself to continue after you sign in. Restarts. |
| 2 | Verifies the original package signatures (catalog: Microsoft; `.sys`/`.dll`: MediaTek). Patches the INF, signs the catalog, **deletes the signing key**, installs and checks Wi-Fi. Turns Test Mode off. Restarts. |
| 3 | Checks Wi-Fi works with Test Mode off, then removes the scheduled task and turns BitLocker back on. |

`mtkwl6ex.sys` itself is never changed, so it keeps loading on its **own embedded
MediaTek/Microsoft signature** after Test Mode is off. Only the INF (the list of supported
cards) and the catalog differ.

Full technical write-up: **[docs/HOW-IT-WORKS.md](docs/HOW-IT-WORKS.md)**.

## Is it safe? Does it "bypass" Windows security?

Short answer: the main installer bypasses nothing, and Plan B uses Test Mode, a built-in
Windows option, for one restart.

- **Main installer:** no signature is broken or skipped. The driver binary, INF and catalog
  are exactly what Microsoft publishes. The only thing that's not routine is *which card*
  the driver is attached to, the same choice Device Manager offers with *Have Disk*. Secure
  Boot, test signing, BitLocker and Code Integrity are not touched.
- **Plan B:** turns on **Test Mode** (`bcdedit /set testsigning on`), Microsoft's
  documented mode for installing locally signed driver packages, for one restart, then turns
  it off again. It needs Secure Boot off. A self-signed public certificate stays in the
  machine's trusted stores so Windows can re-check the package later. Its private key is
  deleted right after the single signature, so nothing else can ever be signed with it.
- **The kernel driver is never patched.** Code Integrity still verifies MediaTek's signature
  on `mtkwl6ex.sys` at every boot.
- Everything is plain PowerShell and C# source, compiled on your PC when it runs, with no
  downloaded binaries. It needs no internet, collects no data and has no telemetry.

Details, threat model and what is left on your PC: **[SECURITY.md](SECURITY.md)**.

## What you get, and the limits

| | Windows 10 + this project | Windows 11 + ASUS driver |
|---|---|---|
| 2.4 GHz / 5 GHz Wi-Fi | ✅ Wi-Fi 6 (802.11ax) | ✅ |
| 6 GHz (Wi-Fi 6E) | ❌ (`BandSelectionNo6G` in MediaTek's Win10 INF) | ✅ |
| Wi-Fi 7 / MLO | ❌ | ✅ |
| Bluetooth | Separate USB device and driver, not handled here | ✅ |

Windows 10 no longer receives security updates. Upgrading to Windows 11 (free, and supported
by AM5 / B850 boards) is the long-term fix; this project is for people who need to stay on
Windows 10.

## Other boards and laptops with the MT7925

The installer reads the card's IDs and adapts, so it should also work on other MT7925 systems
running Windows 10. It carries ASUS's Windows 11 profile table for 26 subsystems:
`1A3B` AzureWave, `105B` Foxconn, `17AA` Lenovo, `103C` HP, `1EAC` Quectel, `14C3` MediaTek.
Only the board above is confirmed. Similar community fixes have worked on a Lenovo IdeaPad
Slim 3 15ARP10 (`E0FF17AA`) and an HP ProBook 4 G1a (`8C37103C`). Please open a
[compatibility report](https://github.com/danieliusbo/mt7925-windows-10-driver/issues/new/choose),
whether it worked or not.

## Troubleshooting

| You see | Do this |
|---------|---------|
| *No usable Windows 10 MediaTek driver package* | The `.cab` is missing or is a Windows 11 one. See Quick start step 2. |
| *Windows protected your PC* (SmartScreen) | *More info* → *Run anyway*, or right-click the zip → Properties → **Unblock** before extracting. |
| Installer finished, but no Wi-Fi in the taskbar | Run `Fix-MT7925-WiFi.bat`, then restart. Send `MT7925-Report-*.txt` if it persists (remove your MAC address and network names first). |
| *Could not attach the driver* | Type `Y` for Plan B, or run `Install-PlanB-MT7925-WiFi.bat`. |
| Plan B: *Secure Boot is ON* | BIOS (Del, F7) → Boot → Secure Boot → OS Type = **Other OS**. Run Plan B again. |
| Device Manager Code 10 / 31 after install | This driver version doesn't like the card revision. Try another Windows 10 `.cab` from the catalog, or upgrade to Windows 11. |
| Wi-Fi drops after a while | The installer already disables power-saving shutdown. Also try Power Options → *Wireless Adapter Settings* → Maximum Performance. |

Logs: next to the scripts and in `C:\ProgramData\MT7925-WiFi\`.

## FAQ

**Is there an official MediaTek MT7925 driver for Windows 10?**
Yes and no. MediaTek's Windows 10 driver (`mtkwl6ex`, 3.x versions) is on Microsoft Update
Catalog, but it only lists a few OEM cards and ASUS doesn't offer it. This project installs
that official driver on cards it doesn't list.

**Can I install the ASUS Windows 11 MediaTek driver on Windows 10?**
No. It needs WiFiCx and KMDF 1.33, which Windows 10 doesn't have (see
[above](#why-the-official-asus--mediatek-windows-11-driver-cant-work-on-windows-10)).

**Will Windows Update undo it?**
It shouldn't: no Windows 10 driver on Windows Update matches this card better, and the
package stays in the driver store. If an update ever removes it, run the installer again.

**Does it work offline?** Yes. Only the `.cab` download needs internet, and that can be done
on another computer.

**Windows 11?** Not needed. Install ASUS's package. The installer detects Windows 11 and tells
you so.

**Is the RTL8922AE (Realtek) version of the board affected?** No. ASUS has a Windows 10
Realtek driver.

## Development

```bash
dotnet run --project tests/EngineTests          # engine unit tests (C# 5, same as Windows PowerShell 5.1)
pwsh tests/run-all.ps1                          # syntax + mocked-Windows scenarios + Plan B stages
```

The real ASUS/MediaTek INFs aren't redistributable. Pass a folder with them to the engine tests
for the full suite: `dotnet run --project tests/EngineTests -- /path/to/fixtures`.

## Credits

- [Rozakos/mt7925-win10-wifi-fix](https://github.com/Rozakos/mt7925-win10-wifi-fix): first
  showed that `mtkwl6ex` runs this chip on Windows 10 (INF edit + test signing). Plan B follows
  the same idea, independently implemented and hardened (ACL lock-down, signature checks,
  BitLocker suspension, automatic resume).
- MediaTek for the driver, Microsoft for the Update Catalog.

## License

[MIT](LICENSE) for the code in this repository. The MediaTek driver is MediaTek's property and
isn't included. ASUS, TUF GAMING, MediaTek, Windows and other names are trademarks of their
owners.

<!-- Keywords: MT7925 Windows 10 driver, MediaTek Wi-Fi 7 MT7925 Wireless LAN Card Windows 10, ASUS TUF GAMING B850-PLUS WIFI Windows 10 WiFi driver, B850 WiFi driver Windows 10, PCI\VEN_14C3&DEV_7925, SUBSYS_60001A3B, mtkwl6ex, mtkwecx, Network Controller Code 28, MT7925 Code 10, AzureWave MT7925 -->
