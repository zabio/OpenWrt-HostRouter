using System;
using System.Linq;
using System.IO;
using System.Text;
using System.Net;
using System.Globalization;
using System.Text.RegularExpressions;
using System.Collections.Generic;
using System.Web.Script.Serialization;

public sealed class ProbeSite {
 public string Title {get;set;}
 public string Url {get;set;}
 public ProbeSite(){}
 public ProbeSite(string title,string url){Title=title;Url=url;}
}

public sealed class Prefs {
 public string LuciUrl{get;set;}
 public string BoxUrl{get;set;}
 public bool AutoStart{get;set;}
 public int IntervalSeconds{get;set;}
 public int TimeoutMs{get;set;}
 public bool ShowExits{get;set;}
 public ProbeSite[] Sites{get;set;}
 public Prefs(){
  LuciUrl="";BoxUrl="";AutoStart=true;IntervalSeconds=60;TimeoutMs=10000;ShowExits=true;
  Sites=new[]{new ProbeSite("Google","https://www.google.com/generate_204"),new ProbeSite("百度","https://www.baidu.com/"),new ProbeSite("GitHub","https://github.com/")};
 }
 public static string LoadNotice="";
 public static volatile Prefs Current=new Prefs();
#if !TESTING
 public static string Folder{get{return Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),"OpenWrt-HostRouter","Public");}}
 static string path{get{return Path.Combine(Folder,"settings.json");}}
 public static void LoadInstalled(){Current=Load();}
