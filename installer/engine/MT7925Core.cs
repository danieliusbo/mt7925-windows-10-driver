// MT7925Core.cs - engine for the MediaTek MT7925 Wi-Fi-on-Windows-10 installer.
//
// Loaded by Install-MT7925-WiFi.ps1 through Add-Type. Windows PowerShell 5.1
// compiles it with the .NET Framework C# compiler, so this file sticks to
// C# 5 (no string interpolation, no ?. operator, no out var) and avoids LINQ.
//
// The approach: MediaTek's Windows 10 driver (mtkwl6ex, an NDIS miniport with
// no KMDF 1.33 / WiFiCx dependency) is installed UNMODIFIED, so its Microsoft
// signature stays valid. Because its INF may not list this board's PCI
// subsystem ID, the driver is bound to the device the same way Device
// Manager's "Have Disk" does: build a driver list from that one INF
// (including models hidden by ExcludeFromSelect), select the MT7925 model and
// install it on the device. No INF edit, no re-signing, no test signing.

using System;
using System.Collections.Generic;
using System.ComponentModel;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;
using System.Text.RegularExpressions;

namespace MT7925Fix
{
    // ------------------------------------------------------------------
    // INF model
    // ------------------------------------------------------------------
    public class InfModel
    {
        public string Manufacturer;     // e.g. MediaTek
        public string ModelsSection;    // e.g. MediaTek.NTAMD64.10.0...16299
        public string Description;      // resolved %string%
        public string InstallSection;   // e.g. MTK7925_DEFAULT.ndi
        public string HardwareId;       // first id on the line (may be empty)
        public List<string> CompatibleIds = new List<string>();

        public override string ToString()
        {
            return Description + " = " + InstallSection + ", " + HardwareId;
        }
    }

    public class InfInfo
    {
        public string Path;
        public string Class;
        public string ClassGuid;
        public string Provider;
        public string CatalogFile;
        public string DriverDate;
        public Version DriverVersion = new Version(0, 0);
        public bool ExcludeFromSelectAll;
        // Models from the decorated sections Windows would read on this OS build.
        public List<InfModel> Models = new List<InfModel>();
        // Every models section the [Manufacturer] block names (for diagnostics).
        public List<string> AllModelsSections = new List<string>();
        public List<string> ApplicableModelsSections = new List<string>();
        public Dictionary<string, List<string>> Sections =
            new Dictionary<string, List<string>>(StringComparer.OrdinalIgnoreCase);

        public bool HasSection(string name) { return Sections.ContainsKey(name); }
    }

    public static class Inf
    {
        // Strip a ';' comment that is not inside double quotes.
        static string StripComment(string line)
        {
            bool q = false;
            for (int i = 0; i < line.Length; i++)
            {
                char c = line[i];
                if (c == '"') q = !q;
                else if (c == ';' && !q) return line.Substring(0, i);
            }
            return line;
        }

        // Split on commas outside quotes, trim each field.
        public static List<string> SplitFields(string s)
        {
            List<string> r = new List<string>();
            StringBuilder cur = new StringBuilder();
            bool q = false;
            foreach (char c in s)
            {
                if (c == '"') { q = !q; cur.Append(c); }
                else if (c == ',' && !q) { r.Add(cur.ToString().Trim()); cur.Length = 0; }
                else cur.Append(c);
            }
            r.Add(cur.ToString().Trim());
            return r;
        }

        static string Unquote(string s)
        {
            s = s.Trim();
            if (s.Length >= 2 && s[0] == '"' && s[s.Length - 1] == '"') s = s.Substring(1, s.Length - 2);
            return s;
        }

        public static Dictionary<string, List<string>> ReadSections(string text)
        {
            Dictionary<string, List<string>> sections =
                new Dictionary<string, List<string>>(StringComparer.OrdinalIgnoreCase);
            List<string> cur = null;
            string pending = "";
            string[] raw = text.Replace("\r\n", "\n").Replace('\r', '\n').Split('\n');
            foreach (string r0 in raw)
            {
                string l = StripComment(r0).TrimEnd();
                if (l.EndsWith("\\")) { pending += l.Substring(0, l.Length - 1); continue; }
                l = (pending + l).Trim();
                pending = "";
                if (l.Length == 0) continue;
                if (l[0] == '[')
                {
                    int e = l.IndexOf(']');
                    string name = (e > 0 ? l.Substring(1, e - 1) : l.Substring(1)).Trim();
                    if (!sections.TryGetValue(name, out cur))
                    {
                        cur = new List<string>();
                        sections[name] = cur;   // duplicate sections are merged, like SetupAPI does
                    }
                    continue;
                }
                if (cur != null) cur.Add(l);
            }
            return sections;
        }

        // Splits "key = value" (key may be %token%); returns false if no '='.
        static bool KeyValue(string line, out string key, out string value)
        {
            int i = line.IndexOf('=');
            if (i < 0) { key = null; value = line.Trim(); return false; }
            key = line.Substring(0, i).Trim();
            value = line.Substring(i + 1).Trim();
            return true;
        }

