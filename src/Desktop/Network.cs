using System;
using System.ComponentModel;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Reflection;
using System.Linq;
using System.IO;
using System.Diagnostics;
using System.Threading;
using System.Threading.Tasks;
using System.Net;
using System.Net.NetworkInformation;
using System.Net.Sockets;
using Microsoft.Win32;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using System.Windows.Input;
using System.Windows.Markup;
using System.Windows.Threading;
using W=System.Windows;
using Forms=System.Windows.Forms;
using D=System.Drawing;
using Shape=System.Windows.Shapes;
[assembly:AssemblyTitle("OpenWrt 旁路由助手")]
[assembly:AssemblyProduct("OpenWrt 旁路由助手")]
[assembly:AssemblyDescription("Windows 本机旁路由控制台")]
[assembly:AssemblyVersion("1.7.0.0")]

class Link {
 public const string Home=@"C:\Program Files\OpenWrtHostRouter\", Script=Home+"HostRouter.ps1";
 public static MachineProfile Profile {get;private set;}
 public static volatile string Gateway;
#if TESTING
 public static void InitializePreview(){
  Profile=new MachineProfile{Gateway="192.168.56.2",NatNetwork="192.168.57.0"};
  Gateway=Prefs.ReadGateway();
 }
#else
 public static void InitializeInstalled(){
  if(!File.Exists(Home+"public-install.v1"))throw new FileNotFoundException();
  Profile=MachineProfile.Load(Home+"machine.json");
  if(!File.Exists(Script))throw new FileNotFoundException();
  Gateway=Prefs.ReadGateway();
  var service=new Link();
  ReadTask(service);
  if(!service.TaskOk)throw new InvalidOperationException("未找到本机旁路由计划任务。");
 }
#endif
 public static string LocalLan{get{return Prefs.Subnet(Gateway)+"1";}}
 static string Vmr{get{return Profile.VmrunPath;}}
 static string Vmx{get{return Profile.VmxPath;}}
 public static string Luci{get{return Prefs.Panel(Prefs.Current.LuciUrl,Gateway,false);}}
 public static string Box{get{return Prefs.Panel(Prefs.Current.BoxUrl,Gateway,true);}}
 [StructLayout(LayoutKind.Sequential)]
 struct Route {public uint dest,mask,policy,next,idx,type,protocol,age,asn,m1,m2,m3,m4,m5;}
 [DllImport("iphlpapi.dll")] static extern int GetBestRoute(uint dest,uint src,out Route r);
 public string Local="—",Via="—",Dns="—",Main="—",Proxy="已关闭";
 public string Medium="",UplinkKey="",UplinkState="";
 public bool Paused,Active,HasState,Installed,Vm,LuciOk,BoxOk,TaskOk,TaskRunning,DnsOk,KnownVm;
 public bool NetworkReady,HasLan,DnsListening;
 public bool Confirmed {get{return Installed&&TaskOk&&TaskRunning&&!Paused&&HasState&&NetworkReady&&Active&&DnsOk&&DnsListening
  &&(UplinkState==""||UplinkState=="active");}}
#if !TESTING
 sealed class Uplink {
  public string Kind,Gateway,Key;
  public bool Current;
 }
 static string PhysicalKind(NetworkInterface nic){
  var type=nic.NetworkInterfaceType;
  bool wifi=type==NetworkInterfaceType.Wireless80211;
  if(!wifi&&type!=NetworkInterfaceType.Ethernet&&type!=NetworkInterfaceType.GigabitEthernet&&
     type!=NetworkInterfaceType.FastEthernetT&&type!=NetworkInterfaceType.FastEthernetFx)return null;
  string name=(nic.Name+" "+nic.Description).ToLowerInvariant();
  if(new[]{"vmnet","vmware","virtual","hyper-v","vethernet","loopback","wi-fi direct","tap-windows","wintun","wireguard","vpn"}.Any(x=>name.Contains(x)))return null;
  return wifi?"wifi":"wired";
 }
 static string[] ReadUplink(){
  try{
   string[] fields=File.ReadAllText(Home+"uplink.txt",System.Text.Encoding.ASCII).Trim().Split('|');
   if(fields.Length!=3||(fields[1]!="wifi"&&fields[1]!="wired"&&fields[1]!="none"))return null;
   IPAddress gw;
   if(fields[2]!="-"&&(!IPAddress.TryParse(fields[2],out gw)||gw.AddressFamily!=AddressFamily.InterNetwork||gw.ToString()!=fields[2]))return null;
   if(!new[]{"active","offline","conflict","unbound","waiting","mismatch","portal","checking","error","paused","vm"}.Contains(fields[0]))return null;
   return fields;
  }catch(IOException){}catch(UnauthorizedAccessException){}
  return null;
 }
 void SelectUplink(List<Uplink> links){
  // A paused monitor may leave its last record on disk. Use the live Windows route in direct mode.
  var fields=TaskRunning&&!Paused?ReadUplink():null;
  if(fields!=null&&fields[0]=="paused")fields=null;
  if(fields!=null)UplinkState=fields[0];
  var current=links.FirstOrDefault(x=>x.Current);
  var reported=fields==null?null:links.FirstOrDefault(x=>x.Kind==fields[1]&&x.Gateway==fields[2]);
  if(UplinkState=="active"){
   if(!Active)UplinkState="checking";
   else if(reported!=null)current=reported;
   else{UplinkState="checking";return;}
  }
  if(current==null)current=reported??(links.Count==1?links[0]:null);
  if(current==null)return;
  Main=current.Gateway;Medium=current.Kind=="wifi"?"Wi-Fi":"有线";UplinkKey=current.Key;
 }
#endif
 public static bool Port(int n) {
#if TESTING
  throw new InvalidOperationException("Port checks are disabled in the offline preview.");
#else
  try {using(var t=new TcpClient(AddressFamily.InterNetwork)){
    return t.ConnectAsync(IPAddress.Parse(Gateway),n).Wait(750)&&t.Connected;
  }}catch{return false;}
#endif
 }
 static string VmrExec(string arg,int timeout) {
#if TESTING
  throw new InvalidOperationException("VM control is disabled in the offline preview.");
#else
  var pi=new ProcessStartInfo(Vmr,arg){UseShellExecute=false,CreateNoWindow=true,RedirectStandardOutput=true,RedirectStandardError=true};
  using(var p=Process.Start(pi)){
   var txt=p.StandardOutput.ReadToEndAsync();var err=p.StandardError.ReadToEndAsync();
   if(!p.WaitForExit(timeout))throw new Exception("VMware 响应超时，请在 VMware 中确认虚拟机状态。");
   if(p.ExitCode!=0)throw new Exception("VMware 操作失败。"+err.Result.Trim()+" "+txt.Result.Trim());
   return txt.Result;
  }
#endif
 }
 public static bool Running(){
  if(!File.Exists(Vmr))throw new FileNotFoundException("找不到 vmrun.exe，请检查 VMware Workstation。");
  if(!File.Exists(Vmx))throw new FileNotFoundException("找不到虚拟机配置文件，请检查 machine.json。");
  return VmrExec("-T ws list",6000).Split(new[]{'\r','\n'},StringSplitOptions.RemoveEmptyEntries)
   .Any(line=>String.Equals(line.Trim().Trim('"').Replace('/','\\'),Vmx,StringComparison.OrdinalIgnoreCase));
 }
 public static void Boot(){
  if(Running())return;
  try{VmrExec("-T ws start \""+Vmx+"\" nogui",45000);}
  catch{if(!Running())throw;}
 }
 static void Release(object o){if(o!=null && Marshal.IsComObject(o))Marshal.FinalReleaseComObject(o);}
 static void ReadTask(Link s){
  dynamic service=null,folder=null,task=null;
  try{
   service=Activator.CreateInstance(Type.GetTypeFromProgID("Schedule.Service"));
   service.Connect();folder=service.GetFolder("\\");task=folder.GetTask("OpenWrt Host Router");
   s.TaskRunning=(int)task.State==4;s.TaskOk=true;
  }catch{}finally{Release(task);Release(folder);Release(service);}
 }
 public static Link Read(bool checkVm=true){
#if TESTING
  throw new InvalidOperationException("Live network state is disabled in the offline preview.");
#else
  Link s=new Link();
  s.NetworkReady=File.Exists(Home+"network.ready");
  s.Paused=File.Exists(Home+"disabled");s.HasState=File.Exists(Home+"state.json");s.Installed=File.Exists(Script);
  Route r;bool path=GetBestRoute(BitConverter.ToUInt32(IPAddress.Parse("223.5.5.5").GetAddressBytes(),0),0,out r)==0;
  if(path)s.Via=new IPAddress(r.next).ToString();
  bool vmnet=false;
  var uplinks=new List<Uplink>();
  foreach(var nic in NetworkInterface.GetAllNetworkInterfaces()){
   try{
    if(!nic.Supports(NetworkInterfaceComponent.IPv4)||nic.OperationalStatus!=OperationalStatus.Up)continue;
    var np=nic.GetIPProperties();
    var ips=np.UnicastAddresses.Where(x=>x.Address.AddressFamily==AddressFamily.InterNetwork).Select(x=>x.Address.ToString()).ToList();
    bool hostOnly=ips.Contains(LocalLan)&&nic.Id.Equals(Profile.LanGuid,StringComparison.OrdinalIgnoreCase);
    if(hostOnly)vmnet=true;
    bool routed=path&&np.GetIPv4Properties().Index==r.idx;
    if(routed){
     s.Local=hostOnly?LocalLan:ips.FirstOrDefault()??"—";
     s.Active=hostOnly&&s.Via==Gateway;
     var d=np.DnsAddresses.FirstOrDefault(x=>x.AddressFamily==AddressFamily.InterNetwork);
     if(d!=null)s.Dns=d.ToString();
    }
    string kind=hostOnly?null:PhysicalKind(nic);
    string ip=ips.FirstOrDefault(x=>!x.StartsWith("169.254.")&&x!="0.0.0.0");
    if(kind==null||ip==null)continue;
    foreach(var gw in np.GatewayAddresses){
     if(gw.Address.AddressFamily!=AddressFamily.InterNetwork||gw.Address.Equals(IPAddress.Any))continue;
     string address=gw.Address.ToString();
     uplinks.Add(new Uplink{Kind=kind,Gateway=address,Current=routed&&s.Via==address,Key=nic.Id+"|"+ip+"|"+address});
    }
   }catch(NetworkInformationException){}
  }
  s.DnsOk=s.Dns==Gateway;
  using(var key=Registry.CurrentUser.OpenSubKey(@"Software\Microsoft\Windows\CurrentVersion\Internet Settings")){
   if(key!=null){
    using(var cx=key.OpenSubKey("Connections")){
     var flags=cx==null?null:cx.GetValue("DefaultConnectionSettings") as byte[];
     int mask=flags!=null&&flags.Length>8?flags[8]:0;
     if(Convert.ToInt32(key.GetValue("ProxyEnable",0))!=0||(mask&2)!=0)s.Proxy="手动代理已开启";
     else if((mask&4)!=0)s.Proxy="自动配置脚本已开启";
     else if((mask&8)!=0)s.Proxy="自动检测已开启";
    }
   }
  }
  ReadTask(s);
  s.SelectUplink(uplinks);
  s.HasLan=vmnet;
  if(vmnet){
   var lu=new Uri(Luci);var box=new Uri(Box);
   var a=Task.Run(()=>Port(lu.Host==Gateway?lu.Port:80));var b=Task.Run(()=>Port(box.Host==Gateway?box.Port:3036));var dns=Task.Run(()=>Port(53));
   Task.WaitAll(a,b,dns);s.LuciOk=a.Result;s.BoxOk=b.Result;s.DnsListening=dns.Result;
  }
  s.Vm=s.LuciOk||s.BoxOk||s.DnsListening;s.KnownVm=s.Vm;
  if(checkVm&&!s.Vm&&File.Exists(Vmr)){
   try{s.Vm=Running();s.KnownVm=true;}catch{}
  }
  return s;
#endif
 }
 public static void Change(bool enable,bool waitForState=true){
#if TESTING
  throw new InvalidOperationException("Route changes are disabled in the offline preview.");
#else
  if(!File.Exists(Script))throw new Exception("未找到本机旁路由服务文件。");
  // The UI stays unprivileged. Only the two fixed actions from this machine's installed controller require UAC.
  string shell=Path.Combine(Environment.SystemDirectory,@"WindowsPowerShell\v1.0\powershell.exe");
  var action=new ProcessStartInfo(shell){
    WorkingDirectory=Home,UseShellExecute=true,Verb="runas",WindowStyle=ProcessWindowStyle.Hidden,
    Arguments="-NoProfile -NonInteractive -ExecutionPolicy RemoteSigned -File \""+Script+"\" -Mode "+(enable?"On":"Off")
  };
  using(var p=Process.Start(action)){
   if(p==null||!p.WaitForExit(32000))throw new Exception("切换仍在进行，请稍后刷新状态。");
   if(p.ExitCode!=0)throw new Exception("切换失败，请检查运行日志。");
  }
  for(int k=0;k<35;k++){if(enable!=File.Exists(Home+"disabled")&&(enable||!File.Exists(Home+"state.json")))break;Thread.Sleep(500);}
  if(enable&&waitForState){for(int k=0;k<20;k++){Thread.Sleep(650);if(File.Exists(Home+"network.ready"))break;}}
  if(enable==File.Exists(Home+"disabled"))throw new Exception("没有检测到新的模式，请查看运行日志。");
#endif
 }
}
