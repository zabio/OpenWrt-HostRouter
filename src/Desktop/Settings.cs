using System;
using System.Linq;
using System.IO;
using System.Net;
using System.Text;
using System.Globalization;
using System.Diagnostics;
using System.Collections.Generic;
using System.ComponentModel;
using System.Reflection;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using System.Windows.Automation;
using System.Windows.Input;
using System.Windows.Markup;

partial class DesktopRouter {
 PreferenceEditor editor;
 void PaintPanel(string name,string url,bool online){
  var u=new Uri(url);
  string label=Prefs.Display(url);
  Txt(name+"Sub").Text=label+(u.Host!=Link.Gateway||online?"":"  ·  未连接");
  Btn(name).ToolTip=u.GetLeftPart(UriPartial.Path);
 }
 void OpenFromDesktop(){
  if(editor!=null){editor.Dialog.Activate();return;}
  if(Prefs.LoadNotice!="")MessageBox.Show(window,Prefs.LoadNotice,Title,MessageBoxButton.OK,MessageBoxImage.Warning);
  if(Prefs.Current.AutoStart)StartRouter();else Refresh();
 }
 void OpenSettings(){
  ShowWindow(false);
  if(editor!=null){editor.Dialog.Activate();return;}
  if(busy){MessageBox.Show(window,"请等待本次网络切换完成。",Title);return;}
  try{
   editor=new PreferenceEditor(window);
   editor.Working=on=>{busy=on;operation++;if(on)StopProbes();};
   if(tray!=null){trayToggle.Enabled=false;trayStart.Enabled=false;tray.ContextMenuStrip.Enabled=false;}
   bool applied=editor.Dialog.ShowDialog()==true;
   busy=false;
   if(applied||editor.NetworkTouched){
    operation++;
    if(current!=null){PaintPanel("Luci",Link.Luci,true);PaintPanel("Box",Link.Box,true);}
    current=null;ApplyProbeSettings();Refresh();
   }
  }catch(Exception e){ShowError(e);}
  finally{
   busy=false;editor=null;
   if(tray!=null)tray.ContextMenuStrip.Enabled=true;
   Refresh();
  }
 }
}