        static Dictionary<string, string> ReadStrings(Dictionary<string, List<string>> sections)
        {
            Dictionary<string, string> d = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
            // Localized first so the neutral [Strings] section wins where both define a token.
            string[] order = { "Strings.0409", "Strings" };
            foreach (string sec in order)
            {
                List<string> lines;
                if (!sections.TryGetValue(sec, out lines)) continue;
                foreach (string l in lines)
                {
                    string k, v;
                    if (KeyValue(l, out k, out v)) d[k] = Unquote(v);
                }
            }
            return d;
        }

        public static string Resolve(string s, Dictionary<string, string> strings)
        {
            if (s == null) return null;
            return Regex.Replace(s, "%([^%]+)%", delegate (Match m)
            {
                string v;
                return strings.TryGetValue(m.Groups[1].Value, out v) ? v : m.Value;
            });
        }

        // Is a [Manufacturer] decoration ("NTamd64.10.0...16299") valid on this OS?
        // Returns a score (higher = more specific) or -1 if not applicable.
        // Format: NT[Arch][.[Major][.[Minor][.[ProductType][.[SuiteMask][.[Build]]]]]]
        public static long DecorationScore(string decoration, int osMajor, int osMinor, int osBuild, string arch)
        {
            string[] p = decoration.Split('.');
            string head = p[0].Trim();
            if (!head.StartsWith("NT", StringComparison.OrdinalIgnoreCase)) return -1;
            string a = head.Substring(2);
            if (a.Length > 0 && !a.Equals(arch, StringComparison.OrdinalIgnoreCase)) return -1;

            int major = 0, minor = 0, build = 0, productType = 0;
            if (p.Length > 1 && p[1].Trim().Length > 0 && !int.TryParse(p[1].Trim(), out major)) return -1;
            if (p.Length > 2 && p[2].Trim().Length > 0 && !int.TryParse(p[2].Trim(), out minor)) return -1;
            if (p.Length > 3 && p[3].Trim().Length > 0)
            {
                string t = p[3].Trim();
                if (t.StartsWith("0x", StringComparison.OrdinalIgnoreCase)) t = t.Substring(2);
                if (!int.TryParse(t, System.Globalization.NumberStyles.HexNumber, null, out productType)) return -1;
            }
            if (p.Length > 5 && p[5].Trim().Length > 0 && !int.TryParse(p[5].Trim(), out build)) return -1;

            if (major > osMajor) return -1;
            if (major == osMajor && minor > osMinor) return -1;
            if (build > osBuild) return -1;
            if (productType != 0 && productType != 1) return -1;   // 1 = workstation (client)

            // +1 so a bare "NTamd64" (score 1) beats the undecorated section (score 0).
            return 1 + ((long)major << 40) + ((long)minor << 32) + build + (a.Length > 0 ? 1 : 0);
        }

        public static InfInfo Parse(string text, string path, int osBuild)
        {
            InfInfo info = new InfInfo();
            info.Path = path;
            info.Sections = ReadSections(text);
            Dictionary<string, string> strings = ReadStrings(info.Sections);

            List<string> ver;
            if (info.Sections.TryGetValue("Version", out ver))
            {
                foreach (string l in ver)
                {
                    string k, v;
                    if (!KeyValue(l, out k, out v)) continue;
                    if (k.Equals("Class", StringComparison.OrdinalIgnoreCase)) info.Class = Unquote(v);
                    else if (k.Equals("ClassGuid", StringComparison.OrdinalIgnoreCase)) info.ClassGuid = Unquote(v);
                    else if (k.Equals("Provider", StringComparison.OrdinalIgnoreCase)) info.Provider = Resolve(Unquote(v), strings);
                    else if (k.Equals("CatalogFile", StringComparison.OrdinalIgnoreCase) ||
                             (info.CatalogFile == null && k.Equals("CatalogFile.NTamd64", StringComparison.OrdinalIgnoreCase)))
                        info.CatalogFile = Unquote(v);
                    else if (k.Equals("DriverVer", StringComparison.OrdinalIgnoreCase))
                    {
                        List<string> f = SplitFields(v);
                        info.DriverDate = f[0];
                        if (f.Count > 1)
                        {
                            Version pv;
                            if (Version.TryParse(f[1], out pv)) info.DriverVersion = pv;
                        }
                    }
                }
            }

            List<string> cf;
            if (info.Sections.TryGetValue("ControlFlags", out cf))
            {
                foreach (string l in cf)
                {
                    string k, v;
                    if (KeyValue(l, out k, out v) && k.Equals("ExcludeFromSelect", StringComparison.OrdinalIgnoreCase)
                        && v.Trim() == "*") info.ExcludeFromSelectAll = true;
                }
            }

            List<string> mfg;
            if (!info.Sections.TryGetValue("Manufacturer", out mfg)) return info;
            foreach (string l in mfg)
            {
                string k, v;
                KeyValue(l, out k, out v);
                List<string> f = SplitFields(v);
                string baseName = Unquote(f[0]);
                if (baseName.Length == 0) continue;

                string best = null; long bestScore = -1;
                if (info.Sections.ContainsKey(baseName)) { best = baseName; bestScore = 0; }
                for (int i = 1; i < f.Count; i++)
                {
                    string dec = f[i].Trim();
                    if (dec.Length == 0) continue;
                    string name = baseName + "." + dec;
                    info.AllModelsSections.Add(name);
                    long sc = DecorationScore(dec, 10, 0, osBuild, "amd64");
                    if (sc > bestScore && info.Sections.ContainsKey(name)) { best = name; bestScore = sc; }
                }
                if (best == null) continue;
                info.ApplicableModelsSections.Add(best);

                foreach (string ml in info.Sections[best])
                {
                    string mk, mv;
                    if (!KeyValue(ml, out mk, out mv)) continue;
                    List<string> mf = SplitFields(mv);
                    InfModel m = new InfModel();
                    m.Manufacturer = baseName;
                    m.ModelsSection = best;
                    m.Description = Unquote(Resolve(mk, strings));
                    m.InstallSection = mf[0];
                    m.HardwareId = mf.Count > 1 ? mf[1] : "";
                    for (int i = 2; i < mf.Count; i++) if (mf[i].Length > 0) m.CompatibleIds.Add(mf[i]);
                    info.Models.Add(m);
                }
            }
            return info;
        }

