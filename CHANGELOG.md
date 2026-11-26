# Changelog

## 1.0.0 - 2026-11-26

First public release. Confirmed on ASUS TUF GAMING B850-PLUS WIFI
(`SUBSYS_60001A3B`), Windows 10 22H2 (19045), MediaTek `mtkwl6ex` 3.6.0.1441.

- Installer: finds the card and MediaTek's Windows 10 package (.cab, .zip, folder or driver
  store), requires a Microsoft-signed catalog, picks the closest profile and attaches the
  unmodified driver. Three SetupAPI methods, each verified, so the NULL driver is caught.
- Plan B: INF edit plus local catalog signing in Test Mode, across two automatic restarts,
  with BitLocker suspension, an admin-only working folder, original-signature checks and
  automatic clean-up.
- Fix & diagnose tool, and an uninstaller that also removes Plan B leftovers.
- Tests: C# 5 engine tests, plus mocked-Windows scenarios for the installer and all Plan B
  stages, run in CI.
