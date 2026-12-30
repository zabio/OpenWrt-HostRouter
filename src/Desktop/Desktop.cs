using System;
using System.ComponentModel;
using System.Linq;
using System.IO;
using System.Diagnostics;
using System.Threading;
using System.Threading.Tasks;
using System.Reflection;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using System.Windows.Input;
using System.Windows.Markup;
using System.Windows.Threading;
using Forms=System.Windows.Forms;
using D=System.Drawing;
using Shape=System.Windows.Shapes;

partial class DesktopRouter {
 const string Title="OpenWrt 旁路由助手";
 const string HelpFile=Link.Home+"USAGE.md";
 Window window;
 Forms.NotifyIcon tray;
 Forms.ToolStripMenuItem trayToggle,trayStart;
 D.Icon icon;
 DispatcherTimer timer;
 bool busy,reading,exiting;
 Link current;
 T Get<T>(string name) where T:class{return (T)window.FindName(name);}
 TextBlock Txt(string name){return Get<TextBlock>(name);}
 Button Btn(string name){return Get<Button>(name);}
 static SolidColorBrush ColorOf(string s){var b=new SolidColorBrush((Color)ColorConverter.ConvertFromString(s));b.Freeze();return b;}
 public DesktopRouter(){
#if !TESTING
  System.Net.ServicePointManager.SecurityProtocol=System.Net.SecurityProtocolType.Tls12;
#endif
  using(var input=Assembly.GetExecutingAssembly().GetManifestResourceStream("Main.xaml"))window=(Window)XamlReader.Load(input);
  icon=D.Icon.ExtractAssociatedIcon(Assembly.GetExecutingAssembly().Location);
  var bmp=System.Windows.Interop.Imaging.CreateBitmapSourceFromHIcon(icon.Handle,Int32Rect.Empty,BitmapSizeOptions.FromEmptyOptions());
  window.Icon=bmp;Get<Image>("Logo").Source=bmp;
  InitServiceRows();InitProbes();
  Btn("Settings").Click+=(s,e)=>OpenSettings();
  var area=SystemParameters.WorkArea;double scale=Math.Min(1,Math.Min((area.Height-16)/window.Height,(area.Width-16)/window.Width));
  window.Width*=scale;window.Height*=scale;
  Get<Grid>("Top").MouseLeftButtonDown+=(s,e)=>{if(e.ButtonState==MouseButtonState.Pressed)window.DragMove();};
  Btn("Hide").Click+=(s,e)=>HideWindow();Btn("Minimize").Click+=(s,e)=>window.WindowState=WindowState.Minimized;
  Btn("Switch").Click+=(s,e)=>Toggle();Btn("Refresh").Click+=(s,e)=>{if(!busy&&current!=null)CheckProbes(current,true);else Refresh();};
  Btn("Luci").Click+=(s,e)=>Open(Link.Luci);Btn("Box").Click+=(s,e)=>Open(Link.Box);
  Btn("Logs").Click+=(s,e)=>Open(Link.Home+"routing.log");
  Btn("Help").Click+=(s,e)=>{if(File.Exists(HelpFile))Open(HelpFile);else MessageBox.Show(window,"启用自动旁路由后，虚拟机可用时自动接管本机网络。暂停后恢复原网关并关闭系统代理。关闭窗口仅收起到托盘。",Title);};
  Btn("VmStart").Click+=(s,e)=>Boot();
  window.Closing+=(s,e)=>{if(!exiting&&tray!=null){e.Cancel=true;HideWindow();}};
  window.Closed+=(s,e)=>{StopProbes();if(timer!=null)timer.Stop();if(tray!=null){tray.Visible=false;tray.Dispose();}icon.Dispose();};
 }
 void Open(string target){
  try{
   if(target==Link.Box||target==Link.Luci)Process.Start(new ProcessStartInfo(target){UseShellExecute=true});
   else {
    if(!File.Exists(target))throw new FileNotFoundException("文件尚未生成。");
    Process.Start(Path.Combine(Environment.SystemDirectory,"notepad.exe"),"\""+target+"\"");
   }
  }catch(Exception e){ShowError(e);}
 }
 void ShowError(Exception e){
  ShowWindow();
  var w=e as Win32Exception;
  string message=w!=null&&w.NativeErrorCode==1223?"已取消管理员授权，未完成切换。":e.Message;
  MessageBox.Show(window,message,Title,MessageBoxButton.OK,MessageBoxImage.Information);
 }
 void SetAction(string caption,bool enable){
  Txt("SwitchText").Text=caption;
  Btn("Switch").Background=ColorOf(enable?"#04795F":"#142E42");
  Get<Shape.Path>("SwitchIcon").Data=Geometry.Parse(enable?"M1,0 L13,7 L1,14 Z":"M0,0 H4 V14 H0 Z M9,0 H13 V14 H9 Z");
  if(trayToggle!=null)trayToggle.Text=caption;
 }
 static bool UplinkMessage(Link s,out string title,out string desc){
  title=desc=null;
  if(s.Paused||!s.TaskRunning)return false;
  string name=s.Medium==""?"当前网络":s.Medium;
  switch(s.UplinkState){
   case "offline":title="等待网络连接";desc="请连接 Wi-Fi 或插入网线，联网后将自动重试";break;
   case "conflict":title="网络地址重叠";desc="当前网络与虚拟网段重叠，请换一个网络";break;
   case "unbound":title="网卡未启用桥接";desc="请在 "+name+" 网卡属性中勾选 VMware Bridge Protocol";break;
   case "waiting":title="等待网络稳定";desc=name+" 连接稳定后将自动重试接管";break;
   case "mismatch":title="桥接网络不匹配";desc="请在 VMware 中将 VMnet0 桥接到 "+name+" 网卡";break;
   case "portal":title="桥接联网验证失败";desc="请用浏览器完成上网认证，或更换网络后重试";break;
   case "checking":title="正在验证网络";desc="正在检查 "+name+" 的桥接、网关和外网连接";break;
   case "error":title="网络接管未完成";desc="后台将自动重试，持续失败请查看运行日志";break;
   case "vm":title="等待 OpenWrt 就绪";desc="请检查虚拟机、VMnet1 和 OpenWrt 的 DNS 服务";break;
   default:return false;
  }
  return true;
 }
 public void Paint(Link s){
  current=s;
  string title,desc,fg,bg;
  bool ok=s.Confirmed;
  bool paused=s.Paused&&!s.Active&&!s.HasState;
  bool turnOn=paused||(!s.Active&&!s.TaskRunning&&!s.HasState);
  fg=ok?"#0AA880":paused?"#6D7E95":"#D68A16";
  bg=ok?"#DDF7F0":paused?"#E7EDF5":"#FEF0CE";
  if(!s.Installed||!s.TaskOk){title="未连接本机服务";desc="请检查 OpenWrt Host Router 计划任务和安装目录";}
  else if(paused){title="旁路由已暂停";desc=s.Proxy!="已关闭"?"检测到系统代理已由其他程序开启":
    s.Via=="—"?"当前没有可用网关，系统代理已关闭":"本机通过原网关直连，不使用系统代理";}
  else if(ok){title="旁路由已接管";desc="本机通过 OpenWrt 上网，连接中断时自动回退";}
  else if(!UplinkMessage(s,out title,out desc)){
   if(s.Active&&!s.DnsOk){title="请检查 DNS";desc="网关已切换，DNS 尚未指向 OpenWrt";}
   else if(s.HasState||s.Active){title="正在核对路由";desc="路由与后台状态不一致，可暂停恢复原网络";}
   else if(!s.TaskRunning){title="自动接管未运行";desc="点击启用，启动后台网络监测";}
   else if(!s.Vm){title="等待虚拟机";desc="当前使用原网络，OpenWrt 就绪后将自动接管";}
   else{title="等待自动接管";desc="当前使用原网络，请检查虚拟机的网络或查看日志";}
  }
  Txt("Headline").Text=title;Txt("Summary").Text=desc;Txt("Summary").ToolTip=desc;
  Get<Border>("DotBg").Background=ColorOf(bg);Get<Shape.Ellipse>("Dot").Fill=ColorOf(fg);
  var line=ColorOf(s.Active?"#0DAB87":"#8CA0B6");
  foreach(var key in new[]{"Flow1","Flow2"})Get<Shape.Path>(key).Stroke=line;
  foreach(var key in new[]{"Arrow1","Arrow2"})Get<Shape.Path>(key).Fill=line;
  Get<Border>("RouterTile").Background=ColorOf(bg);Get<Shape.Path>("RouterDrawing").Stroke=ColorOf(ok?"#078569":fg);
  string primary=s.Medium==""?"主路由":"主路由 · "+s.Medium;
  bool direct=!s.Active&&s.Main!="—"&&s.Via==s.Main;
  bool showPrimary=s.Active||(!direct&&s.Main!="—");
  Txt("LocalIp").Text=s.Local;Txt("RouterTitle").Text=s.Active?"OpenWrt":direct?primary:"当前网关";Txt("RouterIp").Text=s.Via;
  Txt("LastTitle").Text=showPrimary?primary:"网络出口";
  Txt("LastIp").Text=showPrimary?s.Main:s.Via=="—"?"未连接":s.Proxy=="已关闭"?"直连":"原网络";
  PaintDetails(s);
  Btn("VmStart").Visibility=!s.Vm?Visibility.Visible:Visibility.Collapsed;
  CheckProbes(s,false);
  Btn("Switch").IsEnabled=s.Installed&&s.TaskOk&&!busy;Btn("VmStart").IsEnabled=!busy;
  SetAction(turnOn?"启用接管":s.Active||s.HasState?"暂停接管":"暂停自动接管",turnOn);
  Btn("Switch").ToolTip=turnOn?"启动 OpenWrt 并自动接管本机网络":"恢复原网关和 DNS，关闭系统代理";
  if(tray!=null){trayToggle.Enabled=Btn("Switch").IsEnabled;trayStart.Visible=!s.Vm;trayStart.Enabled=!busy;tray.Text=Title+" · "+title;}
 }
 void PaintDetails(Link s){
  Txt("Dns").Text=s.Dns;Txt("Proxy").Text=s.Proxy;
  PaintPanel("Luci",Link.Luci,s.LuciOk);PaintPanel("Box",Link.Box,s.BoxOk);
  Txt("VmLabel").Text=s.LuciOk&&s.BoxOk?"虚拟机在线   ·   VMnet1":s.Vm?"虚拟机运行中，部分服务未连接":s.KnownVm?"虚拟机已关机":"未连接到虚拟机";
  Get<Shape.Ellipse>("VmDot").Fill=ColorOf(s.LuciOk&&s.BoxOk?"#0AAA83":"#D68A16");
 }
 bool ShouldEnable(){return !current.Active&&!current.HasState&&(current.Paused||!current.TaskRunning);}
 async void Refresh(){
  if(busy||reading||exiting)return;
  reading=true;int id=operation;
  try{var s=await Task.Run(()=>Link.Read());if(!busy&&!exiting&&id==operation)Paint(s);}
  catch(Exception e){if(busy||exiting||id!=operation)return;Txt("Headline").Text="读取网络状态失败";Txt("Summary").Text=e.Message;Btn("Switch").IsEnabled=false;if(tray!=null)trayToggle.Enabled=false;}
  finally{reading=false;}
 }
 void Toggle(){
  if(editor!=null)return;
  if(starting){CancelStartup();return;}
  if(busy||current==null||!Btn("Switch").IsEnabled)return;
  if(ShouldEnable())StartRouter();
  else DoWork("正在切换到直连…",()=>Link.Change(false));
 }
 void Boot(){ShowWindow(false);StartRouter();}
 async void DoWork(string message,Action work){
  operation++;
  busy=true;StopProbes();Btn("Refresh").IsEnabled=false;Txt("MeasureStamp").Text="网络切换中";PaintCountry(null,"—");for(int k=0;k<3;k++)PaintProbe(k,null);Btn("Switch").IsEnabled=false;Btn("VmStart").IsEnabled=false;
  if(tray!=null){trayToggle.Enabled=false;trayStart.Enabled=false;}
  Txt("Headline").Text=message;Txt("Summary").Text="请等待操作完成，网络状态将自动更新";
  Txt("SwitchText").Text="请稍候";
  try{await Task.Run(work);}catch(Exception e){if(!exiting)ShowError(e);}
  finally{busy=false;Refresh();}
 }
 void HideWindow(){
  if(tray==null)return;
  window.Hide();timer.Interval=TimeSpan.FromSeconds(16);
 }
 void ShowWindow(bool refresh=true){
  if(!window.IsVisible)window.Show();
  window.WindowState=WindowState.Normal;window.Activate();
  if(timer!=null)timer.Interval=TimeSpan.FromSeconds(5);if(refresh)Refresh();
 }
 void TrayInit(){
  var m=new Forms.ContextMenuStrip();
  m.Font=new D.Font("Microsoft YaHei UI",9.5f);
  m.Items.Add("打开旁路由助手",null,(s,e)=>ShowWindow());
  m.Items.Add("设置",null,(s,e)=>OpenSettings());
  m.Items.Add(new Forms.ToolStripSeparator());
  trayToggle=new Forms.ToolStripMenuItem("检测中",null,(s,e)=>Toggle()){Enabled=false};
  trayStart=new Forms.ToolStripMenuItem("启动虚拟机并接管",null,(s,e)=>Boot()){Visible=false};
  m.Items.Add(trayToggle);m.Items.Add(trayStart);
  m.Items.Add("OpenWrt 管理后台",null,(s,e)=>Open(Link.Luci));m.Items.Add("Open-Box 管理面板",null,(s,e)=>Open(Link.Box));
  m.Items.Add("运行日志",null,(s,e)=>Open(Link.Home+"routing.log"));m.Items.Add(new Forms.ToolStripSeparator());
  m.Items.Add("退出助手（保留网络设置）",null,(s,e)=>{exiting=true;window.Close();});
  tray=new Forms.NotifyIcon{Icon=icon,Text=Title,ContextMenuStrip=m,Visible=true};
  tray.MouseClick+=(s,e)=>{if(e.Button==Forms.MouseButtons.Left)ShowWindow();};
  m.Opening+=(s,e)=>Refresh();
 }
 public void Run(EventWaitHandle signal){
  TrayInit();timer=new DispatcherTimer{Interval=TimeSpan.FromSeconds(5)};timer.Tick+=(s,e)=>Refresh();
  bool firstLoad=true;
  window.Loaded+=(s,e)=>{if(!firstLoad)return;firstLoad=false;timer.Start();OpenFromDesktop();};
  var wait=ThreadPool.RegisterWaitForSingleObject(signal,(s,t)=>window.Dispatcher.BeginInvoke(new Action(()=>{if(!exiting){ShowWindow(false);OpenFromDesktop();}})),null,-1,false);
  try{Application.Current.Run(window);}finally{wait.Unregister(null);}
 }
#if !TESTING
 [STAThread]static void Main(){
  try{
   // Validate deployment before loading preferences or notifying an existing instance.
   try{Link.InitializeInstalled();}
   catch(Exception){
    MessageBox.Show("请先按照 README 部署本机服务，并检查 machine.json、VMnet1、虚拟机路径和计划任务。","尚未完成部署",MessageBoxButton.OK,MessageBoxImage.Information);
    return;
   }
   bool first;
   using(var signal=new EventWaitHandle(false,EventResetMode.AutoReset,@"Local\OpenWrtHostRouter-Desktop-v2",out first)){
    if(!first){signal.Set();return;}
    Prefs.LoadInstalled();
    new Application();new DesktopRouter().Run(signal);
   }
  }catch(Exception e){MessageBox.Show(e.Message,Title,MessageBoxButton.OK,MessageBoxImage.Error);}
 }
#endif
}