        public static InfInfo ParseFile(string path, int osBuild)
        {
            // ReadAllText honours the BOM (INFs are UTF-16 LE, UTF-8 or ANSI).
            return Parse(File.ReadAllText(path), path, osBuild);
        }
    }

    // ------------------------------------------------------------------
    // Which model to install, and how
    // ------------------------------------------------------------------
    public class Plan
    {
        public string Mode;      // "Exact" | "Forced" | "None"
        public InfModel Model;
        public string Reason;
    }

    public static class Planner
    {
        public const string Ven = "14C3";
        public const string Dev = "7925";

        // PCI subsystem -> install section, copied from ASUS's Windows 11
        // package (mtkwecx.inf 5.7.0.6054). Used to give a card the same
        // tuning profile it would get on Windows 11 when the Windows 10 INF
        // has a section of that name.
        public static readonly Dictionary<string, string> Win11Sections =
            new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase)
        {
            { "60001A3B", "MTK7925_MODE5.ndi" },
            { "60011A3B", "MTK7925_MODE4.ndi" },
            { "60021A3B", "MTK7925_DEFAULT.ndi" },
            { "60031A3B", "MTK7925_MODE2.ndi" },
            { "60041A3B", "MTK7925_MODE2.ndi" },
            { "63701A3B", "MTK7925_MODE5.ndi" },
            { "63721A3B", "MTK7925_MODE4.ndi" },
            { "63731A3B", "MTK7925_MODE6.ndi" },
            { "63741A3B", "MTK7925_DEFAULT.ndi" },
            { "792514C3", "MTK7925_DEFAULT.ndi" },
            { "80051EAC", "MTK7925_DEFAULT.ndi" },
            { "80061EAC", "MTK7925_DEFAULT.ndi" },
            { "8C37103C", "MTK7925_MODE7.ndi" },
            { "8C38103C", "MTK7925_MODE7.ndi" },
            { "8C94103C", "MTK7925_MODE7.ndi" },
            { "E02517AA", "MTK7925_MODE8.ndi" },
            { "E0FF17AA", "MTK7925_MODE1.ndi" },
            { "E102105B", "MTK7925_DEFAULT.ndi" },
            { "E10C105B", "MTK7925_MODE5.ndi" },
            { "E112105B", "MTK7925_DEFAULT.ndi" },
            { "E123105B", "MTK7925_MODE6.ndi" },
            { "E135105B", "MTK7925_DEFAULT.ndi" },
            { "E137105B", "MTK7925_MODE6.ndi" },
            { "E138105B", "MTK7925_DEFAULT.ndi" },
            { "E139105B", "MTK7925_DEFAULT.ndi" },
            { "E13A105B", "MTK7925_DEFAULT.ndi" },
        };

        public static bool IsMt7925Id(string id)
        {
            return id != null &&
                   id.IndexOf("VEN_" + Ven + "&DEV_" + Dev, StringComparison.OrdinalIgnoreCase) >= 0;
        }

        public static string SubsysOf(string[] ids)
        {
            if (ids == null) return null;
            foreach (string id in ids)
            {
                Match m = Regex.Match(id ?? "", "SUBSYS_([0-9A-Fa-f]{8})");
                if (m.Success) return m.Groups[1].Value.ToUpperInvariant();
            }
            return null;
        }

        public static List<InfModel> Mt7925Models(InfInfo inf)
        {
            List<InfModel> r = new List<InfModel>();
            foreach (InfModel m in inf.Models)
            {
                if (IsMt7925Id(m.HardwareId)) { r.Add(m); continue; }
                foreach (string c in m.CompatibleIds) if (IsMt7925Id(c)) { r.Add(m); break; }
            }
            return r;
        }

