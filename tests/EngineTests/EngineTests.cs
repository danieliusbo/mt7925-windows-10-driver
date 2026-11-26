using System; using System.IO; using System.Text; using System.Collections.Generic; using MT7925Fix;
// Engine tests for MT7925Core.cs. Usage: dotnet run --project tests/EngineTests -- [fixtures-dir]
// fixtures-dir (optional) may hold the real, non-redistributable INFs:
//   mtkwecx.inf (ASUS Win11 package), mtkwl6ex.inf (MediaTek Win10 3.6.0.1441),
//   netrtwlane701.inf / netrtwlane711.inf (ASUS Realtek packages).
class T {
  static int fails=0, passes=0, skips=0;
  static bool Has(string dir, string f){ return dir.Length > 0 && File.Exists(Path.Combine(dir, f)); }
  static void Skip(string what){ skips++; Console.WriteLine("SKIP: " + what + " not in fixtures folder"); }
  static void Check(bool c, string name){ if(c){passes++;} else {fails++; Console.WriteLine("FAIL: "+name);} }
  // Synthetic INF text with LF line endings, whatever line endings this source file was checked out with.
  static string Win10Inf(string extraModels, bool withAsus) { return Win10InfRaw(extraModels, withAsus).Replace("\r\n", "\n"); }
  static string Win10InfRaw(string extraModels, bool withAsus) {
    return @"; synthetic mtkwl6ex-like INF
[Version]
Signature   = ""$Windows NT$""
Class       = Net
ClassGUID   = {4d36e972-e325-11ce-bfc1-08002be10318}
Provider    = %MediaTek%
CatalogFile = mtkwl6ex.cat
DriverVer   = 03/01/2026,3.6.0.1441
[ControlFlags]
ExcludeFromSelect = *
[Manufacturer]
%MediaTek% = MediaTek, NTAMD64.10.0...16299, NTAMD64.10.0...22000
[MediaTek.NTAMD64.10.0...22000]
%MT7925.Desc% = MTK7925_WIN11ONLY.ndi, PCI\VEN_14C3&DEV_7925&SUBSYS_60001A3B
[MediaTek.NTAMD64.10.0...16299]
; comment ; with ""quote""
%MT7961.Desc% = MTK7961_DEFAULT.ndi, PCI\VEN_14C3&DEV_7961&SUBSYS_796114C3
%MT7925.Desc% = MTK7925_MODE1.ndi,   PCI\VEN_14C3&DEV_7925&SUBSYS_E0FF17AA
%MT7925.Desc% = MTK7925_DEFAULT.ndi, \
                PCI\VEN_14C3&DEV_7925&SUBSYS_792514C3
" + (withAsus ? "%MT7925.Desc% = MTK7925_MODE5.ndi, PCI\\VEN_14C3&DEV_7925&SUBSYS_60001A3B\n" : "") + extraModels + @"
[MTK7925_DEFAULT.ndi.NT]
AddReg = a.reg
[Strings]
MediaTek = ""MediaTek, Inc.""
MT7925.Desc = ""MediaTek Wi-Fi 7 MT7925 Wireless LAN Card ; not a comment""
MT7961.Desc = ""MediaTek Wi-Fi 6 MT7921""
";
  }
  static void Main(string[] a){
    string dir = a.Length > 0 ? a[0] : "";
    string[] asusHw = { @"PCI\VEN_14C3&DEV_7925&SUBSYS_60001A3B&REV_00", @"PCI\VEN_14C3&DEV_7925&SUBSYS_60001A3B", @"PCI\VEN_14C3&DEV_7925&CC_028000", @"PCI\VEN_14C3&DEV_7925&CC_0280" };
    string[] asusCompat = { @"PCI\VEN_14C3&DEV_7925&REV_00", @"PCI\VEN_14C3&DEV_7925", @"PCI\VEN_14C3&CC_028000", @"PCI\VEN_14C3", @"PCI\CC_028000" };

    if (Has(dir,"mtkwecx.inf")) {
      // 1. Real ASUS Win11 INF on Windows 10 22H2 -> unusable
      InfInfo w11 = Inf.ParseFile(Path.Combine(dir,"mtkwecx.inf"), 19045);
      Check(w11.Class=="Net", "w11 class");
      Check(w11.DriverVersion.ToString()=="5.7.0.6054", "w11 version "+w11.DriverVersion);
      Check(w11.CatalogFile=="mtkwecx.cat", "w11 catalog");
      Check(w11.ExcludeFromSelectAll, "w11 ExcludeFromSelect");
      Check(w11.ApplicableModelsSections.Count==0, "w11 no applicable sections on 19045");
      Check(Planner.Mt7925Models(w11).Count==0, "w11 no MT7925 models on 19045");
      Check(Planner.Choose(w11, asusHw, asusCompat).Mode=="None", "w11 plan None on Win10");
      // 2. Same INF on Win11 builds
      InfInfo w11b = Inf.ParseFile(Path.Combine(dir,"mtkwecx.inf"), 22631);
      Check(w11b.ApplicableModelsSections.Contains("MediaTek.NTAMD64.10.0...22000"), "22631 uses ...22000 section: "+string.Join(",",w11b.ApplicableModelsSections));
      Plan p2 = Planner.Choose(w11b, asusHw, asusCompat);
      Check(p2.Mode=="Exact" && p2.Model.InstallSection=="MTK7925_MODE5.ndi", "22631 exact MODE5: "+p2.Mode+" "+(p2.Model==null?"":p2.Model.InstallSection));
      Check(p2.Model.Description=="MediaTek Wi-Fi 7 MT7925 Wireless LAN Card", "desc resolved: "+p2.Model.Description);
      InfInfo w11c = Inf.ParseFile(Path.Combine(dir,"mtkwecx.inf"), 26100);
      Check(w11c.ApplicableModelsSections.Contains("MediaTek.NTAMD64.10.0...25336"), "26100 uses ...25336");
    } else Skip("ASUS Windows 11 INF (mtkwecx.inf)");
    if (Has(dir,"netrtwlane701.inf") && Has(dir,"netrtwlane711.inf")) {
      // 3. Realtek INFs have no MT7925
      foreach (string r in new[]{"netrtwlane701.inf","netrtwlane711.inf"}) {
        InfInfo ri = Inf.ParseFile(Path.Combine(dir,r), 19045);
        Check(Planner.Mt7925Models(ri).Count==0, "realtek none "+r);
      }
      InfInfo rt10 = Inf.ParseFile(Path.Combine(dir,"netrtwlane701.inf"), 19045);
      Check(rt10.Models.Count>0, "realtek win10 models parsed: "+rt10.Models.Count);
  
    } else Skip("Realtek INFs");
    // 4. Synthetic Win10 INF (UTF-16 LE with BOM, CRLF) without ASUS id -> Forced DEFAULT
    string f4 = Path.Combine(Path.GetTempPath(), "mt7925-syn1.inf");
    File.WriteAllText(f4, Win10Inf("",false).Replace("\n","\r\n"), new UnicodeEncoding(false,true));
    InfInfo s1 = Inf.ParseFile(f4, 19045);
    Check(s1.ApplicableModelsSections.Count==1 && s1.ApplicableModelsSections[0]=="MediaTek.NTAMD64.10.0...16299", "syn picks 16299 on 19045");
    Check(s1.Models.Count==3, "syn 3 models: "+s1.Models.Count);
    Check(Planner.Mt7925Models(s1).Count==2, "syn 2 MT7925");
    Check(s1.Models[2].HardwareId==@"PCI\VEN_14C3&DEV_7925&SUBSYS_792514C3", "line continuation: "+s1.Models[2].HardwareId);
    Check(s1.Models[1].Description.EndsWith("; not a comment"), "quoted semicolon kept: "+s1.Models[1].Description);
    Check(s1.DriverVersion==new Version(3,6,0,1441), "syn version");
    Plan p4 = Planner.Choose(s1, asusHw, asusCompat);
    Check(p4.Mode=="Forced" && p4.Model.InstallSection=="MTK7925_DEFAULT.ndi", "forced DEFAULT (no MODE5 in win10 inf): "+p4.Mode+" "+p4.Model.InstallSection);
    Check(p4.Model.HardwareId==@"PCI\VEN_14C3&DEV_7925&SUBSYS_792514C3", "forced hwid");
    // 5. Win10 INF that has MODE5 for another subsys -> prefers MODE5 (win11 mapping)
    string extra = "%MT7925.Desc% = MTK7925_MODE5.ndi, PCI\\VEN_14C3&DEV_7925&SUBSYS_E10C105B\n";
    InfInfo s2 = Inf.Parse(Win10Inf(extra,false), "x", 19045);
    Plan p5 = Planner.Choose(s2, asusHw, asusCompat);
    Check(p5.Mode=="Forced" && p5.Model.InstallSection=="MTK7925_MODE5.ndi", "forced MODE5 via win11 map: "+p5.Model.InstallSection+" / "+p5.Reason);
    // 6. Win10 INF that already lists the ASUS id -> Exact
    InfInfo s3 = Inf.Parse(Win10Inf("",true), "x", 19045);
    Plan p6 = Planner.Choose(s3, asusHw, asusCompat);
    Check(p6.Mode=="Exact" && p6.Model.InstallSection=="MTK7925_MODE5.ndi", "exact asus");
    // 7. Generic compat id match (INF lists bare DEV_7925) -> Exact
    InfInfo s4 = Inf.Parse(Win10Inf("%MT7925.Desc% = MTK7925_DEFAULT.ndi, PCI\\VEN_14C3&DEV_7925\n",false), "x", 19045);
    Check(Planner.Choose(s4, asusHw, asusCompat).Mode=="Exact", "exact via compatible id");
    // 8. Unknown subsys, no DEFAULT and no reference -> most common section
    string inf8 = Win10Inf("",false).Replace("MTK7925_DEFAULT.ndi","MTK7925_MODE1.ndi").Replace("SUBSYS_792514C3","SUBSYS_11111111");
    Plan p8 = Planner.Choose(Inf.Parse(inf8,"x",19045), new[]{@"PCI\VEN_14C3&DEV_7925&SUBSYS_DEADBEEF"}, null);
    Check(p8.Mode=="Forced" && p8.Model.InstallSection=="MTK7925_MODE1.ndi", "fallback most common: "+p8.Model.InstallSection);
    // 9. Nulls from PowerShell casts
    Check(Planner.SubsysOf(new string[]{null, @"PCI\VEN_14C3&DEV_7925&SUBSYS_60001a3b"})=="60001A3B", "subsys null-safe + upper");
    Plan p9 = Planner.Choose(s1, new string[]{null}, new string[]{null});
    Check(p9.Mode=="Forced", "null ids -> forced");
    // 10. Decorations
    Check(Inf.DecorationScore("NTamd64",10,0,19045,"amd64")>0, "bare amd64");
    Check(Inf.DecorationScore("NTx86",10,0,19045,"amd64")<0, "x86 rejected");
    Check(Inf.DecorationScore("NTarm64.10.0...16299",10,0,19045,"amd64")<0, "arm64 rejected");
    Check(Inf.DecorationScore("NTamd64.10.0...22000",10,0,19045,"amd64")<0, "22000 rejected on 19045");
    Check(Inf.DecorationScore("NTamd64.10.0...19041",10,0,19045,"amd64")>Inf.DecorationScore("NTamd64.10.0...16299",10,0,19045,"amd64"), "more specific wins");
    Check(Inf.DecorationScore("NTamd64.10.0.3",10,0,19045,"amd64")<0, "server product type rejected");
    Check(Inf.DecorationScore("NTamd64.10.0.1",10,0,19045,"amd64")>0, "workstation ok");
    Check(Inf.DecorationScore("NTamd64.6.3",10,0,19045,"amd64")>0, "older OS version ok");
    Check(Inf.DecorationScore("NT",10,0,19045,"amd64")>0, "plain NT ok");

    if (Has(dir,"mtkwl6ex.inf")) {
      // 11. Real MediaTek Windows 10 INF (3.6.0.1441)
      InfInfo rl = Inf.ParseFile(Path.Combine(dir,"mtkwl6ex.inf"), 19045);
      Check(rl.DriverVersion==new Version(3,6,0,1441), "real version "+rl.DriverVersion);
      Check(rl.ExcludeFromSelectAll && rl.Class=="Net" && rl.CatalogFile=="mtkwl6ex.cat", "real header");
      Check(rl.ApplicableModelsSections.Count==2, "real: both manufacturer lines read");
      Check(Planner.Mt7925Models(rl).Count==4, "real: 4 MT7925 models");
      Plan rp = Planner.Choose(rl, asusHw, asusCompat);
      Check(rp.Mode=="Forced" && rp.Model.InstallSection=="MTK7925_DEFAULT.ndi" && rp.Model.HardwareId.EndsWith("SUBSYS_792514C3"), "real: ASUS 60001A3B -> DEFAULT");
      Plan rp2 = Planner.Choose(rl, new[]{@"PCI\VEN_14C3&DEV_7925&SUBSYS_63731A3B&REV_00",@"PCI\VEN_14C3&DEV_7925&SUBSYS_63731A3B"}, asusCompat);
      Check(rp2.Mode=="Exact" && rp2.Model.InstallSection=="MTK7925_MODE1.ndi", "real: 63731A3B exact MODE1");
      Plan rp3 = Planner.Choose(rl, new[]{@"PCI\VEN_14C3&DEV_7925&SUBSYS_E0FF17AA"}, null);
      Check(rp3.Model.InstallSection=="MTK7925_MODE1.ndi", "real: Lenovo E0FF17AA -> MODE1 (community-confirmed)");
      Check(Planner.Mt7925Models(Inf.ParseFile(Path.Combine(dir,"mtkwl6ex.inf"), 22631)).Count==0, "real: nothing on Win11");
    } else Skip("MediaTek Windows 10 INF (mtkwl6ex.inf)");
    // 12. Sibling rule: unlisted card shares Win11 profile with a listed one
    string sibInf = Win10Inf("",false).Replace("SUBSYS_E0FF17AA","SUBSYS_E123105B");
    Plan sp = Planner.Choose(Inf.Parse(sibInf,"x",19045), new[]{@"PCI\VEN_14C3&DEV_7925&SUBSYS_E137105B"}, null);
    Check(sp.Mode=="Forced" && sp.Model.InstallSection=="MTK7925_MODE1.ndi" && sp.Model.HardwareId.EndsWith("E123105B"), "sibling rule: "+sp.Model.InstallSection+" "+sp.Reason);

    if (Has(dir,"mtkwl6ex.inf")) {
      // 13. Plan B INF patch on the real INF
      string realText = File.ReadAllText(Path.Combine(dir,"mtkwl6ex.inf"));
      int added;
      string[] ids = { @"PCI\VEN_14C3&DEV_7925&SUBSYS_60001A3B&REV_00", @"PCI\VEN_14C3&DEV_7925&SUBSYS_60001A3B" };
      string patched = InfPatch.AddIds(realText, @"PCI\VEN_14C3&DEV_7925&SUBSYS_792514C3", ids, out added);
      Check(added==2, "patch added 2 lines: "+added);
      InfInfo pi = Inf.Parse(patched, "x", 19045);
      Plan pp = Planner.Choose(pi, asusHw, asusCompat);
      Check(pp.Mode=="Exact" && pp.Model.InstallSection=="MTK7925_DEFAULT.ndi", "patched INF: ASUS exact on DEFAULT ("+pp.Mode+" "+pp.Model.InstallSection+")");
      Check(Planner.Mt7925Models(pi).Count==6, "patched: 6 MT7925 models");
      string eol = realText.Contains("\r\n") ? "\r\n" : "\n";
      Check(!(eol=="\n" && patched.Contains("\r\n")), "line ending style kept");
      Check(patched.Replace(@"%MT7925.DeviceDescExA%          = MTK7925_DEFAULT.ndi,   PCI\VEN_14C3&DEV_7925&SUBSYS_60001A3B&REV_00"+eol,"").Replace(@"%MT7925.DeviceDescExA%          = MTK7925_DEFAULT.ndi,   PCI\VEN_14C3&DEV_7925&SUBSYS_60001A3B"+eol,"")==realText, "only the 2 lines inserted, formatting kept");
      int again; InfPatch.AddIds(patched, @"PCI\VEN_14C3&DEV_7925&SUBSYS_792514C3", ids, out again);
      Check(again==0, "idempotent");
      int none; InfPatch.AddIds(realText, @"PCI\VEN_FFFF&DEV_0000", ids, out none);
      Check(none==0, "missing anchor -> 0");
    } else Skip("MediaTek Windows 10 INF patch");
    Console.WriteLine("passed "+passes+", failed "+fails+", skipped groups "+skips);
    Environment.Exit(fails==0?0:1);
  }
}
