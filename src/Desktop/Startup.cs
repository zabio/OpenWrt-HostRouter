using System;
using System.Diagnostics;
using System.IO;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using System.Windows.Media.Animation;
using System.Windows.Threading;
using Shape=System.Windows.Shapes;

partial class DesktopRouter {
 int operation,step=-1;
 bool starting,cancelRequested;
 static readonly string[] titles={"正在检查运行环境","正在启动 OpenWrt","等待 OpenWrt 就绪","正在验证网络接管","旁路由已接管"};
 static readonly string[] hints={
  "检查 VMware、VMnet1 和本机网络服务",
  "正在后台启动虚拟机，无需手动打开 VMware",
  "等待网关和 DNS 可用，期间保留原网络",
  "正在检查网卡桥接、Windows 网关和外网连接",
  "网关和 DNS 已切换，本机通过 OpenWrt 上网"
 };
 static void Record(string item){
#if !TESTING
  try{
   string dir=Prefs.Folder;
   Directory.CreateDirectory(dir);
   string file=Path.Combine(dir,"startup.log");
   var info=new FileInfo(file);
   if(info.Exists&&info.Length>131072)File.WriteAllText(file,"");
   File.AppendAllText(file,DateTime.Now.ToString("yyyy-MM-dd HH:mm:ss.fff")+"  "+item+Environment.NewLine);
  }catch{}
#endif
 }
 void UpdateClock(TimeSpan elapsed){
  Txt("Elapsed").Text=(step==4?"共用时 ":"已等待 ")+elapsed.ToString(@"mm\:ss");
 }
 void PrepareProgress(){
  StopProbes();
  Btn("Refresh").IsEnabled=false;Txt("RefreshText").Text="重新检测";
  Txt("MeasureStamp").Text="等待网络";PaintCountry(null,"等待接管");
  for(int k=0;k<3;k++){PaintProbe(k,null);Txt("Time"+k).Text="—";}
  Btn("VmStart").Visibility=Visibility.Collapsed;
  SetAction("取消接管",false);
  Btn("Switch").IsEnabled=true;Btn("Switch").ToolTip="取消本次接管，切回直连并保持虚拟机运行";
  if(tray!=null){trayToggle.Enabled=true;trayStart.Visible=false;}
  Get<Grid>("NetworkDiagram").Visibility=Visibility.Collapsed;
  Get<Grid>("StartupProgress").Visibility=Visibility.Visible;
  step=-1;UpdateClock(TimeSpan.Zero);ShowStep(0);
 }
 void SetProgressText(string title,string note){
  Txt("Headline").Text=title;Txt("Summary").Text=note;Txt("Summary").ToolTip=note;
  if(tray!=null)tray.Text=Title+" · "+title;
 }
 void ShowStep(int n){
  if(step==n||cancelRequested)return;
  step=n;Record(titles[n]);
  SetProgressText(titles[n],hints[n]);
  Get<Border>("DotBg").Background=ColorOf(n==4?"#DDF7F0":"#DAF2F0");
  Get<Shape.Ellipse>("Dot").Fill=ColorOf(n==4?"#0AA880":"#079188");
  Txt("StepCount").Text=n==4?"4 项检查已完成":String.Format("启动进度   {0} / 4",n+1);
  for(int k=0;k<4;k++){
   bool done=k<n,live=k==n;
   Get<Border>("Segment"+k).Background=ColorOf(done?"#0BAD87":live?"#CCEFE7":"#E4EBF0");
   var pulse=Get<Border>("Pulse"+k);
   pulse.Visibility=live?Visibility.Visible:Visibility.Collapsed;
   var transform=(TranslateTransform)pulse.RenderTransform;
   transform.BeginAnimation(TranslateTransform.XProperty,live?new DoubleAnimation(0,98,TimeSpan.FromSeconds(1.15)){
     AutoReverse=true,RepeatBehavior=RepeatBehavior.Forever
   }:null);
   Get<Border>("IndexBg"+k).Background=ColorOf(done?"#0AA880":live?"#D6F5EA":"#E6EDF3");
   Txt("Index"+k).Foreground=ColorOf(live?"#067457":"#64768A");
   Txt("Index"+k).Visibility=done?Visibility.Collapsed:Visibility.Visible;
   Get<Shape.Path>("Check"+k).Visibility=done?Visibility.Visible:Visibility.Collapsed;
   Txt("Step"+k).Foreground=ColorOf(done||live?"#05725D":"#718398");
   Txt("Step"+k).FontWeight=live?FontWeights.SemiBold:FontWeights.Normal;
  }
 }
 void DisableCancel(){
  Btn("Switch").IsEnabled=false;
  if(tray!=null)trayToggle.Enabled=false;
 }
 void CancelStartup(){
  if(cancelRequested||!Btn("Switch").IsEnabled)return;
  cancelRequested=true;DisableCancel();Record("取消接管");
  Txt("SwitchText").Text="请稍候";
  SetProgressText("正在取消接管","将使用原网关直连，已启动的虚拟机会继续运行");
 }
 async Task<Link> ConnectRouter(Stopwatch clock){
  var s=await Task.Run(()=>Link.Read(false));
  if(cancelRequested||exiting)return null;
  PaintDetails(s);
  if(!s.Installed||!s.TaskOk)throw new Exception("未找到本机旁路由服务，请检查计划任务和安装目录。");
  if(!s.HasLan)throw new Exception("VMnet1 未就绪，请检查 VMware 仅主机网卡后重新打开助手。");
  if(s.Confirmed){Record("已在接管，跳过启动");return s;}
  bool pausedAtStart=s.Paused,requested=false;
  bool running=await Task.Run(()=>Link.Running());
  if(cancelRequested||exiting)return null;
  if(!running){
   ShowStep(1);Txt("VmLabel").Text="正在启动虚拟机";
   await Task.Run((Action)Link.Boot);
  }else Record("虚拟机已运行");
  if(cancelRequested||exiting)return null;
  ShowStep(2);
  string previousIssue=null;
  while(!exiting&&!cancelRequested&&clock.Elapsed.TotalSeconds<180){
   s=await Task.Run(()=>Link.Read(false));
   if(cancelRequested||exiting)return null;
   if(!s.HasLan)throw new Exception("VMnet1 已断开。请检查仅主机网卡后重新打开助手。");
   if(s.Paused&&(!pausedAtStart||requested)){Record("检测到手动暂停");return null;}
   if(!s.Paused)pausedAtStart=false;
   s.KnownVm=s.Vm=true;PaintDetails(s);
   ShowStep(s.Active||s.HasState||(!s.Paused&&s.DnsListening&&s.TaskRunning)?3:2);
   if(s.Confirmed)return s;
   string title,note;
   bool status=UplinkMessage(s,out title,out note);
   if(status)SetProgressText(title,note);
   else SetProgressText(titles[step],hints[step]);
   // The monitor keeps retrying in direct mode. Keep the UI usable for authentication or a network change.
   bool issue=status&&!s.Active&&!s.HasState&&s.UplinkState!="vm"&&s.UplinkState!="waiting"&&s.UplinkState!="checking";
   if(issue&&previousIssue==s.UplinkState){Record("等待网络恢复 "+s.UplinkState);return s;}
   previousIssue=issue?s.UplinkState:null;
   if(!requested&&s.TaskOk&&s.DnsListening&&(s.Paused||!s.TaskRunning)){
    requested=true;Record("请求启动网络监测");
    SetProgressText(titles[2],"正在启用网络监测，如有管理员提示请选择“是”");
    await Task.Run(()=>Link.Change(true,false));
    if(cancelRequested||exiting)return null;
    SetProgressText(titles[2],"正在检查网关和 DNS 能否正常解析域名");
   }
   await Task.Delay(850);
  }
  if(exiting||cancelRequested)return null;
  throw new TimeoutException("等待 3 分钟后仍未确认接管。请查看运行日志，检查虚拟机网络。可双击桌面程序重试，或暂停自动接管。");
 }
 async void StartRouter(){
  if(busy||exiting)return;
  busy=starting=true;operation++;cancelRequested=false;
  var clock=Stopwatch.StartNew();
  var tick=new DispatcherTimer{Interval=TimeSpan.FromMilliseconds(300)};
  tick.Tick+=(o,e)=>UpdateClock(clock.Elapsed);
  Link result=null;Exception error=null;
  try{
   PrepareProgress();tick.Start();
   result=await ConnectRouter(clock);
   if(exiting)return;
   DisableCancel();
   if(cancelRequested){
    var state=await Task.Run(()=>Link.Read(false));
    if(state.Installed&&state.TaskOk&&(!state.Paused||state.HasState||state.Active))
     await Task.Run(()=>Link.Change(false));
   }else if(result!=null&&result.Confirmed&&step>0){
    tick.Stop();ShowStep(4);UpdateClock(clock.Elapsed);
    Txt("SwitchText").Text="已完成";
    await Task.Delay(850);
   }
  }catch(Exception e){error=e;Record("启动未完成 "+e.GetType().Name);}
  finally{
   tick.Stop();clock.Stop();busy=starting=false;
   if(!exiting){
    if(step>=0&&step<4)((TranslateTransform)Get<Border>("Pulse"+step).RenderTransform).BeginAnimation(TranslateTransform.XProperty,null);
    Get<Grid>("StartupProgress").Visibility=Visibility.Collapsed;
    Get<Grid>("NetworkDiagram").Visibility=Visibility.Visible;
    if(result!=null&&!cancelRequested&&error==null)Paint(result);
    else Refresh();
   }
  }
  if(error!=null&&!exiting)ShowError(error);
 }
}