        static InfModel FirstWithSection(List<InfModel> models, string section)
        {
            if (string.IsNullOrEmpty(section)) return null;
            foreach (InfModel m in models)
                if (m.InstallSection.Equals(section, StringComparison.OrdinalIgnoreCase)) return m;
            return null;
        }

        public static Plan Choose(InfInfo inf, string[] deviceHardwareIds, string[] deviceCompatibleIds)
        {
            Plan p = new Plan();
            List<InfModel> mt = Mt7925Models(inf);
            if (mt.Count == 0)
            {
                p.Mode = "None";
                p.Reason = "the INF lists no PCI\\VEN_14C3&DEV_7925 model for this Windows version";
                return p;
            }

            // 1. Plain match: Windows would install this on its own.
            List<string> devIds = new List<string>();
            if (deviceHardwareIds != null) devIds.AddRange(deviceHardwareIds);
            if (deviceCompatibleIds != null) devIds.AddRange(deviceCompatibleIds);
            foreach (string id in devIds)
            {
                foreach (InfModel m in inf.Models)
                {
                    bool hit = m.HardwareId.Equals(id, StringComparison.OrdinalIgnoreCase);
                    if (!hit) foreach (string c in m.CompatibleIds)
                        if (c.Equals(id, StringComparison.OrdinalIgnoreCase)) { hit = true; break; }
                    if (hit)
                    {
                        p.Mode = "Exact"; p.Model = m;
                        p.Reason = "the INF already lists this device (" + id + ")";
                        return p;
                    }
                }
            }

            // 2. Forced bind: pick the closest profile.
            p.Mode = "Forced";
            string subsys = SubsysOf(deviceHardwareIds);
            string win11;
            if (subsys != null && Win11Sections.TryGetValue(subsys, out win11))
            {
                InfModel m = FirstWithSection(mt, win11);
                if (m != null)
                {
                    p.Model = m;
                    p.Reason = "same profile (" + win11 + ") ASUS's Windows 11 driver uses for SUBSYS_" + subsys;
                    return p;
                }
                // Profile names differ between the two INFs (Win11 MODE6 cards are
                // Win10 MODE1), so look for a listed card that shares our Win11 profile.
                foreach (InfModel sib in mt)
                {
                    string sibSubsys = SubsysOf(new string[] { sib.HardwareId });
                    string sibWin11;
                    if (sibSubsys != null && Win11Sections.TryGetValue(sibSubsys, out sibWin11) &&
                        sibWin11.Equals(win11, StringComparison.OrdinalIgnoreCase))
                    {
                        p.Model = sib;
                        p.Reason = "SUBSYS_" + sibSubsys + " shares this card's Windows 11 profile (" + win11 +
                                   ") and uses " + sib.InstallSection + " on Windows 10";
                        return p;
                    }
                }
            }
            InfModel d = FirstWithSection(mt, "MTK7925_DEFAULT.ndi");
            if (d != null) { p.Model = d; p.Reason = "MediaTek's default MT7925 profile"; return p; }

            foreach (InfModel m in mt)
                if (m.HardwareId.EndsWith("SUBSYS_792514C3", StringComparison.OrdinalIgnoreCase) ||
                    m.HardwareId.IndexOf("SUBSYS_792514C3&", StringComparison.OrdinalIgnoreCase) >= 0)
                { p.Model = m; p.Reason = "the MediaTek reference card's profile (SUBSYS_792514C3)"; return p; }

            // Most common install section among the MT7925 models.
            Dictionary<string, int> count = new Dictionary<string, int>(StringComparer.OrdinalIgnoreCase);
            string top = null;
            foreach (InfModel m in mt)
            {
                int c; count.TryGetValue(m.InstallSection, out c); count[m.InstallSection] = ++c;
                if (top == null || c > count[top]) top = m.InstallSection;
            }
            p.Model = FirstWithSection(mt, top);
            p.Reason = "the profile most MT7925 cards in this INF use (" + top + ")";
            return p;
        }
    }

    // ------------------------------------------------------------------
    // Plan B: add this card's IDs to the INF next to an existing model line
    // ------------------------------------------------------------------
    public static class InfPatch
    {
        // For every models line whose hardware ID equals anchorHwid, inserts a
        // copy right after it for each id in newIds. Returns the new text and
        // sets 'added' to the number of lines inserted (0 = anchor not found).
        public static string AddIds(string text, string anchorHwid, string[] newIds, out int added)
        {
            added = 0;
            string nl = text.Contains("\r\n") ? "\r\n" : "\n";
            string[] lines = text.Replace("\r\n", "\n").Split('\n');
            StringBuilder sb = new StringBuilder();
            HashSet<string> present = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            foreach (string l in lines)
            {
                int eq = l.IndexOf('=');
                if (eq < 0 || l.TrimStart().StartsWith(";")) continue;
                List<string> f = Inf.SplitFields(l.Substring(eq + 1));
                if (f.Count > 1) present.Add(f[1]);
            }
            for (int i = 0; i < lines.Length; i++)
            {
                string l = lines[i];
                sb.Append(l);
                if (i < lines.Length - 1) sb.Append(nl);
                int eq = l.IndexOf('=');
                if (eq < 0 || l.TrimStart().StartsWith(";")) continue;
                List<string> f = Inf.SplitFields(l.Substring(eq + 1));
                if (f.Count < 2 || !f[1].Equals(anchorHwid, StringComparison.OrdinalIgnoreCase)) continue;
                int at = l.IndexOf(f[1], eq, StringComparison.Ordinal);
                foreach (string id in newIds)
                {
                    if (string.IsNullOrEmpty(id) || present.Contains(id)) continue;
                    sb.Append(l.Substring(0, at) + id + l.Substring(at + f[1].Length));
                    sb.Append(nl);
                    added++;
                }
            }
            return sb.ToString();
        }
    }

    // ------------------------------------------------------------------
    // SetupAPI: bind a driver-store INF model to a device ("Have Disk")
    // ------------------------------------------------------------------
    public class BindResult
    {
        public bool Success;
        public bool RebootRequired;
        public string Method;
        public string Log;
    }

    public static class Binder
    {
        const int SPDIT_CLASSDRIVER = 1;
        const int SPDRP_CLASSGUID = 0x8;
        const int DIF_INSTALLDEVICE = 0x02;
        const int DIF_INSTALLDEVICEFILES = 0x15;
        const int DIF_ALLOW_INSTALL = 0x18;
        const int DIF_INSTALLINTERFACES = 0x20;
        const int DIF_REGISTER_COINSTALLERS = 0x22;
        const int DI_NEEDRESTART = 0x00000080;
        const int DI_NEEDREBOOT = 0x00000100;
        const int DI_NOFILECOPY = 0x01000000;
        const int DI_ENUMSINGLEINF = 0x00010000;
        const int DI_QUIETINSTALL = 0x00800000;
        const int DI_FLAGSEX_ALLOWEXCLUDEDDRVS = 0x00000800;
        const int DIIDFLAG_NOFINISHINSTALLUI = 0x00000004;
        const int ERROR_DI_DO_DEFAULT = unchecked((int)0xE000020E);
        static readonly IntPtr INVALID_HANDLE_VALUE = new IntPtr(-1);
        public const string NetClassGuid = "{4d36e972-e325-11ce-bfc1-08002be10318}";

        // In the order the installer tries them. "ClassInstaller" and
        // "InstallSelectedDriver" run the install inside this process with the
        // driver chosen here; "DiInstallDevice" hands it to the PnP service,
        // which re-picks a driver from the card's own IDs (and on an unlisted
        // card installs the NULL driver).
        public static readonly string[] Methods = { "ClassInstaller", "InstallSelectedDriver", "DiInstallDevice" };

        [StructLayout(LayoutKind.Sequential)]
        struct SP_DEVINFO_DATA
        {
            public int cbSize;
            public Guid ClassGuid;
            public int DevInst;
            public IntPtr Reserved;
        }

        [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
        struct SP_DEVINSTALL_PARAMS
        {
            public int cbSize;
            public int Flags;
            public int FlagsEx;
            public IntPtr hwndParent;
            public IntPtr InstallMsgHandler;
            public IntPtr InstallMsgHandlerContext;
            public IntPtr FileQueue;
            public UIntPtr ClassInstallReserved;
            public int Reserved;
            [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 260)]
            public string DriverPath;
        }

        [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
        struct SP_DRVINFO_DATA
        {
            public int cbSize;
            public int DriverType;
            public UIntPtr Reserved;
            [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 256)] public string Description;
            [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 256)] public string MfgName;
            [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 256)] public string ProviderName;
            public System.Runtime.InteropServices.ComTypes.FILETIME DriverDate;
            public ulong DriverVersion;
        }

        [DllImport("setupapi.dll", SetLastError = true)]
        static extern IntPtr SetupDiCreateDeviceInfoList(IntPtr classGuid, IntPtr hwndParent);
        [DllImport("setupapi.dll", SetLastError = true)]
        static extern bool SetupDiDestroyDeviceInfoList(IntPtr set);
        [DllImport("setupapi.dll", SetLastError = true, CharSet = CharSet.Unicode, EntryPoint = "SetupDiOpenDeviceInfoW")]
        static extern bool SetupDiOpenDeviceInfo(IntPtr set, string instanceId, IntPtr hwnd, int flags, ref SP_DEVINFO_DATA did);
        [DllImport("setupapi.dll", SetLastError = true, CharSet = CharSet.Unicode, EntryPoint = "SetupDiGetDeviceInstallParamsW")]
        static extern bool SetupDiGetDeviceInstallParams(IntPtr set, ref SP_DEVINFO_DATA did, ref SP_DEVINSTALL_PARAMS p);
        [DllImport("setupapi.dll", SetLastError = true, CharSet = CharSet.Unicode, EntryPoint = "SetupDiSetDeviceInstallParamsW")]
        static extern bool SetupDiSetDeviceInstallParams(IntPtr set, ref SP_DEVINFO_DATA did, ref SP_DEVINSTALL_PARAMS p);
        [DllImport("setupapi.dll", SetLastError = true)]
        static extern bool SetupDiBuildDriverInfoList(IntPtr set, ref SP_DEVINFO_DATA did, int type);
        [DllImport("setupapi.dll", SetLastError = true, CharSet = CharSet.Unicode, EntryPoint = "SetupDiEnumDriverInfoW")]
        static extern bool SetupDiEnumDriverInfo(IntPtr set, ref SP_DEVINFO_DATA did, int type, int index, ref SP_DRVINFO_DATA drv);
        [DllImport("setupapi.dll", SetLastError = true, CharSet = CharSet.Unicode, EntryPoint = "SetupDiGetDriverInfoDetailW")]
        static extern bool SetupDiGetDriverInfoDetail(IntPtr set, ref SP_DEVINFO_DATA did, ref SP_DRVINFO_DATA drv,
                                                      IntPtr detail, int size, out int required);
        [DllImport("setupapi.dll", SetLastError = true, CharSet = CharSet.Unicode, EntryPoint = "SetupDiSetSelectedDriverW")]
        static extern bool SetupDiSetSelectedDriver(IntPtr set, ref SP_DEVINFO_DATA did, ref SP_DRVINFO_DATA drv);
        [DllImport("setupapi.dll", SetLastError = true)]
        static extern bool SetupDiSetSelectedDevice(IntPtr set, ref SP_DEVINFO_DATA did);
        [DllImport("setupapi.dll", SetLastError = true, CharSet = CharSet.Unicode, EntryPoint = "SetupDiSetDeviceRegistryPropertyW")]
        static extern bool SetupDiSetDeviceRegistryProperty(IntPtr set, ref SP_DEVINFO_DATA did, int property, byte[] buf, int size);
        [DllImport("setupapi.dll", SetLastError = true)]
        static extern bool SetupDiCallClassInstaller(int dif, IntPtr set, ref SP_DEVINFO_DATA did);
        [DllImport("newdev.dll", SetLastError = true, CharSet = CharSet.Unicode)]
        static extern bool DiInstallDevice(IntPtr hwnd, IntPtr set, ref SP_DEVINFO_DATA did, ref SP_DRVINFO_DATA drv,
                                           int flags, out int needReboot);
        [DllImport("newdev.dll", SetLastError = true, CharSet = CharSet.Unicode)]
        static extern bool InstallSelectedDriver(IntPtr hwnd, IntPtr set, string reserved, bool backup, out int reboot);

        // Marshalled struct sizes must equal the native x64 ones, or SetupAPI
        // rejects the calls (ERROR_INVALID_USER_BUFFER). Returns "" when correct.
        public static string SelfCheck()
        {
            if (IntPtr.Size != 8) return "not a 64-bit process";
            string e = "";
            int a = Marshal.SizeOf(typeof(SP_DEVINFO_DATA));
            int b = Marshal.SizeOf(typeof(SP_DEVINSTALL_PARAMS));
            int c = Marshal.SizeOf(typeof(SP_DRVINFO_DATA));
            if (a != 32) e += "SP_DEVINFO_DATA=" + a + " (want 32) ";
            if (b != 584) e += "SP_DEVINSTALL_PARAMS_W=" + b + " (want 584) ";
            if (c != 1568) e += "SP_DRVINFO_DATA_V2_W=" + c + " (want 1568) ";
            return e;
        }

        static string Err(int code) { return "0x" + code.ToString("X8") + " " + new Win32Exception(code).Message; }

        // Size of the fixed part of SP_DRVINFO_DETAIL_DATA_W, and its field offsets.
        static int DetailCbSize { get { return IntPtr.Size == 8 ? 1584 : 1572; } }
        static int DetailSectionOffset { get { return IntPtr.Size == 8 ? 32 : 24; } }

        static bool ReadDetail(IntPtr set, ref SP_DEVINFO_DATA did, ref SP_DRVINFO_DATA drv,
                               out string section, out string infFile, out string hwid)
        {
            section = infFile = hwid = null;
            int need;
            SetupDiGetDriverInfoDetail(set, ref did, ref drv, IntPtr.Zero, 0, out need);
            if (need < DetailCbSize) need = DetailCbSize + 4096;
            IntPtr buf = Marshal.AllocHGlobal(need);
            try
            {
                for (int i = 0; i < need; i++) Marshal.WriteByte(buf, i, 0);
                Marshal.WriteInt32(buf, 0, DetailCbSize);
                if (!SetupDiGetDriverInfoDetail(set, ref did, ref drv, buf, need, out need)) return false;
                int o = DetailSectionOffset;
                section = Marshal.PtrToStringUni(new IntPtr(buf.ToInt64() + o));                   // WCHAR[256]
                infFile = Marshal.PtrToStringUni(new IntPtr(buf.ToInt64() + o + 512));             // WCHAR[260]
                hwid    = Marshal.PtrToStringUni(new IntPtr(buf.ToInt64() + o + 512 + 520 + 512)); // after DrvDescription[256]
                return true;
            }
            finally { Marshal.FreeHGlobal(buf); }
        }

        static SP_DRVINFO_DATA NewDrv()
        {
            SP_DRVINFO_DATA d = new SP_DRVINFO_DATA();
            d.cbSize = Marshal.SizeOf(typeof(SP_DRVINFO_DATA));
            return d;
        }

        static SP_DEVINSTALL_PARAMS GetParams(IntPtr set, ref SP_DEVINFO_DATA did)
        {
            SP_DEVINSTALL_PARAMS p = new SP_DEVINSTALL_PARAMS();
            p.cbSize = Marshal.SizeOf(typeof(SP_DEVINSTALL_PARAMS));
            if (!SetupDiGetDeviceInstallParams(set, ref did, ref p))
                throw new Exception("SetupDiGetDeviceInstallParams: " + Err(Marshal.GetLastWin32Error()));
            return p;
        }

        static void SetParams(IntPtr set, ref SP_DEVINFO_DATA did, SP_DEVINSTALL_PARAMS p)
        {
            if (!SetupDiSetDeviceInstallParams(set, ref did, ref p))
                throw new Exception("SetupDiSetDeviceInstallParams: " + Err(Marshal.GetLastWin32Error()));
        }

        static int BuildList(IntPtr set, ref SP_DEVINFO_DATA did, string infPath, StringBuilder log)
        {
            SP_DEVINSTALL_PARAMS p = GetParams(set, ref did);
            p.Flags |= DI_ENUMSINGLEINF | DI_QUIETINSTALL;
            p.FlagsEx |= DI_FLAGSEX_ALLOWEXCLUDEDDRVS;
            p.DriverPath = infPath;
            SetParams(set, ref did, p);
            if (!SetupDiBuildDriverInfoList(set, ref did, SPDIT_CLASSDRIVER))
            {
                log.AppendLine("  SetupDiBuildDriverInfoList: " + Err(Marshal.GetLastWin32Error()));
                return 0;
            }
            int n = 0;
            SP_DRVINFO_DATA drv = NewDrv();
            while (SetupDiEnumDriverInfo(set, ref did, SPDIT_CLASSDRIVER, n, ref drv)) { n++; drv = NewDrv(); }
            return n;
        }

        // Finds the driver node for (section, hwid) in the list; hwid may be empty.
        static bool FindNode(IntPtr set, ref SP_DEVINFO_DATA did, string section, string hwid,
                             StringBuilder log, out SP_DRVINFO_DATA found)
        {
            found = NewDrv();
            bool haveSectionOnly = false;
            SP_DRVINFO_DATA sectionOnly = NewDrv();
            for (int i = 0; ; i++)
            {
                SP_DRVINFO_DATA drv = NewDrv();
                if (!SetupDiEnumDriverInfo(set, ref did, SPDIT_CLASSDRIVER, i, ref drv)) break;
                string sec, inf, hw;
                if (!ReadDetail(set, ref did, ref drv, out sec, out inf, out hw)) continue;
                if (sec != null && sec.Equals(section, StringComparison.OrdinalIgnoreCase))
                    log.AppendLine("  node " + i + ": " + drv.Description + " | " + sec + " | " + hw);
                if (!section.Equals(sec, StringComparison.OrdinalIgnoreCase)) continue;
                if (string.IsNullOrEmpty(hwid) || hwid.Equals(hw, StringComparison.OrdinalIgnoreCase))
                { found = drv; return true; }
                if (!haveSectionOnly) { sectionOnly = drv; haveSectionOnly = true; }
            }
            if (haveSectionOnly) { found = sectionOnly; return true; }
            return false;
        }

        static bool Open(IntPtr set, string instanceId, ref SP_DEVINFO_DATA did)
        {
            did = new SP_DEVINFO_DATA();
            did.cbSize = Marshal.SizeOf(typeof(SP_DEVINFO_DATA));
            return SetupDiOpenDeviceInfo(set, instanceId, IntPtr.Zero, 0, ref did);
        }

        public static BindResult Install(string instanceId, string driverStoreInf, string section, string hwid, string method)
        {
            BindResult r = new BindResult();
            r.Method = method;
            StringBuilder log = new StringBuilder();
            IntPtr set = SetupDiCreateDeviceInfoList(IntPtr.Zero, IntPtr.Zero);
            if (set == INVALID_HANDLE_VALUE)
                throw new Exception("SetupDiCreateDeviceInfoList: " + Err(Marshal.GetLastWin32Error()));
            try
            {
                SP_DEVINFO_DATA did = new SP_DEVINFO_DATA();
                if (!Open(set, instanceId, ref did))
                    throw new Exception("SetupDiOpenDeviceInfo(" + instanceId + "): " + Err(Marshal.GetLastWin32Error()));
                log.AppendLine("  [" + method + "] device class before: " + did.ClassGuid.ToString("B"));

                // An unknown device has no class. Make it a network adapter first
                // (what picking "Network adapters" in Device Manager does), so the
                // Net class installer handles the install.
                Guid net = new Guid(NetClassGuid);
                if (did.ClassGuid != net)
                {
                    byte[] g = Encoding.Unicode.GetBytes(NetClassGuid + "\0");
                    if (SetupDiSetDeviceRegistryProperty(set, ref did, SPDRP_CLASSGUID, g, g.Length))
                    {
                        // Re-open so the element carries the new class.
                        SetupDiDestroyDeviceInfoList(set);
                        set = SetupDiCreateDeviceInfoList(IntPtr.Zero, IntPtr.Zero);
                        if (!Open(set, instanceId, ref did))
                            throw new Exception("re-open: " + Err(Marshal.GetLastWin32Error()));
                        log.AppendLine("  device class set to Net: " + did.ClassGuid.ToString("B"));
                    }
                    else log.AppendLine("  set class to Net: " + Err(Marshal.GetLastWin32Error()));
                }

                int n = BuildList(set, ref did, driverStoreInf, log);
                log.AppendLine("  driver nodes from INF: " + n);
                SP_DRVINFO_DATA drv = NewDrv();
                if (n == 0 || !FindNode(set, ref did, section, hwid, log, out drv))
                {
                    r.Log = log.ToString();
                    throw new Exception("The INF's '" + section + "' model was not offered for this device.\n" + r.Log);
                }
                if (!SetupDiSetSelectedDriver(set, ref did, ref drv))
                    throw new Exception("SetupDiSetSelectedDriver: " + Err(Marshal.GetLastWin32Error()));
                if (!SetupDiSetSelectedDevice(set, ref did))
                    log.AppendLine("  SetupDiSetSelectedDevice: " + Err(Marshal.GetLastWin32Error()));
                log.AppendLine("  selected: " + drv.Description + " (" + section + ")");

                int reboot = 0;
                if (method == "ClassInstaller")
                {
                    int[] difs = { DIF_ALLOW_INSTALL, DIF_INSTALLDEVICEFILES, DIF_REGISTER_COINSTALLERS,
                                   DIF_INSTALLINTERFACES, DIF_INSTALLDEVICE };
                    string[] names = { "DIF_ALLOW_INSTALL", "DIF_INSTALLDEVICEFILES", "DIF_REGISTER_COINSTALLERS",
                                       "DIF_INSTALLINTERFACES", "DIF_INSTALLDEVICE" };
                    bool ok = true;
                    for (int i = 0; i < difs.Length && ok; i++)
                    {
                        if (SetupDiCallClassInstaller(difs[i], set, ref did))
                        {
                            log.AppendLine("  " + names[i] + ": ok");
                            if (difs[i] == DIF_INSTALLDEVICEFILES)
                            {
                                // Files are in place; don't copy them again in DIF_INSTALLDEVICE.
                                SP_DEVINSTALL_PARAMS p = GetParams(set, ref did);
                                p.Flags |= DI_NOFILECOPY;
                                SetParams(set, ref did, p);
                            }
                            continue;
                        }
                        int e = Marshal.GetLastWin32Error();
                        if (difs[i] == DIF_ALLOW_INSTALL && e == ERROR_DI_DO_DEFAULT) { log.AppendLine("  DIF_ALLOW_INSTALL: default"); continue; }
                        log.AppendLine("  " + names[i] + ": " + Err(e));
                        ok = false;
                    }
                    r.Success = ok;
                    SP_DEVINSTALL_PARAMS after = GetParams(set, ref did);
                    r.RebootRequired = (after.Flags & (DI_NEEDREBOOT | DI_NEEDRESTART)) != 0;
                }
                else if (method == "InstallSelectedDriver")
                {
                    if (InstallSelectedDriver(IntPtr.Zero, set, null, false, out reboot))
                    { r.Success = true; r.RebootRequired = reboot != 0; log.AppendLine("  InstallSelectedDriver: ok"); }
                    else log.AppendLine("  InstallSelectedDriver: " + Err(Marshal.GetLastWin32Error()));
                }
                else if (method == "DiInstallDevice")
                {
                    if (DiInstallDevice(IntPtr.Zero, set, ref did, ref drv, DIIDFLAG_NOFINISHINSTALLUI, out reboot))
                    { r.Success = true; r.RebootRequired = reboot != 0; log.AppendLine("  DiInstallDevice: ok"); }
                    else log.AppendLine("  DiInstallDevice: " + Err(Marshal.GetLastWin32Error()));
                }
                else throw new ArgumentException("unknown method " + method);

                r.Log = log.ToString();
                return r;
            }
            finally { SetupDiDestroyDeviceInfoList(set); }
        }
    }
}
