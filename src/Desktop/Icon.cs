using System; using System.Drawing; using System.Drawing.Drawing2D; using System.Drawing.Imaging; using System.IO;
class IconBuild{
 static void Main(){
 int[] sizes={16,20,24,32,40,48,64,128,256};
 using(var f=new BinaryWriter(File.Create("Router.ico"))){
 f.Write((short)0); f.Write((short)1); f.Write((short)sizes.Length);
 int pos=6+16*sizes.Length;
 int i=0;
 foreach(int n in sizes){
 using(var bmp=new Bitmap(n,n,PixelFormat.Format32bppArgb))
 using(var g=Graphics.FromImage(bmp))
 using(var ms=new MemoryStream()){
 g.SmoothingMode=SmoothingMode.AntiAlias;
 g.ScaleTransform(n/100f,n/100f);
 var rect=new GraphicsPath(); rect.AddArc(3,3,42,42,180,90);rect.AddArc(55,3,42,42,270,90);rect.AddArc(55,55,42,42,0,90);rect.AddArc(3,55,42,42,90,90);rect.CloseFigure();
 g.FillPath(new LinearGradientBrush(new Rectangle(2,2,96,96),Color.FromArgb(9,60,79),Color.FromArgb(14,34,61),80f),rect);
 foreach(int row in new[]{0,1}){if(row==1){g.TranslateTransform(100,100);g.RotateTransform(180);}
 var pen=new Pen(row==0?Color.FromArgb(71,235,189):Color.White,9);pen.LineJoin=LineJoin.Round;pen.StartCap=pen.EndCap=LineCap.Round;
 g.DrawLines(pen,new Point[]{new Point(23,37),new Point(75,37),new Point(61,23)});
 g.FillEllipse(pen.Brush,17,31,12,12);
 }
 bmp.Save(ms,ImageFormat.Png);byte[] data=ms.ToArray();
 f.BaseStream.Position=6+16*i++;f.Write((byte)n);f.Write((byte)n);f.Write((short)0);f.Write((short)1);f.Write((short)32);f.Write(data.Length);f.Write(pos);
 f.BaseStream.Position=pos;f.Write(data);pos+=data.Length;
 }} }}
}
