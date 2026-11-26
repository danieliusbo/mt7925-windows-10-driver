# Security

This project installs a kernel-mode driver, so here is exactly what it trusts, what it
changes and what it leaves behind.

## Trust model

- **Code you run:** plain-text PowerShell and C# (`engine/MT7925Core.cs`, compiled locally by
  `Add-Type`). The repository contains no binaries and the scripts download nothing.
- **Driver you install:** MediaTek's `mtkwl6ex` package from Microsoft Update Catalog, which
  you download yourself. The scripts refuse any package whose catalog isn't validly signed by
  **Microsoft Windows Hardware Compatibility Publisher**. Plan B also requires valid
  MediaTek/Microsoft signatures on the `.sys` and `.dll` before it changes anything. Check
  your download against the SHA-256 in the README.
- **Privileges:** administrator (one UAC prompt), needed to install drivers.

## Main installer (`Install-MT7925-WiFi.bat`)

| Changes | Reversible by |
|---|---|
| System Restore point (if System Protection is on) | n/a |
| Removes staged ASUS Windows 11 `mtkwecx` packages (they can't run on Windows 10) | reinstall ASUS package |
| Adds the unmodified `mtkwl6ex` package to the driver store and installs it on the card | `Uninstall-MT7925-WiFi.bat` |
| Sets the card's device class to *Net* | uninstall |
| `PnPCapabilities = 24` on the card (no power-saving shutdown) | uninstall (key is removed with the driver) |
| WLAN AutoConfig set to Automatic and started | Services |
| Logs in the script folder and `C:\ProgramData\MT7925-WiFi` | delete |

No signature is modified, and Secure Boot, test signing, BitLocker and Code Integrity are
untouched.

## Plan B (`Install-PlanB-MT7925-WiFi.bat`)

Plan B **does** lower a protection temporarily, and says so before doing it:

- **Test Mode** (`testsigning on`) is on for one boot (two if the driver turns out to need
  it; you're told if so). While it's on, Windows accepts locally signed driver packages.
  It needs Secure Boot to be off.
- **BitLocker** protectors are suspended for at most 3 restarts so the boot-configuration
  change doesn't trigger recovery. Plan B resumes them at the end, and Windows does so by
  itself after 3 restarts regardless.
- **Local certificate:** `CN=MT7925 Wi-Fi local driver signing` is created **non-exportable**,
  used for exactly one catalog signature, then its private key is deleted. Its public part
  stays in `LocalMachine\Root` and `TrustedPublisher` so Windows can re-verify the installed
  package later. A public certificate without its key can't sign anything.
  `Uninstall-MT7925-WiFi.bat` removes it.
- **The kernel driver binary is never modified.** `mtkwl6ex.sys` loads on its own embedded
  signature, checked by Code Integrity at every boot, also with Test Mode off.
- **Working folder ACL:** Plan B runs files from `C:\ProgramData\MT7925-WiFi` as administrator
  across restarts and signs the package it finds there. By default any user may create files
  in `ProgramData`, so a standard user could otherwise plant a package that Plan B would sign
  and install. Plan B therefore resets the folder's ACL to **Administrators + SYSTEM only**
  (by SID, so it works on any Windows language) before writing anything.
- **Scheduled task** `MT7925-WiFi-PlanB` (at your logon, highest privileges) exists only
  between restarts and is removed when Plan B finishes or fails.

## Reports

`Fix-MT7925-WiFi.bat` writes `MT7925-Report-*.txt`: hardware IDs, driver state, adapters,
`netsh wlan` output, recent driver-related event-log entries and the matching
`setupapi.dev.log` section. It can contain your **Wi-Fi MAC address and network names
(SSIDs)**. Remove them before posting a report publicly. Nothing is sent anywhere.

## Reporting a vulnerability

Please use GitHub's **private vulnerability reporting** (Security tab → *Report a
vulnerability*) rather than a public issue.
