using System;
using System.IO;
using System.Web.Script.Serialization;

// Only the installer writes machine.json. Never fall back to a guessed VM or gateway.
public sealed class MachineProfile {
 public string LanGuid{get;set;}
 public string VmrunPath{get;set;}
 public string VmxPath{get;set;}
 public string NatNetwork{get;set;}
 public string Gateway{get;set;}

 static string LocalPath(string path){
  if(String.IsNullOrWhiteSpace(path)||path.Length<4||!Char.IsLetter(path[0])||
     path[1]!=':'||path[2]!='\\'||path.IndexOf('"')>=0)
   throw new FormatException("请在 machine.json 中提供本机绝对路径。");
  return Path.GetFullPath(path);
 }
 internal static MachineProfile Parse(string text){
  var profile=new JavaScriptSerializer{MaxJsonLength=32768,RecursionLimit=8}.Deserialize<MachineProfile>(text);
  Guid lan;
  if(profile==null||!Guid.TryParseExact(profile.LanGuid,"B",out lan)||lan==Guid.Empty)
   throw new FormatException("VMnet1 标识无效。");
  profile.LanGuid=lan.ToString("B");
  profile.VmrunPath=LocalPath(profile.VmrunPath);
  profile.VmxPath=LocalPath(profile.VmxPath);
  if(!String.Equals(Path.GetFileName(profile.VmrunPath),"vmrun.exe",StringComparison.OrdinalIgnoreCase)||
     !String.Equals(Path.GetExtension(profile.VmxPath),".vmx",StringComparison.OrdinalIgnoreCase))
   throw new FormatException("请确认 VMware 文件名。");
  profile.NatNetwork=Prefs.PrivateNetwork(profile.NatNetwork);
  string address=profile.Gateway;
  if(String.IsNullOrWhiteSpace(address))throw new FormatException("缺少网关地址。");
  string prefix=Prefs.Subnet(address);
  string host=address.Substring(prefix.Length);
  int last;
  if(!Int32.TryParse(host,out last)||last<2||last>127||host!=last.ToString()||
     Prefs.PrivateNetwork(prefix+"0")==profile.NatNetwork)
   throw new FormatException("网关地址无效或与 NAT 网段冲突。");
  return profile;
 }
#if !TESTING
 internal static MachineProfile Load(string path){
  var file=new FileInfo(path);
  if(!file.Exists||file.Length>32768||(file.Attributes&FileAttributes.ReparsePoint)!=0)
   throw new FileNotFoundException("未安装 machine.json。");
  var profile=Parse(File.ReadAllText(path));
  if(!File.Exists(profile.VmrunPath)||!File.Exists(profile.VmxPath))
   throw new FileNotFoundException("VMware 或虚拟机文件不存在。");
  return profile;
 }
#endif
}