sealed class PreferenceEditor {
 public Window Dialog;
 public bool NetworkTouched;
 public Action<bool> Working;
 bool pending;
 int page;
 sealed class Entry {public TextBox Name,Url;}
 readonly List<Entry> rows=new List<Entry>();
 T C<T>(string name) where T:class{return (T)Dialog.FindName(name);}
 Button B(string s){return C<Button>(s);}
 TextBox Field(string s){return C<TextBox>(s);}
 TextBlock Text(string s){return C<TextBlock>(s);}
 static Brush BrushOf(string color){return (Brush)new BrushConverter().ConvertFromString(color);}
 string oldIp;
 public PreferenceEditor(Window owner){
  using(var f=Assembly.GetExecutingAssembly().GetManifestResourceStream("Settings.xaml"))Dialog=(Window)XamlReader.Load(f);
  if(owner.IsVisible)Dialog.Owner=owner;
  Dialog.Icon=owner.Icon;C<Image>("SetupLogo").Source=owner.Icon;
  var a=SystemParameters.WorkArea;
  double scale=Math.Min(1,Math.Min((a.Height-18)/Dialog.Height,(a.Width-18)/Dialog.Width));
  Dialog.Width*=scale;Dialog.Height*=scale;
  C<Grid>("TitleArea").MouseLeftButtonDown+=(s,e)=>{if(e.ButtonState==MouseButtonState.Pressed)Dialog.DragMove();};
  B("Back").IsCancel=true;B("Dismiss").Click+=(s,e)=>Dialog.Close();
  Dialog.Closing+=(s,e)=>{if(pending)e.Cancel=true;};
  for(int i=0;i<3;i++){int n=i;B("Page"+i).Click+=(s,e)=>SelectPage(n);}
  B("ResetPage").Click+=(s,e)=>{LoadPage(page,new Prefs());Note("已重置本页，保存后生效。",false);};
  B("Save").Click+=(s,e)=>Save();
  B("AddSite").Click+=(s,e)=>{if(rows.Count>=12)return;AddRow("","");Reflow();C<ScrollViewer>("SiteScroll").ScrollToEnd();rows.Last().Url.Focus();};
  oldIp=Link.Gateway;
  B("DefaultLuci").Click+=(s,e)=>Field("LuciUrl").Text=Prefs.Panel("",oldIp,false);
  B("DefaultBox").Click+=(s,e)=>Field("BoxUrl").Text=Prefs.Panel("",oldIp,true);
  Field("Subnet").TextChanged+=(s,e)=>UpdateLan();
  Field("LastOctet").TextChanged+=(s,e)=>UpdateLan();
  for(int i=0;i<3;i++)LoadPage(i,Prefs.Current);
  SelectPage(0);
 }
 void SelectPage(int n){
  page=n;
  for(int k=0;k<3;k++){
   C<FrameworkElement>("Pane"+k).Visibility=n==k?Visibility.Visible:Visibility.Collapsed;
   B("Page"+k).Background=n==k?Brushes.White:Brushes.Transparent;
   B("Page"+k).Foreground=BrushOf(n==k?"#047960":"#50687C");
  }
  Note("",false);
 }
 void Note(string value,bool error){
  Text("Feedback").Text=value;Text("Feedback").ToolTip=value;
  Text("Feedback").Foreground=BrushOf(error?"#B23F32":"#087761");
 }
 void LoadPage(int n,Prefs settings){
  if(n==0){
   Field("LuciUrl").Text=Prefs.Panel(settings.LuciUrl,oldIp,false);
   Field("BoxUrl").Text=Prefs.Panel(settings.BoxUrl,oldIp,true);
   C<CheckBox>("AutoStart").IsChecked=settings.AutoStart;
   C<CheckBox>("ShowExits").IsChecked=settings.ShowExits;
  }else if(n==1){
   Field("Interval").Text=settings.IntervalSeconds.ToString();
   Field("Timeout").Text=(settings.TimeoutMs/1000).ToString();
   rows.Clear();
   foreach(var site in settings.Sites)AddRow(site.Title,site.Url);
   Reflow();C<ScrollViewer>("SiteScroll").ScrollToTop();
  }else{
   Text("CurrentLan").Text=Prefs.Subnet(oldIp)+"0/24      ·      OpenWrt  "+oldIp;
   Field("Subnet").Text=Prefs.Subnet(oldIp)+"0/24";Field("LastOctet").Text=oldIp.Split('.')[3];
   UpdateLan();
  }
 }
 void UpdateLan(){
  try{
   string ip=Prefs.LanAddress(Field("Subnet").Text,Field("LastOctet").Text);
   Text("LanPreview").Text="Windows   "+Prefs.Subnet(ip)+"1         →         OpenWrt   "+ip;
   Text("LanPreview").Foreground=BrushOf("#056752");
   B("Save").Content=ip==oldIp?"保存设置":"检查并保存";
  }catch(FormatException ex){
   Text("LanPreview").Text=ex.Message;Text("LanPreview").Foreground=BrushOf("#A45236");
  }
 }
 void AddRow(string name,string url){
  var item=new Entry{Name=new TextBox{Text=name,MaxLength=28},Url=new TextBox{Text=url,MaxLength=1024}};
  rows.Add(item);
 }
 Button Small(string glyph,string hint,bool enabled,Action action){
  var b=new Button{Content=glyph,ToolTip=hint,Height=30,Width=28,Padding=new Thickness(0),FontSize=15,IsEnabled=enabled};
  AutomationProperties.SetName(b,hint);b.Click+=(s,e)=>action();
  return b;
 }
 void Move(Entry row,int delta){
  int target=rows.IndexOf(row)+delta;
  if(target<0||target>=rows.Count)return;
  rows.Remove(row);rows.Insert(target,row);Reflow();row.Url.BringIntoView();
 }
 void Reflow(){
  var panel=C<StackPanel>("SiteRows");
  foreach(Grid old in panel.Children)old.Children.Clear();
  panel.Children.Clear();
  for(int i=0;i<rows.Count;i++){
   var row=rows[i];
   var line=new Grid{Height=44,Margin=new Thickness(0,0,2,0)};
   line.ColumnDefinitions.Add(new ColumnDefinition{Width=new GridLength(133)});
   line.ColumnDefinitions.Add(new ColumnDefinition{Width=new GridLength(1,GridUnitType.Star)});
   line.ColumnDefinitions.Add(new ColumnDefinition{Width=new GridLength(84)});
   row.Name.Margin=row.Url.Margin=new Thickness(0,0,8,0);
   AutomationProperties.SetName(row.Name,"网站 "+(i+1)+" 名称");
   AutomationProperties.SetName(row.Url,"网站 "+(i+1)+" 网址");
   Grid.SetColumn(row.Url,1);line.Children.Add(row.Name);line.Children.Add(row.Url);
   var group=new StackPanel{Orientation=Orientation.Horizontal,VerticalAlignment=VerticalAlignment.Center};
   group.Children.Add(Small("↑","上移",i>0,()=>Move(row,-1)));
   group.Children.Add(Small("↓","下移",i<rows.Count-1,()=>Move(row,1)));
   var del=Small("×","删除网站",rows.Count>1,()=>{rows.Remove(row);Reflow();});
   del.Foreground=BrushOf("#B6453A");group.Children.Add(del);
   Grid.SetColumn(group,2);line.Children.Add(group);panel.Children.Add(line);
  }
  Text("SiteCount").Text=rows.Count+" / 12 个网站";
  B("AddSite").IsEnabled=rows.Count<12;
 }
 Prefs Collect(out string target){
  target=oldIp;
  try{target=Prefs.LanAddress(Field("Subnet").Text,Field("LastOctet").Text);}
  catch(FormatException){SelectPage(2);throw;}
  var value=new Prefs();
  try{
   value.LuciUrl=Prefs.Follow(Field("LuciUrl").Text,oldIp,target,false);
   value.BoxUrl=Prefs.Follow(Field("BoxUrl").Text,oldIp,target,true);
  }catch(FormatException){SelectPage(0);throw;}
  value.AutoStart=C<CheckBox>("AutoStart").IsChecked==true;
  value.ShowExits=C<CheckBox>("ShowExits").IsChecked==true;
  int seconds,timeout;
  try{
   if(!Int32.TryParse(Field("Interval").Text,out seconds)||!Int32.TryParse(Field("Timeout").Text,out timeout)||timeout<2||timeout>20)
    throw new FormatException("请填写整数间隔和 2 至 20 秒的超时。");
   value.IntervalSeconds=seconds;value.TimeoutMs=timeout*1000;
   value.Sites=rows.Select(r=>new ProbeSite(r.Name.Text,r.Url.Text)).ToArray();
   return value.Validate();
  }catch(FormatException){SelectPage(1);throw;}
 }
 static int RunNetworkHelper(string oldIp,string target){
#if TESTING
  throw new InvalidOperationException("Network changes are disabled in the offline preview.");
#else
  string path=Link.Home+"UpdateLan.ps1";
  if(!File.Exists(path))throw new FileNotFoundException("网段设置组件尚未安装。");
  var cmd=new ProcessStartInfo(Path.Combine(Environment.SystemDirectory,@"WindowsPowerShell\v1.0\powershell.exe")){
   WorkingDirectory=Link.Home,UseShellExecute=true,Verb="runas",WindowStyle=ProcessWindowStyle.Hidden,
   Arguments="-NoProfile -NonInteractive -STA -ExecutionPolicy RemoteSigned -File \""+path+"\" -From "+oldIp+" -Target "+target
  };
  using(var p=Process.Start(cmd)){p.WaitForExit();return p.ExitCode;}
#endif
 }
 async void Save(){
  if(pending)return;
  bool done=false;
  try{
   string target;
   var prefs=Collect(out target);
   if(target!=oldIp){
    SelectPage(2);
    if(MessageBox.Show(Dialog,"将 OpenWrt 从 "+oldIp+" 改为 "+target+"，同步更新本机 VMnet1。\n\n期间会暂时切回直连，代理连接可能中断。请确认其他 VMnet1 虚拟机已停止使用网络。继续检查并更改吗？","确认网段变更",MessageBoxButton.OKCancel,MessageBoxImage.Warning,MessageBoxResult.Cancel)!=MessageBoxResult.OK)return;
    pending=true;NetworkTouched=true;Working(true);
    ((FrameworkElement)Dialog.Content).IsEnabled=false;
    Note("请完成管理员授权和 OpenWrt 验证，期间请勿关闭虚拟机。",false);
    int code=await Task.Run(()=>RunNetworkHelper(oldIp,target));
    Link.Gateway=Prefs.ReadGateway();
    if(code!=0||Link.Gateway!=target){
     Note(code==2?"已取消，未修改网段。":"网段未更改或未完成，请查看网段检查提示。",true);
     return;
    }
    oldIp=target;LoadPage(2,prefs);
   }
   prefs.Save();done=true;
  }catch(Win32Exception ex){Note(ex.NativeErrorCode==1223?"已取消管理员授权，未更改网段。":ex.Message,true);}
  catch(Exception ex){Note(ex.Message,true);}
  finally{if(pending){pending=false;Working(false);((FrameworkElement)Dialog.Content).IsEnabled=true;}}
  if(done)Dialog.DialogResult=true;
 }
#if TESTING
 public void Snapshot(int n,string filename){
  Text("SettingsTitle").Text="助手设置  ·  离线示例";
  SelectPage(n);var root=(FrameworkElement)Dialog.Content;
  root.Measure(new Size(648,626));root.Arrange(new Rect(0,0,648,626));root.UpdateLayout();
  var bmp=new RenderTargetBitmap(648,626,96,96,PixelFormats.Pbgra32);bmp.Render(root);
  var enc=new PngBitmapEncoder();enc.Frames.Add(BitmapFrame.Create(bmp));using(var fs=File.Create(filename))enc.Save(fs);
 }
 public void TestEditing(){
  string ip;Collect(out ip);
  LoadPage(1,new Prefs());AddRow("","example.org");Reflow();Move(rows.Last(),-1);
  var p=Collect(out ip);
  if(p.Sites[2].Title!="example.org"||p.Sites[2].Url!="https://example.org/"||ip!=oldIp)throw new Exception("Edit failed");
  if(Prefs.Follow("http://192.168.56.2:3036/ui","192.168.56.2","192.168.56.3",true)!="http://192.168.56.3:3036/ui")throw new Exception("Panel host migration failed");
  foreach(string bad in new[]{"192.168.57.0/24","192.0.2.0","192.168.56.1","192.168.56.0/16","198.51.100.0"}){
   try{Prefs.LanAddress(bad,"2");throw new Exception("Unexpected network");}catch(FormatException){}
  }
  foreach(string bad in new[]{"file:///x","javascript:alert(1)","http://example.org:bad/","foo bar","192.0.2.1:99999"}){
   try{Prefs.CleanAddress(bad,true);throw new Exception("Invalid URL accepted");}catch(FormatException){}
  }
 }
#endif
}
