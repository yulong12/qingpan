
using System;
using System.IO;
using System.Diagnostics;
using System.Drawing;
using System.Net;
using System.Text;
using System.Security.Cryptography;
using System.Web.Script.Serialization;
using System.Threading.Tasks;
using System.Windows.Forms;
using Microsoft.Web.WebView2.Core;
using Microsoft.Web.WebView2.WinForms;

[assembly: System.Runtime.Versioning.TargetFramework(".NETFramework,Version=v4.8")]
sealed class QingPan : Form {
    readonly WebView2 view = new WebView2();
    readonly string profile = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),"QingPan");
    readonly string app = AppDomain.CurrentDomain.BaseDirectory;
    readonly bool verify;
    readonly Label state = new Label();
    class Endpoint { public string url {get;set;} public string key {get;set;} public string proof {get;set;} }
    [STAThread]
    static void Main(string[] args) {
        Application.EnableVisualStyles();
        Application.SetCompatibleTextRenderingDefault(false);
        Application.Run(new QingPan(Array.IndexOf(args,"--verify")>=0));
    }
    QingPan(bool test){
        verify=test;
        if(verify){ShowInTaskbar=false; Opacity=0; Environment.ExitCode=2;}
        SuspendLayout();
        AutoScaleDimensions=new SizeF(96f,96f);
        AutoScaleMode=AutoScaleMode.Dpi;
        Text="轻盘";
        Icon=Icon.ExtractAssociatedIcon(Application.ExecutablePath);
        StartPosition=FormStartPosition.CenterScreen;
        MinimumSize=new Size(940,660);
        ClientSize=new Size(1240,840);
        BackColor=Color.FromArgb(245,247,251);
        state.Text="正在连接本机轻盘服务…";
        state.Font=new Font("Microsoft YaHei UI",13);
        state.TextAlign=ContentAlignment.MiddleCenter;
        state.Dock=DockStyle.Fill;
        view.Dock=DockStyle.Fill;
        Controls.Add(view); Controls.Add(state); state.BringToFront();
        ResumeLayout(true);
        Shown+=async delegate{
            try { await Connect(); }
            catch(Exception ex){
                if(!verify)MessageBox.Show(this,ex.Message,"轻盘无法启动",MessageBoxButtons.OK,MessageBoxIcon.Warning);
                Close();
            }
        };
    }
    static Endpoint Probe(string file){
        try{
            var serializer=new JavaScriptSerializer();
            var ep=serializer.Deserialize<Endpoint>(File.ReadAllText(file));
            var uri=new Uri(ep.url);
            if(uri.Host!="127.0.0.1" || (uri.Scheme!="https"&&uri.Scheme!="http")||ep.key.Length!=64)return null;
            string nonce=Guid.NewGuid().ToString("N");
            var req=(HttpWebRequest)WebRequest.Create(ep.url+"/desktop-check?nonce="+nonce);
            req.Timeout=1500;req.Proxy=null;req.AllowAutoRedirect=false;
            using(var response=req.GetResponse())
            using(var stream=new StreamReader(response.GetResponseStream()))
            using(var mac=new HMACSHA256(Encoding.UTF8.GetBytes(ep.key))){
                var proof=serializer.Deserialize<Endpoint>(stream.ReadToEnd()).proof;
                var expected=BitConverter.ToString(mac.ComputeHash(Encoding.UTF8.GetBytes(nonce))).Replace("-","").ToLowerInvariant();
                return expected==proof?ep:null;
            }
        }catch(Exception){return null;}
    }
    async Task Connect(){
        Directory.CreateDirectory(profile);
        string location=Path.Combine(profile,"storage.path");
        string root=File.Exists(location)?File.ReadAllText(location).Trim():Path.Combine(profile,"storage");
        if(!Directory.Exists(root))throw new Exception("找不到数据目录，请确认硬盘已连接。\n"+root);
        string file=Path.Combine(root,".desktop.json");
        Endpoint ep=await Task.Run(()=>Probe(file));
        if(ep==null){
            string runtime=Path.Combine(app,"runtime");
            var start=new ProcessStartInfo(Path.Combine(runtime,"node.exe"),"--env-file-if-exists=.env server.js");
            start.WorkingDirectory=runtime;
            start.CreateNoWindow=true; start.UseShellExecute=false;start.WindowStyle=ProcessWindowStyle.Hidden;
            start.EnvironmentVariables["DATA_DIR"]=root;
            using(var process=Process.Start(start)){
                for(int i=0;i<45;i++){
                    await Task.Delay(250);
                    ep=await Task.Run(()=>Probe(file));
                    if(ep!=null||process.HasExited)break;
                }
            }
        }
        if(ep==null)throw new Exception("无法连接轻盘服务。请检查端口冲突、数据目录权限或本机 HTTPS 证书。");
        var env=await CoreWebView2Environment.CreateAsync(null,Path.Combine(profile,verify?"WebView2-Verification":"WebView2"));
        await view.EnsureCoreWebView2Async(env);
        var core=view.CoreWebView2;
        core.Settings.AreDevToolsEnabled=false;
        core.Settings.AreDefaultContextMenusEnabled=false;
        core.Settings.IsPasswordAutosaveEnabled=false;
        core.Settings.IsGeneralAutofillEnabled=false;
        core.Settings.IsStatusBarEnabled=false;
        core.Settings.AreBrowserAcceleratorKeysEnabled=false;
        core.CookieManager.DeleteAllCookies();
        var origin=new Uri(ep.url);
        core.NewWindowRequested+=(s,e)=>e.Handled=true;
        core.NavigationStarting+=(s,e)=>{
            Uri target;
            if(!Uri.TryCreate(e.Uri,UriKind.Absolute,out target)||target.GetLeftPart(UriPartial.Authority)!=ep.url)e.Cancel=true;
        };
        core.AddWebResourceRequestedFilter(ep.url+"/*",CoreWebView2WebResourceContext.All);
        core.WebResourceRequested+=(s,e)=>{
            Uri target;
            if(Uri.TryCreate(e.Request.Uri,UriKind.Absolute,out target)&&target.GetLeftPart(UriPartial.Authority)==origin.GetLeftPart(UriPartial.Authority))
                e.Request.Headers.SetHeader("X-QingPan-App",ep.key);
        };
        core.NavigationCompleted+=async (s,e)=>{
            state.Visible=false;
            if(!verify)return;
            for(int i=0;i<50;i++){
                await Task.Delay(100);
                if(await core.ExecuteScriptAsync("document.body.classList.contains('signing') && !!document.getElementById('submitAccount')")== "true"){
                    string metrics=await core.ExecuteScriptAsync("JSON.stringify({scale:devicePixelRatio,width:innerWidth,height:innerHeight})");
                    Console.WriteLine(metrics);
                    double ratio=Double.Parse(await core.ExecuteScriptAsync("window.devicePixelRatio"),System.Globalization.CultureInfo.InvariantCulture);
                    using(var canvas=CreateGraphics()){
                        Console.WriteLine("DPI: "+canvas.DpiX+" Client: "+ClientSize);
                        Environment.ExitCode=Math.Abs(ratio*96-canvas.DpiX)<0.5?0:3;
                    }
                    break;
                }
            }
            Close();
        };
        core.Navigate(ep.url+"/");
    }
}

