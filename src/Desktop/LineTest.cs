using System;
using System.IO;
using System.Linq;
using System.Net;
using System.Net.Cache;
using System.Text;
using System.Diagnostics;
using System.Threading;
using System.Threading.Tasks;
using System.Reflection;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using System.Globalization;
using System.Collections.Generic;
using System.Text.RegularExpressions;
using Shape=System.Windows.Shapes;

sealed class Latency {
 public long Ms;
 public string Error;
 public int Status;
}
sealed class ExitSample {
 public string Code,Host,Error;
 public int Status;
 public long Ms;
 public string Value { get { return Ms>0?Ms.ToString(CultureInfo.InvariantCulture):Error??"—"; } }
 public string Unit { get { return Ms>0?"ms":""; } }
 public string Hint { get { return (Status>0?"HTTP "+Status+" · ":"")+
   (Ms>0?Value+" ms，HTTPS 请求到收到响应头的用时，含建连和 TLS 握手。":Value); } }
 public override string ToString(){return (Code??"unknown")+" "+Value+" "+Unit;}
}
static class LineTest {
 public static string[] Sites { get { return Prefs.Current.Sites.Select(x=>x.Url).ToArray(); } }
 static HttpWebRequest Request(string url,int timeout) {
#if TESTING
  throw new InvalidOperationException("External requests are disabled in the offline preview.");
#else
  var r=(HttpWebRequest)WebRequest.Create(url);
  r.Proxy=null;r.KeepAlive=false;r.AllowAutoRedirect=false;
  r.UserAgent="OpenWrtRouter/1.7";r.Timeout=timeout;r.ReadWriteTimeout=timeout;
  r.CachePolicy=new RequestCachePolicy(RequestCacheLevel.NoCacheNoStore);
  return r;
#endif
 }
 public static Latency Probe(int index,CancellationToken cancel){
  var settings=Prefs.Current;
  if(index<0||index>=settings.Sites.Length)return new Latency{Error="无站点"};
  return Probe(settings.Sites[index].Url,settings.TimeoutMs,cancel);
 }
 static HttpWebResponse Headers(HttpWebRequest request){
  try{return (HttpWebResponse)request.GetResponse();}
  catch(WebException ex){
   var response=ex.Response as HttpWebResponse;
   if(response==null)throw;
   return response;
  }
 }
 internal static Latency Probe(string url,int timeout,CancellationToken cancel){
  if(cancel.IsCancellationRequested)return null;
  var result=new Latency();
  using(var limit=CancellationTokenSource.CreateLinkedTokenSource(cancel)){
   limit.CancelAfter(timeout);
   var watch=Stopwatch.StartNew();
   try{
    bool get=String.Equals(url,"https://www.google.com/generate_204",StringComparison.OrdinalIgnoreCase);
    while(true){
     limit.Token.ThrowIfCancellationRequested();
     var req=Request(url,timeout);
     req.Method=get?"GET":"HEAD";
     using(limit.Token.Register(req.Abort))
     using(var response=Headers(req)){
      int status=(int)response.StatusCode;
      // Some servers reject HEAD. Retry without following redirects, within the same deadline.
      if(!get&&(status==405||status==501)){get=true;continue;}
      watch.Stop();result.Status=status;
      if(status<200||status>=400)result.Error="HTTP "+status;
      else result.Ms=Math.Max(1,watch.ElapsedMilliseconds);
      break;
     }
    }
   }catch(WebException e){
    result.Error=e.Status==WebExceptionStatus.Timeout||watch.ElapsedMilliseconds>=timeout?"超时":
     e.Status==WebExceptionStatus.NameResolutionFailure?"解析失败":"未连通";
   }catch(Exception){result.Error="未连通";}
   if(cancel.IsCancellationRequested)return null;
   return limit.IsCancellationRequested?new Latency{Error="超时"}:result;
  }
 }
 // Take the time at the headers; only then read the country from this same response.
 internal static ExitSample MeasureExit(string url,Func<string,string> parse,int timeout,CancellationToken cancel){
  if(cancel.IsCancellationRequested)return null;
  var result=new ExitSample{Host=new Uri(url).Host};
  var watch=new Stopwatch();
  using(var limit=CancellationTokenSource.CreateLinkedTokenSource(cancel)){
   limit.CancelAfter(timeout);
   try{
    var req=Request(url,timeout);
    using(limit.Token.Register(req.Abort)){
     watch.Start();
     using(var resp=Headers(req)){
      watch.Stop();result.Ms=Math.Max(1,watch.ElapsedMilliseconds);result.Status=(int)resp.StatusCode;
      if(resp.StatusCode==HttpStatusCode.OK&&resp.ContentLength<8192){
       using(var reader=new StreamReader(resp.GetResponseStream(),Encoding.UTF8)){
        var chars=new char[8192];
        int count=reader.ReadBlock(chars,0,chars.Length);
        if(count<chars.Length)result.Code=parse(new string(chars,0,count));
       }
      }
     }
    }
   }catch(WebException e){
    result.Error=e.Status==WebExceptionStatus.Timeout||watch.ElapsedMilliseconds>=timeout?"超时":
     e.Status==WebExceptionStatus.NameResolutionFailure?"解析失败":"未连通";
   }catch(IOException){result.Error="读取失败";}catch(ObjectDisposedException){result.Error="未连通";}
   if(limit.IsCancellationRequested&&result.Ms==0)result.Error="超时";
   return cancel.IsCancellationRequested?null:result;
  }
 }
 public static ExitSample Country(CancellationToken cancel){
  var settings=Prefs.Current;
  return settings.ShowExits?Country(settings.TimeoutMs,cancel):null;
 }
 internal static ExitSample Country(int timeout,CancellationToken cancel){
  var first=MeasureExit("https://ipinfo.io/country",value=>{
   string country=value.Trim();
   return Regex.IsMatch(country,@"\A[A-Za-z]{2}\z")?country.ToUpperInvariant():null;
  },timeout,cancel);
  if(first==null||first.Code!=null||cancel.IsCancellationRequested)return first;
  return MeasureExit("https://api.ip.sb/geoip",value=>{
   var match=Regex.Match(value,"\"country_code\"\\s*:\\s*\"([A-Za-z]{2})\"");
   return match.Success?match.Groups[1].Value.ToUpperInvariant():null;
  },timeout,cancel);
 }
}
partial class DesktopRouter {
 static readonly string[] SignalBars={
  "M0,15 V11 H3 V15 Z","M5,15 V8 H8 V15 Z","M10,15 V5 H13 V15 Z","M15,15 V1 H18 V15 Z"};
 string routeKey;
 bool measuring;
 DateTime due=DateTime.MinValue;
 CancellationTokenSource round;
 const int SitesPerPage=3;
 Prefs probeSettings;
 Latency[] probeResults;
 int probePage;
 bool probeAfterSave;
 void InitProbes(){
  Btn("ProbePrev").Click+=(s,e)=>ShowProbePage(probePage-1);
  Btn("ProbeNext").Click+=(s,e)=>ShowProbePage(probePage+1);
  LoadProbeSettings();
 }
 void LoadProbeSettings(){
  probeSettings=Prefs.Current;
  probeResults=new Latency[probeSettings.Sites.Length];
  int interval=probeSettings.IntervalSeconds;
  Txt("MeasureStamp").ToolTip=interval==0?"手动模式，点击“重新检测”更新结果。":
    "窗口可见时每 "+interval+" 秒自动检测一次。";
  Btn("Refresh").ToolTip=probeSettings.ShowExits?"检测所有站点延迟，接管时同时检测出口":"检测所有站点延迟";
  PaintCountry(null,"—");ResetServices("—");ShowProbePage(0);
 }
 void ApplyProbeSettings(){
  StopProbes();LoadProbeSettings();
  probeAfterSave=true;
  if(!busy&&!exiting){
   if(current!=null)CheckProbes(current,true);
   else Refresh();
  }
 }
 // Pagination only renders the current round's cache. All results are applied on the dispatcher.
 void ShowProbePage(int page){
  int total=probeResults.Length,pages=(total+SitesPerPage-1)/SitesPerPage;
  probePage=Math.Max(0,Math.Min(page,pages-1));
  int first=probePage*SitesPerPage,count=Math.Min(SitesPerPage,total-first);
  Get<UniformGrid>("ProbeCells").Columns=count;
  Get<Grid>("ProbeThirds").Visibility=count==3?Visibility.Visible:Visibility.Collapsed;
  Get<Border>("ProbeHalf").Visibility=count==2?Visibility.Visible:Visibility.Collapsed;
  Get<Border>("ProbePager").Visibility=pages>1?Visibility.Visible:Visibility.Collapsed;
  Btn("ProbePrev").IsEnabled=probePage>0;
  Btn("ProbeNext").IsEnabled=probePage+1<pages;
  Txt("ProbePage").Text=(probePage+1)+" / "+pages;
  for(int slot=0;slot<SitesPerPage;slot++){
   Txt("Site"+slot).MaxWidth=(pages>1?436.0:558.0)/count-18;
   PaintProbe(slot,slot<count?probeResults[first+slot]:null);
  }
 }
 void PaintCountry(ExitSample sample,string fallback){
  bool disabled=probeSettings!=null&&!probeSettings.ShowExits;
  if(disabled){sample=null;fallback="未开启";}
  var badge=CountryBadge.Lookup(sample==null?null:sample.Code);
  Get<Image>("CountryFlag").Source=badge==null?null:badge.Image;
  Get<Border>("FlagHolder").Visibility=badge==null?Visibility.Collapsed:Visibility.Visible;
  Txt("Place").Text=badge==null?fallback:badge.Name;
  Txt("GeneralDelay").Text=sample==null?"":sample.Value;
  Txt("GeneralUnit").Text=sample==null?"":sample.Unit;
  Get<StackPanel>("ExitLine").ToolTip=disabled?"可在设置中开启出口检测。":sample==null?"接管时检测通用出口，直连时不查询。":
    sample.Host+" · "+Txt("Place").Text+" · "+sample.Hint+"\n通用查询的出口地区，各服务的实际分流见下方。";
 }
 void PaintProbe(int n,Latency sample){
  int index=probePage*SitesPerPage+n;
  var label=Txt("Time"+n);var units=Txt("Unit"+n);var bars=Get<Shape.Path>("Bars"+n);
  var group=Get<StackPanel>("Probe"+n);
  if(index>=probeResults.Length){
   group.Visibility=Visibility.Collapsed;group.ToolTip=null;
   Txt("Site"+n).Text=label.Text=units.Text="";bars.Data=null;return;
  }
  group.Visibility=Visibility.Visible;
  var site=probeSettings.Sites[index];
  var uri=new Uri(site.Url);
  string name=String.IsNullOrWhiteSpace(site.Title)?uri.Host:site.Title;
  Txt("Site"+n).Text=name.EndsWith("延迟",StringComparison.Ordinal)?name:name+" 延迟";
  string protocol=uri.Scheme=="https"?"HTTPS 请求至收到响应头，含建连和 TLS 握手":"HTTP 请求至收到响应头，含建连";
  string info=name+"\n"+uri.Host+" · "+protocol;
  if(sample!=null&&sample.Status!=0)info+=" · HTTP "+sample.Status;
  group.ToolTip=new TextBlock{Text=info,MaxWidth=330,TextWrapping=TextWrapping.Wrap};
  if(sample==null||sample.Error!=null){
   label.Text=sample==null?(measuring?"检测中":"—"):sample.Error;
   label.FontSize=14;label.Foreground=ColorOf(sample==null?"#718499":"#B84736");
   units.Text="";bars.Data=null;return;
  }
  int level=sample.Ms<120?4:sample.Ms<350?3:sample.Ms<900?2:1;
  bars.Fill=ColorOf(level>=3?"#069675":level==2?"#D58A16":"#D35E3C");
  bars.Data=Geometry.Parse(string.Join(" ",SignalBars,0,level));
  label.Text=sample.Ms.ToString(CultureInfo.InvariantCulture);label.FontSize=19;label.Foreground=ColorOf("#142E42");
  units.Text="ms";
 }
 void StopProbes(){
  var previous=round;round=null;
  if(previous!=null)previous.Cancel();
  measuring=false;routeKey=null;due=DateTime.MinValue;
  Array.Clear(probeResults,0,probeResults.Length);
  ResetServices("—");
 }
 bool CurrentRound(CancellationTokenSource source){
  return round==source&&!source.IsCancellationRequested&&!exiting;
 }
 bool Shown(){
#if TESTING
  return false;
#else
  return window.IsVisible&&window.WindowState!=WindowState.Minimized&&!exiting;
#endif
 }
 void CheckProbes(Link link,bool force){
  // A new physical uplink can leave the VMnet1 address, gateway and DNS unchanged.
  string key=link.UplinkKey+"|"+link.Local+"|"+link.Via+"|"+link.Dns+"|"+link.Proxy+"|"+link.Paused+"|"+link.HasState+"|"+link.Confirmed;
  if(key!=routeKey){
   StopProbes();routeKey=key;
   ShowProbePage(probePage);
   PaintCountry(null,link.Confirmed?"待检测":link.Active?"等待验证":"未使用代理");
   if(probeSettings.ShowExits&&link.Active)ResetServices(link.Confirmed?"待检测":"待验证");
   Txt("MeasureStamp").Text=probeSettings.IntervalSeconds==0?"手动检测":"";
   Btn("Refresh").IsEnabled=true;Txt("RefreshText").Text="重新检测";
  }
  if(Shown()&&!busy&&!measuring&&(force||probeAfterSave||(probeSettings.IntervalSeconds>0&&DateTime.UtcNow>=due))){
   probeAfterSave=false;
   RunProbes(link.Confirmed&&probeSettings.ShowExits);
  }
 }
 async Task RunOne(int index,string url,int timeout,CancellationTokenSource source){
  var token=source.Token;
  var result=await Task.Run(()=>LineTest.Probe(url,timeout,token));
  if(!CurrentRound(source))return;
  probeResults[index]=result;
  if(index/SitesPerPage==probePage)PaintProbe(index%SitesPerPage,result);
 }
 async Task Geo(int timeout,CancellationTokenSource source){
  var token=source.Token;
  var sample=await Task.Run(()=>LineTest.Country(timeout,token));
  if(CurrentRound(source))PaintCountry(sample,"未知");
 }
 async void RunProbes(bool country){
  var settings=probeSettings;
  measuring=true;var src=new CancellationTokenSource();round=src;
  Btn("Refresh").IsEnabled=false;Txt("RefreshText").Text="检测中";Txt("MeasureStamp").Text="";
  try{
   Array.Clear(probeResults,0,probeResults.Length);
   ShowProbePage(probePage);
   var jobs=new List<Task>();
   for(int i=0;i<settings.Sites.Length;i++)jobs.Add(RunOne(i,settings.Sites[i].Url,settings.TimeoutMs,src));
   if(country){
    PaintCountry(null,"检测中");ResetServices("检测中");
    jobs.Add(Geo(settings.TimeoutMs,src));
    for(int i=0;i<ExitTarget.All.Length;i++)jobs.Add(QueryService(i,settings.TimeoutMs,src));
   }
   await Task.WhenAll(jobs);
   if(CurrentRound(src))Txt("MeasureStamp").Text=DateTime.Now.ToString("HH:mm:ss")+" 更新";
  }catch{if(CurrentRound(src))Txt("MeasureStamp").Text="检测未完成";}
  finally{
   if(CurrentRound(src)){
    round=null;measuring=false;due=DateTime.UtcNow.AddSeconds(settings.IntervalSeconds);
    Btn("Refresh").IsEnabled=true;Txt("RefreshText").Text="重新检测";
   }
   src.Dispose();
  }
 }
}
