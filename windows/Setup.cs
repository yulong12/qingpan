
using System;
using System.IO;
using System.IO.Compression;
using System.Drawing;
using System.Reflection;
using System.Diagnostics;
using System.Windows.Forms;
using Microsoft.Win32;

class Setup {
    static readonly string here=AppDomain.CurrentDomain.BaseDirectory;
    static readonly string local=Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);
    static readonly string profile=Path.Combine(local,"QingPan");
    static readonly string target=Path.Combine(local,"Programs","QingPan");
    static readonly string desktop=Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.DesktopDirectory),"轻盘.lnk");
    static readonly string menu=Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.Programs),"轻盘.lnk");
    const string reg=@"Software\Microsoft\Windows\CurrentVersion\Uninstall\QingPan";
    static readonly string exe=Path.Combine(target,"QingPan.exe");
    static readonly string uninstaller=Path.Combine(target,"Uninstall.exe");
    static void Shortcut(string file){
        dynamic shell=Activator.CreateInstance(Type.GetTypeFromProgID("WScript.Shell"));
        dynamic link=shell.CreateShortcut(file);
        link.TargetPath=exe;
        link.WorkingDirectory=target;
        link.IconLocation=exe+",0";
        link.Save();
    }
    static string ChooseData(string[] args){
        var config=Path.Combine(profile,"storage.path");
        if(args.Length==2&&args[0]=="--install-current")return Path.GetFullPath(args[1]);
        if(File.Exists(config))return File.ReadAllText(config).Trim();
        string project=Path.GetFullPath(Path.Combine(here,"..","storage"));
        if(File.Exists(Path.Combine(project,"drive.db")))return project;
        return Path.Combine(profile,"storage");
    }
    static void Install(string data){
        string bundledNode = Path.Combine(target,"runtime","node.exe");
        foreach(var process in Process.GetProcessesByName("node")){
            try{
                if(String.Equals(process.MainModule.FileName,bundledNode,StringComparison.OrdinalIgnoreCase))
                    throw new IOException("请先在轻盘管理员菜单停止服务并关闭窗口，再进行安装。");
            }catch(System.ComponentModel.Win32Exception){}catch(InvalidOperationException){}
        }
        Directory.CreateDirectory(target);
        Directory.CreateDirectory(profile);
        Directory.CreateDirectory(data);
        using(var zip=new ZipArchive(Assembly.GetExecutingAssembly().GetManifestResourceStream("runtime.zip"))){
            using(var manifest=new StreamWriter(Path.Combine(target,"installed.txt"))){
                foreach(var entry in zip.Entries){
                    string dest=Path.GetFullPath(Path.Combine(target,entry.FullName));
                    if(!dest.StartsWith(target+"\\",StringComparison.OrdinalIgnoreCase))throw new IOException("无效的安装路径");
                    Directory.CreateDirectory(Path.GetDirectoryName(dest));
                    entry.ExtractToFile(dest,true);
                    manifest.WriteLine(entry.FullName);
                }
            }
        }
        File.WriteAllText(Path.Combine(profile,"storage.path"),data);
        Shortcut(desktop);Shortcut(menu);
        using(var key=Registry.CurrentUser.CreateSubKey(reg)){
            key.SetValue("DisplayName","轻盘");
            key.SetValue("DisplayVersion","1.0.0");
            key.SetValue("DisplayIcon",exe);
            key.SetValue("UninstallString","\""+uninstaller+"\" --remove");
            key.SetValue("InstallLocation",target);
            key.SetValue("NoModify",1);key.SetValue("NoRepair",1);
        }
    }
    static void Remove(){
        if(MessageBox.Show("卸载轻盘应用？账号、设置和网盘数据将保留。请先关闭轻盘并停止安装目录内的服务。","轻盘",MessageBoxButtons.YesNo)!=DialogResult.Yes)return;
        var manifest=Path.Combine(target,"installed.txt");
        foreach(string item in File.ReadAllLines(manifest)){
            string dest=Path.GetFullPath(Path.Combine(target,item));
            if(dest.StartsWith(target+"\\",StringComparison.OrdinalIgnoreCase)&&!dest.Equals(uninstaller,StringComparison.OrdinalIgnoreCase))File.Delete(dest);
        }
        File.Delete(manifest);File.Delete(desktop);File.Delete(menu);
        Registry.CurrentUser.DeleteSubKeyTree(reg,false);
        MessageBox.Show("已卸载轻盘，数据目录已保留。","轻盘");
    }
    [STAThread] static int Main(string[] args){
        Application.EnableVisualStyles();
        bool quiet=args.Length==2&&args[0]=="--install-current";
        try{
            if(args.Length==1&&args[0]=="--remove"){Remove();return 0;}
            var data=ChooseData(args);
            if(!quiet){
                if(MessageBox.Show("安装轻盘到当前用户，并创建桌面和开始菜单快捷方式？\n\n程序目录\n"+target+"\n\n数据目录\n"+data+"\n\n安装新版本前请关闭轻盘和安装目录内的服务。","安装轻盘",MessageBoxButtons.OKCancel,MessageBoxIcon.Information)!=DialogResult.OK)return 0;
            }
            Install(data);
            if(!quiet)Process.Start(exe);
            return 0;
        }catch(Exception ex){
            if(!quiet)MessageBox.Show(ex.Message,"安装或卸载失败",MessageBoxButtons.OK,MessageBoxIcon.Warning);
            else Console.Error.WriteLine(ex.Message);
            return 1;
        }
    }
}