#endif
 public static string CleanAddress(string input,bool website){
  string raw=(input??"").Trim();
  if(raw.Length==0||raw.Length>1024||raw.Any(c=>Char.IsControl(c)||Char.IsWhiteSpace(c))||raw.Contains("\\")||raw.StartsWith("/"))
   throw new FormatException("请输入有效的域名或网址。");
  if(raw.IndexOf("://",StringComparison.Ordinal)<0)raw=(website?"https://":"http://")+raw;
  Uri address;
  if(!Uri.TryCreate(raw,UriKind.Absolute,out address)||!String.IsNullOrEmpty(address.UserInfo)||
     (address.Scheme!="http"&&address.Scheme!="https")||address.Port<1||
     (address.HostNameType!=UriHostNameType.Dns&&address.HostNameType!=UriHostNameType.IPv4&&address.HostNameType!=UriHostNameType.IPv6))
   throw new FormatException("仅支持 HTTP 或 HTTPS，地址不能包含账号密码。");
  if(website&&address.HostNameType==UriHostNameType.Dns&&!address.Host.Contains("."))throw new FormatException("请使用完整域名，例如 example.com。");
  if(website&&!String.IsNullOrEmpty(address.Fragment))throw new FormatException("测速网址不能包含 # 片段。");
  return address.AbsoluteUri;
 }
 public static string SiteName(string value,string url){
  var name=(value??"").Trim();
  if(name.Length>28||name.Any(c=>char.IsControl(c)))throw new FormatException("测速名称请控制在 28 个字符内。");
  if(name.Length==0)name=Regex.Replace(new Uri(url).Host,@"^www\.","",RegexOptions.IgnoreCase);
  return name.Length<=28?name:name.Substring(0,27)+"…";
 }
 public Prefs Validate(){
  if(!String.IsNullOrWhiteSpace(LuciUrl))LuciUrl=CleanAddress(LuciUrl,false);else LuciUrl="";
  if(!String.IsNullOrWhiteSpace(BoxUrl))BoxUrl=CleanAddress(BoxUrl,false);else BoxUrl="";
  if(IntervalSeconds!=0&&(IntervalSeconds<15||IntervalSeconds>3600))throw new FormatException("自动检测间隔可设为 15 至 3600 秒，填 0 仅手动检测。");
  if(TimeoutMs<2000||TimeoutMs>20000||TimeoutMs%1000!=0)throw new FormatException("请求超时请填写 2 至 20 秒的整数。");
  if(Sites==null||Sites.Length<1||Sites.Length>12)throw new FormatException("请保留 1 至 12 个测速网站。");
  var seen=new HashSet<string>(StringComparer.Ordinal);
  for(int i=0;i<Sites.Length;i++){
   try{
    var s=Sites[i];
    if(s==null)throw new FormatException("缺少网址。");
    s.Url=CleanAddress(s.Url,true);s.Title=SiteName(s.Title,s.Url);
    if(!seen.Add(s.Url))throw new FormatException("请勿重复添加相同网址。");
   }catch(FormatException e){throw new FormatException("第 "+(i+1)+" 个测速网站，"+e.Message);}
  }
  return this;
 }
 public static string Subnet(string ip){return ip.Substring(0,ip.LastIndexOf('.')+1);}
 public static string PrivateNetwork(string network){
  var value=(network??"").Trim();
  if(value.EndsWith("/24",StringComparison.Ordinal))value=value.Substring(0,value.Length-3);
  IPAddress ip;
  if(!IPAddress.TryParse(value,out ip)||ip.AddressFamily!=System.Net.Sockets.AddressFamily.InterNetwork||ip.ToString()!=value||!value.EndsWith(".0"))
   throw new FormatException("请填写以 .0 结尾的私有 /24 网段，例如 192.168.56.0/24。");
  var p=ip.GetAddressBytes();
  if(!(p[0]==10||(p[0]==172&&p[1]>=16&&p[1]<=31)||(p[0]==192&&p[1]==168)))throw new FormatException("网段必须在 10.x、172.16–31.x 或 192.168.x 私有地址范围内。");
  return value;
 }
 public static string LanAddress(string network,string last){
  string value=PrivateNetwork(network);
  if(value==Link.Profile.NatNetwork)throw new FormatException("该网段已由 VMware NAT 使用。");
  int n;
  if(!Int32.TryParse((last??"").Trim(),NumberStyles.None,CultureInfo.InvariantCulture,out n)||n<2||n>127)
   throw new FormatException("OpenWrt 主机号范围为 2 至 127，避开本机和 DHCP 地址池。");
  return Subnet(value)+n.ToString(CultureInfo.InvariantCulture);
 }
 public static string ReadGateway(){
  string ip=Link.Profile.Gateway;
#if !TESTING
  var file=Path.Combine(Link.Home,"lan.txt");
  if(File.Exists(file)){
   if(new FileInfo(file).Length>256)throw new FormatException("lan.txt 格式错误。");
   ip=File.ReadAllText(file).Trim();
  }
#endif
  string prefix=Subnet(ip);
  if(LanAddress(prefix+"0",ip.Substring(prefix.Length))!=ip)throw new FormatException("本机网关配置无效。");
  return ip;
 }
 public static string Panel(string custom,string ip,bool box){
  return String.IsNullOrEmpty(custom)?"http://"+ip+(box?":3036/":"/"):custom;
 }
 public static string Follow(string url,string oldIp,string newIp,bool box){
  if(String.IsNullOrWhiteSpace(url))return "";
  string value=CleanAddress(url,false);
  if(value==Panel("",oldIp,box))return "";
  Uri u=new Uri(value);
  if(oldIp!=newIp&&u.Host==oldIp)return new UriBuilder(u){Host=newIp}.Uri.AbsoluteUri;
  return value;
 }
 public static string Display(string url){
  Uri u=new Uri(url);
  return u.Authority+(u.AbsolutePath=="/"?"":u.AbsolutePath);
 }
#if TESTING
 public void Save(){throw new InvalidOperationException("Settings writes are disabled in the offline preview.");}
#else
 static Prefs Parse(string file){
  if(new FileInfo(file).Length>65536)throw new FormatException();
  return new JavaScriptSerializer().Deserialize<Prefs>(File.ReadAllText(file)).Validate();
 }
 static Prefs Load(){
  if(File.Exists(path)){
   try{return Parse(path);}catch{
    try{var previous=Parse(path+".bak");LoadNotice="设置文件损坏，已载入上一次备份。";return previous;}
    catch{LoadNotice="设置文件无法读取，已使用默认偏好。请在设置中检查。";}
   }
  }
  return new Prefs();
 }
 public void Save(){
  Store(path);
  Current=this;LoadNotice="";
 }
 void Store(string dest){
  Validate();
  Directory.CreateDirectory(Path.GetDirectoryName(dest));
  string temp=dest+"."+Guid.NewGuid().ToString("N")+".tmp";
  try{
   File.WriteAllText(temp,new JavaScriptSerializer().Serialize(this),new UTF8Encoding(false));
   Parse(temp);
   if(File.Exists(dest))File.Replace(temp,dest,dest+".bak");else File.Move(temp,dest);
  }finally{if(File.Exists(temp))File.Delete(temp);}
 }
#endif
}
