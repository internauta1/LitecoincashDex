// .NET Framework 4.7.2+, x64. No shell, elevation, network or wallet RPC.
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.IO.Compression;
using System.Linq;
using System.Runtime.Serialization;
using System.Runtime.Serialization.Json;
using System.Security.Cryptography;
using System.Text.RegularExpressions;
using System.Threading;
using System.Windows.Forms;

internal static class PortableInstaller {
    internal const string App = "litecoincashdexnext.exe";
    internal const string Helper = "LccUpdate.exe";
    const string Primary = "mm2_lccnext_8762.exe", Secondary = "kdf_lccnext_6133.exe";
    const long Limit = 768L * 1024 * 1024;
    static readonly StringComparer IgnoreCase = StringComparer.OrdinalIgnoreCase;

    [DataContract] sealed class Entry {
        [DataMember(IsRequired=true)] public string path { get; set; }
        [DataMember(IsRequired=true)] public string sha256 { get; set; }
    }

    [DataContract] sealed class Build {
        [DataMember(IsRequired=true)] public string mode { get; set; }
        [DataMember(IsRequired=true)] public int[] networks { get; set; }
        [DataMember(IsRequired=true)] public int[] ports { get; set; }
        [DataMember(IsRequired=true)] public string sourceCommit { get; set; }
        [DataMember(IsRequired=true)] public Engines kdfSha256 { get; set; }
    }
    [DataContract] sealed class Engines {
        [DataMember(Name=Primary,IsRequired=true)] public string First { get; set; }
        [DataMember(Name=Secondary,IsRequired=true)] public string Second { get; set; }
    }

    static void Check(bool ok) {
        if (!ok) throw new InvalidDataException("Unsafe or incomplete portable release");
    }

    static void Regular(string path) {
        Check((File.GetAttributes(path) & FileAttributes.ReparsePoint) == 0);
    }

    internal static string Hash(Stream stream) {
        using (var sha=SHA256.Create())
            return BitConverter.ToString(sha.ComputeHash(stream)).Replace("-", "");
    }
    static string Hash(string path) {
        Regular(path);
        using (var stream=File.OpenRead(path)) return Hash(stream);
    }

    static T Read<T>(string dir, string name) {
        string path=Path.Combine(dir,name);
        Regular(path);
        using (var stream=File.OpenRead(path)) {
            Check(stream.Length < 4*1024*1024);
            return (T)new DataContractJsonSerializer(typeof(T)).ReadObject(stream);
        }
    }

    static string Member(string dir,string name) {
        Check(!String.IsNullOrEmpty(name) && name.Length<=200 &&
            Regex.IsMatch(name,@"\A[-&\w. @/+(),#]+\z",RegexOptions.CultureInvariant));
        foreach (string part in name.Split('/')) {
            Check(part.Length>0 && part.TrimEnd(' ','.')==part &&
                !Regex.IsMatch(part,@"^(CON|PRN|AUX|NUL|COM[0-9¹²³]|LPT[0-9¹²³])(\.|$)",
                    RegexOptions.IgnoreCase|RegexOptions.CultureInvariant));
        }
        var path=Path.GetFullPath(Path.Combine(dir,name.Replace('/','\\')));
        Check(path.StartsWith(dir+Path.DirectorySeparatorChar,StringComparison.OrdinalIgnoreCase));
        return path;
    }

    static void Inventory(string dir, HashSet<string> allowed) {
        Regular(dir);
        foreach (string item in Directory.EnumerateFileSystemEntries(dir)) {
            Regular(item);
            Check(allowed.Remove(item));
            if (Directory.Exists(item)) Inventory(item,allowed);
        }
    }

    internal static Version Verify(string dir) {
        Regular(dir);
        var info=Read<Build>(dir,"BUILD_INFO.json");
        Check(info.mode=="Production" && info.networks.SequenceEqual(new[]{8762,6133}) &&
            info.ports.SequenceEqual(new[]{17883,17884}) &&
            Regex.IsMatch(info.sourceCommit,@"\A[a-f0-9]{40}\z"));
        var allowed=new HashSet<string>(IgnoreCase){Path.Combine(dir,"HASHES.json")};
        var files=new Dictionary<string,string>(IgnoreCase);
        foreach (var e in Read<Entry[]>(dir,"HASHES.json")) {
            string path=Member(dir,e.path);
            Check(allowed.Add(path));
            files.Add(e.path,e.sha256);
            for (var parent=Path.GetDirectoryName(path); !IgnoreCase.Equals(parent,dir); parent=Path.GetDirectoryName(parent))
                allowed.Add(parent);
        }
        // Never move a folder with untracked files, wallet data or reparse points.
        Inventory(dir,allowed);
        Check(allowed.Count==0);
        foreach(var pair in files) {
            Check(IgnoreCase.Equals(pair.Value,Hash(Member(dir,pair.Key))));
            if (pair.Key.EndsWith(".exe",StringComparison.OrdinalIgnoreCase))
                Check(new[]{App,Helper,Primary,Secondary}.Contains(pair.Key,IgnoreCase));
        }
        foreach(string name in new[]{App,Helper,"BUILD_INFO.json","data/app.so","flutter_windows.dll"})
            Check(files.ContainsKey(name));
        Check(IgnoreCase.Equals(files[Primary],info.kdfSha256.First) &&
              IgnoreCase.Equals(files[Secondary],info.kdfSha256.Second));
        var v=FileVersionInfo.GetVersionInfo(Path.Combine(dir,App));
        return new Version(v.FileMajorPart,v.FileMinorPart,v.FileBuildPart);
    }

