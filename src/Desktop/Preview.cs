#if TESTING
using System;
using System.IO;
using System.Linq;
using System.Windows;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using System.Web.Script.Serialization;

// This entry point is compiled only by Build.ps1 -Preview. No windows are shown.
partial class DesktopRouter {
 static void Assert(bool condition,string message){
  if(!condition)throw new InvalidOperationException(message);
 }
 static void SaveWindow(Window window,string name){
  var root=(FrameworkElement)window.Content;
  var size=new Size(660,754);
  root.Measure(size);root.Arrange(new Rect(size));root.UpdateLayout();
  var bmp=new RenderTargetBitmap(660,754,96,96,PixelFormats.Pbgra32);
  bmp.Render(root);
  var encoder=new PngBitmapEncoder();
  encoder.Frames.Add(BitmapFrame.Create(bmp));
  using(var stream=File.Create(name))encoder.Save(stream);
 }
 static void TestConfig(){
  var serializer=new JavaScriptSerializer();
  var profile=new MachineProfile{
   LanGuid=Guid.NewGuid().ToString("B"),VmrunPath=@"C:\Example\vmrun.exe",VmxPath=@"C:\Example\Router.vmx",
   NatNetwork="192.168.57.0",Gateway="192.168.56.2"
  };
  Assert(MachineProfile.Parse(serializer.Serialize(profile)).Gateway==Link.Gateway,"Profile parsing");
  profile.NatNetwork="192.168.56.0";
  try{MachineProfile.Parse(serializer.Serialize(profile));throw new Exception("NAT overlap accepted");}
  catch(FormatException){}
  var prefs=new Prefs{ShowExits=false,AutoStart=false,IntervalSeconds=0,TimeoutMs=8000};
  prefs.Sites=Enumerable.Range(1,12).Select(i=>new ProbeSite("示例 "+i,"site"+i+".example")).ToArray();
  var copy=serializer.Deserialize<Prefs>(serializer.Serialize(prefs)).Validate();
  Assert(copy.Sites.Length==12&&copy.Sites[6].Url=="https://site7.example/"&&!copy.ShowExits&&
    !copy.AutoStart&&copy.TimeoutMs==8000&&copy.IntervalSeconds==0,"Settings serialization");
  var target=ExitTarget.All[0];
  Assert(target.Parse("h=api.openai.com\ncolo=NRT\nloc=US\n")=="US"&&
    target.Parse("h=chatgpt.com\nloc=JP")==null&&target.Parse("h=api.openai.com\nloc=JP\nloc=FR")==null&&
    target.Parse("h=api.openai.com\ncolo=HKG")==null,"Exit country parsing");
 }
 void RenderExamples(){
  Txt("WindowTitle").Text=Title+"  ·  离线示例";
  var state=new Link{
   Installed=true,TaskOk=true,TaskRunning=true,Active=true,HasState=true,NetworkReady=true,
   HasLan=true,DnsListening=true,DnsOk=true,KnownVm=true,Vm=true,LuciOk=true,BoxOk=true,
   Via=Link.Gateway,Dns=Link.Gateway,Local=Link.LocalLan,Main="192.0.2.1",Medium="Wi-Fi",UplinkState="active"
  };
  Paint(state);
  Assert(state.Confirmed&&Txt("RouterIp").Text=="192.168.56.2"&&round==null,"Offline active view");
  PaintCountry(new ExitSample{Code="JP",Ms=86,Status=200},"未知");
  var codes=new[]{"US","US","JP","SG","GB","HK"};
  var exitMs=new[]{173,165,91,116,221,58};
  for(int i=0;i<codes.Length;i++)
   PaintService(i,new ExitSample{Code=codes[i],Ms=exitMs[i],Status=200});
  var siteMs=new[]{95,28,156};
  for(int i=0;i<siteMs.Length;i++)probeResults[i]=new Latency{Ms=siteMs[i],Status=i==0?204:200};
  ShowProbePage(0);
  Txt("MeasureStamp").Text="示例数据";
  Assert(serviceRows.All(r=>r.Flag!=null&&r.Unit=="ms")&&Txt("Time1").Text=="28","Offline measurements");
  SaveWindow(window,"active.png");

  var settings=new PreferenceEditor(window);
  settings.Snapshot(0,"settings.png");settings.Snapshot(1,"sites.png");settings.Snapshot(2,"subnet.png");
  settings.TestEditing();

  state.Paused=true;state.Active=false;state.Local="192.0.2.24";state.Via=state.Dns=state.Main;
  state.HasState=state.TaskRunning=state.DnsListening=state.NetworkReady=state.DnsOk=false;
  state.LuciOk=state.BoxOk=false;state.UplinkState="";
  Paint(state);
  Assert(Txt("GeneralDelay").Text==""&&serviceRows.All(r=>r.Flag==null&&r.Delay==""),"Stale results after pause");
  PrepareProgress();ShowStep(2);UpdateClock(TimeSpan.FromSeconds(12));
  SaveWindow(window,"startup.png");

  var many=new Prefs();
  many.Sites=many.Sites.Concat(new[]{new ProbeSite("示例站点","https://site.example/")}).ToArray();
  Prefs.Current=many.Validate();LoadProbeSettings();
  probeResults[3]=new Latency{Ms=82,Status=200};
  ShowProbePage(1);
  Assert(Txt("Time0").Text=="82"&&probePage==1&&!Btn("ProbeNext").IsEnabled&&round==null,"Cached pagination");
 }
 [STAThread]static int Main(){
  try{
   string output=Path.Combine(AppDomain.CurrentDomain.BaseDirectory,"preview");
   Directory.CreateDirectory(output);
   Environment.CurrentDirectory=output;
   Link.InitializePreview();
   TestConfig();
   new Application();
   var app=new DesktopRouter();
   using(app.icon){app.RenderExamples();}
   Console.WriteLine("PASS: offline configuration, WPF views, cached probes and service badges");
   return 0;
  }catch(Exception ex){
   Console.Error.WriteLine(ex.ToString());
   return 1;
  }
 }
}
#endif
