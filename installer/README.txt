MediaTek MT7925 Wi-Fi on Windows 10 - installer
===============================================
For: ASUS TUF GAMING B850-PLUS WIFI (MediaTek MT7925 card), Windows 10 64-bit.
Unofficial. Not made or supported by ASUS or MediaTek.


WHAT IT DOES
------------
ASUS's MediaTek driver only runs on Windows 11: it is built on WiFiCx and
driver framework 1.33, and Windows 10 has neither. That cannot be fixed by
editing the driver.

MediaTek also has a separate Windows 10 driver for this chip ("mtkwl6ex",
published by Microsoft on Windows Update / Microsoft Update Catalog). This
installer puts that driver on your card WITHOUT changing a single byte of it,
so Microsoft's signature stays valid:

  - no test signing, no "Test Mode" watermark
  - no Secure Boot or BIOS changes, no BitLocker recovery-key risk
  - one Windows prompt only: "Do you want to allow this app to make changes?"

If the driver's list of supported cards includes yours, it installs normally.
If not, it is attached to your card the same way Device Manager's
"Have Disk" button does, which Windows allows for signed drivers.


HOW TO INSTALL (no internet needed)
-----------------------------------
  0. Make sure MediaTek's Windows 10 driver (.cab) is in the "driver" folder.
     If it is not, download it (free, from Microsoft) on any computer:
     https://www.catalog.update.microsoft.com/Search.aspx?q=VEN_14C3%26DEV_7925
     -> "MediaTek, Inc. Net Driver Update (3.6.0.1441)", Products "Windows 10"
     (not a "Windows 11" row) -> Download -> .cab. Put it in "driver" as is.
  1. Copy this folder or zip to the PC (USB stick is fine).
  2. Right-click the zip > Extract All... (anywhere, e.g. the Desktop).
  3. Open the extracted folder and double-click Install-MT7925-WiFi.bat.
     Click Yes when Windows asks "Do you want to allow this app to make
     changes to your device?" - that is the only question.
  4. Wait about a minute for "SUCCESS". The Wi-Fi network list opens by
     itself: pick your network and type its password.

If Windows shows a blue "Windows protected your PC" box (only happens if the
zip was downloaded through a browser on that PC): click "More info" >
"Run anyway", or right-click the zip > Properties > tick "Unblock" before
extracting.

A log file (Install-MT7925-*.log) is written next to the script.

Just want to see what it would do?  Open PowerShell as administrator in this
folder and run:
    powershell -ExecutionPolicy Bypass -File .\Install-MT7925-WiFi.ps1 -DryRun


WHAT IT CHANGES ON YOUR PC
--------------------------
  - Creates a System Restore point (if System Protection is on).
  - Removes ASUS's Windows 11 MediaTek driver package if it was installed
    (it can never run on Windows 10).
  - Adds MediaTek's Windows 10 driver package to Windows and installs it on
    the card.
  - Unticks "Allow the computer to turn off this device to save power" for
    the card (others saw Wi-Fi drop after a few minutes with it on).
    Use -KeepPowerSaving to skip this.
  - Makes sure the "WLAN AutoConfig" service is running.


UNDO
----
Double-click Uninstall-MT7925-WiFi.bat. Or use System Restore.


LIMITS - PLEASE READ
--------------------
  - Wi-Fi 6 only (2.4 and 5 GHz). Wi-Fi 6E/7 and 6 GHz need Windows 11.
  - Bluetooth on this card is a separate USB device with its own driver;
    this installer does not touch it.
  - Untested on this exact ASUS board. The Windows 10 driver may not list
    ASUS's card; in that case MediaTek's default settings for the chip are
    used. If it is unstable, upgrading to Windows 11 is the real fix.
  - Windows 10 no longer gets security updates.


DRIVER INSTALLED BUT NO WI-FI IN THE TASKBAR
--------------------------------------------
Double-click Fix-MT7925-WiFi.bat. It turns on the WLAN AutoConfig service,
the Wi-Fi adapter and the Wi-Fi radio if any of them is off, restarts the
card if needed, and saves MT7925-Report-<date>.txt in this folder.
If Wi-Fi still does not appear, copy that report to a USB stick and send it.

PLAN B - IF THE INSTALLER CANNOT ATTACH THE DRIVER
--------------------------------------------------
Some cards (including ASUS's SUBSYS_60001A3B) are not in the driver's list,
and Windows may refuse to attach the unmodified driver. The installer then
offers Plan B; you can also double-click Install-PlanB-MT7925-WiFi.bat.

Plan B adds your card to the driver's list (the .sys driver file itself is
not changed), signs the edited package with a certificate made on this PC,
and installs it in Windows Test Mode. It runs by itself:
  1. Suspends BitLocker for 3 restarts, turns Test Mode on, restarts.
  2. After you sign in: installs the driver, turns Test Mode off, restarts.
  3. After you sign in: checks Wi-Fi, cleans up, turns BitLocker back on.
Just press Enter when it asks to restart, and sign in as usual.
Needs Secure Boot off (it already is on this PC).
Log: C:\ProgramData\MT7925-WiFi\PlanB-*.log

IF THE INSTALLER FAILS
----------------------
Look at the last lines on screen / in the log:

  "No usable Windows 10 MediaTek driver package"  -> the .cab in "driver" is
      missing or is a Windows 11 one. Get a "Windows 10" "MediaTek, Inc. Net
      Driver Update" from
      https://www.catalog.update.microsoft.com/Search.aspx?q=VEN_14C3%26DEV_7925
  "Binding failed"  -> try by hand: Device Manager > Network Controller >
      Update driver > Browse my computer > Let me pick > Network adapters >
      Have Disk > Browse to mtkwl6ex.inf (in %TEMP%\MT7925-Win10-WiFi) >
      pick "MediaTek Wi-Fi 7 MT7925 Wireless LAN Card" > Yes to the warning.
      (If no model is listed, the INF hides them; the script is then the
      only automatic way.)
  Device Manager error Code 10 / 31 after install  -> this driver version
      does not work with this card revision. Try another Windows 10 version
      from the catalog (put that .cab in "driver" instead), or install
      Windows 11.

When asking for help, include the log file and the card's Hardware IDs
(Device Manager > card > Properties > Details > Hardware Ids).


FILES
-----
  Install-MT7925-WiFi.bat     double-click to install
  Install-MT7925-WiFi.ps1     the installer
  Fix-MT7925-WiFi.bat         if Wi-Fi does not appear: fixes + report
  Install-PlanB-MT7925-WiFi.bat  Plan B (see above)
  Uninstall-MT7925-WiFi.bat   double-click to undo
  Uninstall-MT7925-WiFi.ps1
  engine\MT7925Core.cs        INF reader + driver binding (C#, compiled on the fly)
  driver\                     MediaTek's signed Windows 10 driver .cab goes here
                              (tested: 3.6.0.1441, SHA-256
                              a4160e011b361776cc57c7bfc4a2a0de6a1910be8cd64049938ab850ae2c9d1c).
                              To try another version, replace the .cab.