    internal static void Extract(string package,string expected,string target) {
        Regular(package);
        Check(!Directory.Exists(target) && !File.Exists(target));
        using(var input=File.OpenRead(package)) {
            Check(input.Length<=256L*1024*1024 && IgnoreCase.Equals(Hash(input),expected));
            input.Position=0;
            using(var zip=new ZipArchive(input,ZipArchiveMode.Read)) {
                Check(zip.Entries.Count>0 && zip.Entries.Count<=8192);
                var seen=new HashSet<string>(IgnoreCase);
                long total=0;
                foreach(var e in zip.Entries) {
                    Check(seen.Add(Member(target,e.FullName)) && e.Length>=0 && e.Length<=Limit-total);
                    Check((e.ExternalAttributes & 0x400)==0 && ((e.ExternalAttributes>>16)&0xf000)!=0xa000);
                    total+=e.Length;
                }
                Directory.CreateDirectory(target);
                var buffer=new byte[65536];
                foreach(var e in zip.Entries) {
                    var path=Member(target,e.FullName);
                    Directory.CreateDirectory(Path.GetDirectoryName(path));
                    using(var from=e.Open())
                    using(var to=new FileStream(path,FileMode.CreateNew,FileAccess.Write,FileShare.None)) {
                        int n;
                        while ((n=from.Read(buffer,0,buffer.Length))>0) {
                            Check(to.Length+n<=e.Length);
                            to.Write(buffer,0,n);
                        }
                        Check(to.Length==e.Length);
                    }
                }
            }
        }
    }

    enum Start { Ready, Exited, Indeterminate }
    static Start Launch(string dir) {
        Process child;
        try {
            child=Process.Start(new ProcessStartInfo(Path.Combine(dir,App)) {
                WorkingDirectory=dir, UseShellExecute=false
            });
        } catch { return Start.Exited; }
        if(child==null) return Start.Indeterminate;
        using(child) {
            for(int i=0;i<180;i++) {
                if(child.WaitForExit(500)) return Start.Exited;
                child.Refresh();
                // The Windows runner shows its window on the first Flutter frame.
                if(child.MainWindowHandle!=IntPtr.Zero)
                    return child.WaitForExit(3000) ? Start.Exited : Start.Ready;
            }
        }
        return Start.Indeterminate;
    }

    // Only directories in this install are renamed. Never kill a process, merge
    // old DLLs into a new release, or copy/delete a user profile.
    internal static bool Replace(string current,string stage,Func<string,bool> start) {
        var next=Path.Combine(stage,"next");
        var backup=Path.Combine(stage,"previous");
        Directory.Move(current,backup);
        try {
            Directory.Move(next,current);
        } catch {
            Directory.Move(backup,current);
            throw;
        }
        if(start(current)) return true;
        Directory.Move(current,Path.Combine(stage,"failed"));
        Directory.Move(backup,current);
        return false;
    }

    static void Notify(string text) {
        MessageBox.Show(text,"LCC DEX update",MessageBoxButtons.OK,MessageBoxIcon.Warning);
    }

    static int Main(string[] args) {
        bool parentExited=false;
        string nextManifest=null;
        string current=null;
        string stage=AppDomain.CurrentDomain.BaseDirectory.TrimEnd('\\');
        string next=Path.Combine(stage,"next");
        string package=Path.Combine(stage,"package.zip");
        try {
            Check(args.Length==3 && Path.GetFileName(stage).StartsWith(".lcc-update-",StringComparison.Ordinal));
            var version=Version.Parse(args[1]);
            Regular(stage);
            using (var parent=Process.GetProcessById(Int32.Parse(args[0]))) {
                var app=parent.MainModule.FileName;
                current=Path.GetDirectoryName(app);
                Check(IgnoreCase.Equals(Path.GetFileName(app),App) &&
                    IgnoreCase.Equals(Path.GetDirectoryName(current),Path.GetDirectoryName(stage)) &&
                    !IgnoreCase.Equals(stage,current));
                for(var dir=new DirectoryInfo(current);dir!=null;dir=dir.Parent) Regular(dir.FullName);
                Check(Hash(Path.Combine(current,Helper))==Hash(Path.Combine(stage,Helper)));
                Check(version>Verify(current));
                Extract(package,args[2],next);
                Check(Verify(next)==version);
                nextManifest=Hash(Path.Combine(next,"HASHES.json"));
                File.Delete(package);
                Console.WriteLine("READY");
                Console.Out.Flush();
                if(Console.ReadLine()!="INSTALL" || !parent.WaitForExit(90000) || parent.ExitCode!=0)
                    return 2;
            }
            parentExited=true;
            Check(version>Verify(current) && Verify(next)==version && nextManifest==Hash(Path.Combine(next,"HASHES.json")));
            foreach(string file in new[]{App,Primary,Secondary}) {
                using (File.Open(Path.Combine(current,file),FileMode.Open,FileAccess.Read,FileShare.None)) {}
            }
            if (!Replace(current,stage,delegate(string dir) {
                var status=Launch(dir);
                if(status==Start.Indeterminate)
                    Notify("Startup could not be confirmed. No process was stopped. Previous files are in "+Path.Combine(stage,"previous"));
                return status!=Start.Exited;
            })) {
                Notify("The new version could not start. The previous version has been restored.");
                Launch(current);
                return 3;
            }
            return 0;
        } catch {
            if(parentExited) Notify("Update interrupted. Check the original folder and the backup in "+stage+" before restarting.");
            else { try { Console.WriteLine("FAILED"); } catch {} }
            return 1;
        }
    }
}
