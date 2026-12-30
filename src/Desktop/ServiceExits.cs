using System;
using System.Collections.Generic;
using System.Collections.ObjectModel;
using System.IO;
using System.Reflection;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media.Imaging;

// Only use the country returned by the requested hostname. Never substitute the
// general IP lookup, the selected node name, or the CDN's edge location.
sealed class ExitTarget {
 public readonly string Name,Host;
 ExitTarget(string name,string host){Name=name;Host=host;}
 internal static readonly ExitTarget[] All={
  new ExitTarget("OpenAI API","api.openai.com"),
  new ExitTarget("ChatGPT","chatgpt.com"),
  new ExitTarget("Claude","claude.ai"),
  new ExitTarget("Grok","grok.com"),
  new ExitTarget("Perplexity","www.perplexity.ai"),
  new ExitTarget("X (Twitter)","x.com")
 };
 internal string Parse(string text){
  if(text.Length>=4096||text.IndexOf('<')>=0)return null;
  bool ownHost=false;string country=null;
  using(var lines=new StringReader(text)){
   string line;
   while((line=lines.ReadLine())!=null){
    if(line.StartsWith("h=",StringComparison.Ordinal)){
     if(ownHost||!String.Equals(line.Substring(2),Host,StringComparison.OrdinalIgnoreCase))return null;
     ownHost=true;
    }
    if(line.StartsWith("loc=",StringComparison.Ordinal)){
     if(country!=null||!Regex.IsMatch(line,@"\Aloc=[A-Z]{2}\z"))return null;
     country=line.Substring(4);
    }
   }
  }
  return ownHost?country:null;
 }
 public ExitSample Query(CancellationToken cancel){
  var settings=Prefs.Current;
  return settings.ShowExits?Query(settings.TimeoutMs,cancel):null;
 }
 public ExitSample Query(int timeout,CancellationToken cancel){
  return LineTest.MeasureExit("https://"+Host+"/cdn-cgi/trace",Parse,timeout,cancel);
 }
}

sealed class CountryBadge {
 public readonly string Name;
 public readonly BitmapImage Image;
 static readonly Dictionary<string,CountryBadge> cache=new Dictionary<string,CountryBadge>();
 CountryBadge(string name,byte[] bytes){
  Name=name;
  using(var stream=new MemoryStream(bytes)){
   Image=new BitmapImage();
   Image.BeginInit();Image.CacheOption=BitmapCacheOption.OnLoad;Image.StreamSource=stream;
   Image.EndInit();Image.Freeze();
  }
 }
 // Only accessed from the WPF dispatcher, shared by all matching countries.
 public static CountryBadge Lookup(string code){
  if(String.IsNullOrEmpty(code))return null;
  CountryBadge badge;
  if(cache.TryGetValue(code,out badge))return badge;
  using(var data=new BinaryReader(Assembly.GetExecutingAssembly().GetManifestResourceStream("Flags.dat"),Encoding.UTF8)){
   while(data.BaseStream.Position<data.BaseStream.Length){
    var key=data.ReadString();var name=data.ReadString();int length=data.ReadInt32();
    if(key!=code){data.BaseStream.Seek(length,SeekOrigin.Current);continue;}
    badge=new CountryBadge(name,data.ReadBytes(length));cache[code]=badge;return badge;
   }
  }
  return null;
 }
}

sealed class ServiceRow {
 static readonly Dictionary<string,System.Windows.Media.ImageSource> logos=new Dictionary<string,System.Windows.Media.ImageSource>();
 public System.Windows.Media.ImageSource Logo {get;private set;}
 public string Tile {get;private set;}
 public Thickness Inset {get;private set;}
 static System.Windows.Media.ImageSource Brand(string host){
  System.Windows.Media.ImageSource src;
  if(logos.TryGetValue(host,out src))return src;
  if(host=="x.com"){
   var drawing=new System.Windows.Media.GeometryDrawing(System.Windows.Media.Brushes.Black,null,
    System.Windows.Media.Geometry.Parse("M14.234 10.162 22.977 0h-2.072l-7.591 8.824L7.251 0H.258l9.168 13.343L.258 24H2.33l8.016-9.318L16.749 24h6.993zm-2.837 3.299-.929-1.329L3.076 1.56h3.182l5.965 8.532.929 1.329 7.754 11.09h-3.182z"));
   src=new System.Windows.Media.DrawingImage(drawing);
  }else{
   string key=host=="api.openai.com"?"api":host=="chatgpt.com"?"chatgpt":host=="claude.ai"?"claude":host=="grok.com"?"grok":"perplexity";
   using(var stream=Assembly.GetExecutingAssembly().GetManifestResourceStream("brand."+key)){
    var b=new BitmapImage();b.BeginInit();b.CacheOption=BitmapCacheOption.OnLoad;
    b.DecodePixelWidth=80;b.StreamSource=stream;b.EndInit();src=b;
   }
  }
  src.Freeze();logos[host]=src;return src;
 }
 public string Title{get;private set;}
 public BitmapImage Flag{get;private set;}
 public string Place{get;private set;}
 public string Hint{get;private set;}
 public string Delay{get;private set;}
 public string Unit{get;private set;}
 public ServiceRow(ExitTarget site,ExitSample sample,string fallback){
  Title=site.Name;
  Logo=Brand(site.Host);Tile=site.Host=="chatgpt.com"?"#0A9F79":"Transparent";
  Inset=new Thickness(site.Host=="chatgpt.com"?2:site.Host=="x.com"?2:0);
  var badge=CountryBadge.Lookup(sample==null?null:sample.Code);
  Place=badge==null?fallback:badge.Name;
  Flag=badge==null?null:badge.Image;
  Delay=sample==null?"":sample.Value;
  Unit=sample==null?"":sample.Unit;
  Hint=site.Host+" · "+Place+(sample==null?"":" · "+sample.Hint)+(badge!=null?"\n该域名本次请求的出口地区，不代表账号或功能可用性。":
    fallback=="未知"?"\n该域名未返回可确认的国家或地区。":"");
 }
}

partial class DesktopRouter {
 readonly ObservableCollection<ServiceRow> serviceRows=new ObservableCollection<ServiceRow>();
 void InitServiceRows(){
  foreach(var site in ExitTarget.All)serviceRows.Add(new ServiceRow(site,null,"—"));
  Get<ItemsControl>("ServiceExits").ItemsSource=serviceRows;
 }
 void ResetServices(string state){
  for(int i=0;i<serviceRows.Count;i++)serviceRows[i]=new ServiceRow(ExitTarget.All[i],null,state);
 }
 void PaintService(int i,ExitSample sample){
  serviceRows[i]=new ServiceRow(ExitTarget.All[i],sample,"未知");
 }
 async Task QueryService(int i,int timeout,CancellationTokenSource source){
  var token=source.Token;
  ExitSample sample;
  try{sample=await Task.Run(()=>ExitTarget.All[i].Query(timeout,token));}
  catch(Exception){sample=new ExitSample{Error="检测失败"};}
  if(CurrentRound(source))PaintService(i,sample);
 }
}
