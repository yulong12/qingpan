using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using System.Diagnostics;
using System.Collections.ObjectModel;
using Forms = System.Windows.Forms;
namespace Qing;

sealed class Navigation
{
    public ObservableCollection<string> Menu { get; } = [];
    public void Load(bool admin)
    {
        Menu.Clear(); foreach (var name in new[] { "我的网盘", "我的相册", "我的收藏", "最近使用", "传输列表", "回收站", "私密保险箱", "我的分享", "连接手机" }) Menu.Add(name);
        if (admin) foreach (var name in new[] { "运行监控", "账号与设备", "存储管理", "备份与限速", "操作日志" }) Menu.Add(name);
        Menu.Add("系统设置");
    }
}
public partial class Shell : Window
{
    readonly Store db;
    readonly Lan lan;
    readonly Navigation model = new();
    readonly Forms.NotifyIcon tray = new() { Text = "轻盘", Icon = System.Drawing.SystemIcons.Application, Visible = true };
    J user = new(); string uid => user.S("id");
    string dir = ""; string page => Nav.SelectedItem as string ?? "";
    bool exiting, busy;
    DateTime nextMaintenance = DateTime.MinValue;
    long received;
    string draftPath = "", draftHour = "", draftUp = "", draftDown = "";
    bool dirty;
    public void StartHidden() { ShowInTaskbar = false; Opacity = 0; Loaded += (_, _) => { Hide(); Opacity = 1; ShowInTaskbar = true; }; }
    readonly Dictionary<string, string> queries = [];
    readonly System.Windows.Threading.DispatcherTimer timer = new() { Interval = TimeSpan.FromSeconds(5) };
    internal Shell(Store store, Lan server)
    {
        InitializeComponent(); db = store; lan = server; DataContext = model;
        tray.DoubleClick += (_, _) => Restore(); var menu = new Forms.ContextMenuStrip();
        menu.Items.Add("打开轻盘", null, (_, _) => Restore()); menu.Items.Add("锁定", null, (_, _) => SignOut()); menu.Items.Add("退出轻盘", null, (_, _) => { if (uid == "owner" || db.Get("users", "owner") == null) Shutdown(); else Restore(); }); tray.ContextMenuStrip = menu;
        Closing += (_, e) => { if (!exiting) { e.Cancel = true; Hide(); tray.ShowBalloonTip(1800, "轻盘", "服务仍在运行，双击托盘图标打开。", Forms.ToolTipIcon.Info); } };
        Closed += (_, _) => { timer.Stop(); tray.Dispose(); };
        Submit.Click += async (_, _) => await LoginAsync();
        Stop.Click += (_, _) => Shutdown(); Logout.Click += (_, _) => { if (Confirm("确定退出登录？")) SignOut(); };
        Nav.SelectionChanged += (_, _) => Render(); Refresh.Click += (_, _) => Render();
        timer.Tick += async (_, _) =>
        {
            if (page == "运行监控" && !busy) Render();
            if (received != lan.Received) { received = lan.Received; if (Workspace.IsVisible) Status.Text = "本次启动已接收 " + Size(received) + "，刷新可查看新文件。"; }
            var cfg = db.Config; if (!busy && cfg.S("backupDir") != "" && cfg.N("hour") == DateTime.Now.Hour && cfg.S("lastBackup") != DateTime.Now.ToString("yyyy-MM-dd") && DateTime.Now >= nextMaintenance) { nextMaintenance = DateTime.Now.AddMinutes(5); await Run(async () => { await Task.Run(db.Backup); Status.Text = "自动备份完成"; }); }
        };
        timer.Start(); SignOut();
    }
    void Restore() { Show(); WindowState = WindowState.Normal; Activate(); }
    void Shutdown() { if (busy || !Confirm("停止服务会中断设备连接，确定退出轻盘？")) return; exiting = true; Close(); }
    void SignOut()
    {
        if (busy) return; user = new(); dir = ""; dirty = false; queries.Clear(); model.Menu.Clear(); ContentArea.Children.Clear(); Workspace.Visibility = Visibility.Collapsed; Login.Visibility = Visibility.Visible; Submit.IsDefault = true; Username.Clear(); PasswordBox.Clear(); ErrorText.Text = "";
        var setup = db.Get("users", "owner")?["password"] == null;
        Welcome.Text = setup ? "设置主管理员 · 密码至少 10 位" : "登录本机网盘"; Submit.Content = setup ? "创建管理员" : "登录"; Username.Focus();
    }
    async Task LoginAsync()
    {
        Submit.IsEnabled = false; var name = Username.Text.Trim(); var pwd = PasswordBox.Password; PasswordBox.Clear();
        try
        {
            var owner = db.Get("users", "owner");
            if (owner == null) user = await Task.Run(() => db.Create(name, pwd));
            else if (owner["password"] == null) { owner["name"] = name; owner["password"] = await Task.Run(() => Password(pwd)); db.Put("users", "owner", owner); user = owner; }
            else { var found = db.All("users").FirstOrDefault(x => x.S("name") == name && !x.B("disabled")); if (found == null || !await Task.Run(() => Match(found, pwd))) throw new Exception("账号或密码不正确"); user = found; }
            db.Log(user, "本机登录"); Identity.Text = name + " · " + (user.Admin() ? "管理员" : "普通账号"); Login.Visibility = Visibility.Collapsed; Workspace.Visibility = Visibility.Visible; Submit.IsDefault = false; Stop.Visibility = uid == "owner" ? Visibility.Visible : Visibility.Collapsed;
            model.Load(user.Admin()); Nav.SelectedIndex = 0;
        }
        catch (Exception e) { ErrorText.Text = e.Message; await Task.Delay(800); }
        finally { Submit.IsEnabled = true; }
    }
    bool Confirm(string message) => MessageBox.Show(this, message, "轻盘", MessageBoxButton.YesNo, MessageBoxImage.Warning, MessageBoxResult.No) == MessageBoxResult.Yes;
    async Task Run(Func<Task> fn)
    {
        if (busy) return; busy = true; Workspace.IsEnabled = false; Status.Text = "正在处理…";
        try { await db.Gate.WaitAsync(); try { await fn(); } finally { db.Gate.Release(); } }
        catch (Exception e) { Status.Text = e.Message; }
        finally { Workspace.IsEnabled = true; busy = false; }
    }
    Button Btn(string title, Action click)
    {
        var b = new Button { Content = title }; b.Click += (_, _) => { try { click(); } catch (Exception e) { Status.Text = e.Message; } }; return b;
    }
    Button TaskBtn(string title, Func<Task> fn) => Btn(title, async () => await Run(fn));
    static TextBlock Text(string s, int size = 15) => new() { Text = s, FontSize = size, TextWrapping = TextWrapping.Wrap, Margin = new Thickness(0, 8, 0, 8) };
    void Add(UIElement e, bool top = true) { if (top) DockPanel.SetDock(e, Dock.Top); ContentArea.Children.Add(e); }
    StackPanel Form() { ContentArea.Children.Clear(); var panel = new StackPanel(); Add(new ScrollViewer { Content = panel, VerticalScrollBarVisibility = ScrollBarVisibility.Auto }, false); return panel; }
    TextBox Field(Panel p, string name, string value = "") { p.Children.Add(Text(name)); var box = new TextBox { Text = value }; p.Children.Add(box); return box; }
    void Render()
    {
        if (page == "") return;
        try
        {
            user = db.Get("users", uid)!; ContentArea.Children.Clear(); Heading.Text = page; Status.Text = lan.Url + "     ·     可用空间 " + Size(new DriveInfo(db.Home).AvailableFreeSpace);
            switch (page)
            {
                case "我的网盘": case "我的相册": case "我的收藏": case "最近使用": case "回收站": Files(); break;
                case "私密保险箱": Vault(); break;
                case "我的分享": var shares = Form(); shares.Children.Add(Text("有效链接", 19)); foreach (var v in db.All("shares").Where(v => v.S("user") == uid && v.N("expires") > Now)) { shares.Children.Add(Text(v.S("p") + "   下载 " + v.N("downloads") + (v.N("maximum")>0?"/"+v.N("maximum"):"") + (v["password"]!=null?" · 需提取码":"") + "   到期 " + DateTimeOffset.FromUnixTimeMilliseconds(v.N("expires")).LocalDateTime)); shares.Children.Add(Btn("撤销分享", () => { db.Del("shares", v.S("id")); Render(); })); } break;
                case "连接手机": var link = Form(); link.Children.Add(Text("在同一局域网的 iPhone 上输入服务器地址")); link.Children.Add(Text(lan.Url, 24)); link.Children.Add(Text("本账号配对码")); link.Children.Add(Text(user.S("code"), 32)); link.Children.Add(Btn("更换配对码", () => { user["code"] = Pin(); db.Put("users", uid, user); Render(); })); break;
                case "传输列表":
                case "操作日志":
                    var items = db.All(page == "操作日志" ? "logs" : "history:" + uid).Select(x => new { 时间 = DateTimeOffset.FromUnixTimeMilliseconds(x.N("time")).LocalDateTime, 账号 = x.S("user"), 操作 = x.S("event"), 详情 = x.S("detail") != "" ? x.S("detail") : x.S("path"), 状态 = x.S("state") }).ToList();
                    var filter = Search(); var grid = Table(); void Filter() => grid.ItemsSource = items.Where(x => x.ToString()!.Contains(filter.Text, StringComparison.OrdinalIgnoreCase)); filter.TextChanged += (_, _) => Filter(); Filter(); break;
                case "运行监控": var info = Form(); Health(info); info.Children.Add(Text("本机服务   " + lan.Url, 20)); info.Children.Add(Text($"进程内存   {Size(Environment.WorkingSet)}     已接收   {Size(lan.Received)}     请求下载   {Size(lan.Sent)}")); foreach (var d in DriveInfo.GetDrives().Where(d => d.IsReady && d.DriveType == DriveType.Fixed)) { info.Children.Add(Text($"{d.Name}     剩余 {Size(d.AvailableFreeSpace)} / {Size(d.TotalSize)}")); info.Children.Add(new ProgressBar { Height = 9, Value = 100 - 100d * d.AvailableFreeSpace / d.TotalSize }); } break;
                case "账号与设备": case "存储管理": Accounts(); break;
                case "备份与限速": Settings(); break;
                case "系统设置":
                    var s = Form(); s.Children.Add(Text("关闭窗口后，轻盘继续在系统托盘运行。")); var auto = new CheckBox { Content = "登录 Windows 后自动启动", Margin = new Thickness(0, 16, 0, 16) };
                    using (var k = Microsoft.Win32.Registry.CurrentUser.OpenSubKey(@"Software\Microsoft\Windows\CurrentVersion\Run")) auto.IsChecked = k?.GetValue("QingPanNative") != null;
                    s.Children.Add(auto); s.Children.Add(Btn("保存", () => { using var k = Microsoft.Win32.Registry.CurrentUser.CreateSubKey(@"Software\Microsoft\Windows\CurrentVersion\Run"); if (auto.IsChecked == true) k.SetValue("QingPanNative", "\"" + Environment.ProcessPath + "\" --tray"); else k.DeleteValue("QingPanNative", false); Status.Text = "设置已保存"; })); s.Children.Add(Btn("修改密码", () => Account(user))); break;
            }
        }
        catch (Exception e) { Status.Text = e.Message; }
    }
    TextBox Search() { var key = page; var box = new TextBox { Text = queries.GetValueOrDefault(key, ""), ToolTip = "搜索", MaxWidth = 420, HorizontalAlignment = HorizontalAlignment.Left, Width = 300 }; box.TextChanged += (_, _) => queries[key] = box.Text; Add(Text("搜索", 13)); Add(box); return box; }
    DataGrid Table() { var g = new DataGrid { IsReadOnly = true, CanUserAddRows = false, HeadersVisibility = DataGridHeadersVisibility.Column, BorderThickness = new Thickness(0), GridLinesVisibility = DataGridGridLinesVisibility.Horizontal, HorizontalGridLinesBrush = Brushes.AliceBlue, RowHeight = 43, ColumnHeaderHeight = 40, Background = Brushes.White, SelectionMode = DataGridSelectionMode.Single }; Add(g, false); return g; }
    record Entry(string 名称, string 大小, string 位置, DateTime 修改时间, string 编号);
    void Files()
    {
        var root = db.Folder(user); bool trash = page == "回收站", drive = page == "我的网盘"; if (!Directory.Exists(Safe(root, dir))) dir = "";
        if (page == "我的相册") { Album(root, db.List(user).ToList()); return; }
        var tools = new WrapPanel(); Add(tools); var q = Search(); var grid = Table();
        grid.AutoGeneratingColumn += (_, e) => { if (e.PropertyName == "编号") e.Cancel = true; };
        var list = trash ? db.All("trash:" + uid) : db.List(user).ToList();
        void Filter()
        {
            var data = list.Where(x => x.S("name").Contains(q.Text, StringComparison.OrdinalIgnoreCase) && (page switch
            {
                "我的网盘" => q.Text != "" || Path.GetDirectoryName(x.S("path"))!.Replace('\\', '/') == dir,
                "我的相册" => new[] { ".png", ".jpg", ".jpeg", ".heic", ".webp", ".mov", ".mp4", ".gif" }.Contains(Path.GetExtension(x.S("name")).ToLowerInvariant()),
                "最近使用" => x.N("recent") > 0,
                "我的收藏" => x.B("star"),
                _ => true
            }));
            grid.ItemsSource = data.OrderByDescending(x => x.B("dir")).ThenByDescending(x => x.N(page == "最近使用" ? "recent" : "time")).Select(x => new Entry((x.B("dir") ? "▣  " : "") + x.S("name"), x.B("dir") ? "文件夹" : Size(x.N("size")), x.S("path"), DateTimeOffset.FromUnixTimeMilliseconds(x.N("time")).LocalDateTime, x.S("id"))).ToList();
        }
        q.TextChanged += (_, _) => Filter(); Filter();
        Entry Pick() => grid.SelectedItem as Entry ?? throw new Exception("请先选择一项");
        void Do(string op) { var e = Pick(); if (op is "trash" or "purge" && !Confirm(op == "trash" ? "移入回收站？" : "永久删除后无法恢复，是否继续？")) return; db.Action(user, op, trash ? e.编号 : e.位置); Render(); }
        void Tool(string name, Action click) => tools.Children.Add(Btn(name, click));
        if (trash) { if (user.B("write")) { Tool("恢复", () => Do("restore")); Tool("永久删除", () => Do("purge")); } return; }
        void Open() { var p = Pick().位置; var f = Safe(root, p); if (Directory.Exists(f)) { dir = p; queries["我的网盘"] = ""; Nav.SelectedIndex = 0; Render(); } else if (Documents.Supported(f) || Photos.Image(f)) Preview(p); else { Require(user.B("write"), "只读账号请使用另存为"); if (!Confirm("使用系统默认程序打开此文件？请仅打开可信文件。")) return; db.Action(user, "recent", p); Process.Start(new ProcessStartInfo(f) { UseShellExecute = true }); } }
        void Edit(string op) { var p = op == "mkdir" ? "" : Pick().位置; var form = Form(); var field = Field(form, op == "mkdir" ? "新建文件夹" : "重命名", Path.GetFileName(p)); form.Children.Add(Btn("保存", () => { db.Action(user, op, p, field.Text, dir); Render(); })); form.Children.Add(Btn("返回", Render)); }
        if (drive)
        {
            if (dir != "") Tool("上一级", () => { dir = Path.GetDirectoryName(dir)!.Replace('\\', '/'); q.Text = ""; Render(); }); if (user.B("write"))
            {
                async Task Import(string[] paths) { await Task.Run(() => { foreach (var path in paths.Where(File.Exists)) { var bytes = new FileInfo(path).Length; db.Space(user, bytes); var to = Unique(Safe(root, dir), Path.GetFileName(path)); File.Copy(path, to); db.Log(user, "导入", Rel(root, to), bytes); } }); Render(); tray.ShowBalloonTip(1600, "轻盘", "导入完成", Forms.ToolTipIcon.Info); }
                tools.Children.Add(TaskBtn("导入文件", async () => { var picker = new Microsoft.Win32.OpenFileDialog { Multiselect = true }; if (picker.ShowDialog() == true) await Import(picker.FileNames); else Render(); }));
                grid.AllowDrop = true; grid.Drop += async (_, e) => { if (e.Data.GetData(DataFormats.FileDrop) is string[] paths) await Run(() => Import(paths)); };
                Tool("新建文件夹", () => Edit("mkdir"));
            }
            Heading.Text = "我的网盘   /  " + dir;
        }
        Tool("打开", Open); if (user.B("write")) Tool("定位", () => { var f = Safe(root, Pick().位置); Process.Start(new ProcessStartInfo("explorer.exe", "/select,\"" + f + "\"") { UseShellExecute = true }); }); Tool("收藏 / 取消", () => Do("star"));
        tools.Children.Add(TaskBtn("另存为", async () => { var path = Pick().位置; var f = Safe(root, path); Require(File.Exists(f), "请选择文件"); var pick = new Microsoft.Win32.SaveFileDialog { FileName = Path.GetFileName(f) }; if (pick.ShowDialog() == true) { await Task.Run(() => File.Copy(f, pick.FileName, true)); db.Log(user, "另存为", path, new FileInfo(f).Length); } Render(); }));
        if (user.B("write")) { Tool("重命名", () => Edit("rename")); Tool("更多操作", () => More(Pick().位置)); Tool("移入回收站", () => Do("trash")); }
        grid.MouseDoubleClick += (_, _) => { try { if (grid.SelectedItem != null) Open(); } catch (Exception e) { Status.Text = e.Message; } };
        grid.ContextMenu = new ContextMenu(); foreach (Button b in tools.Children) { var item = new MenuItem { Header = b.Content }; item.Click += (_, _) => b.RaiseEvent(new RoutedEventArgs(Button.ClickEvent)); grid.ContextMenu.Items.Add(item); }
    }

    void More(string p)
    {
        var panel = Form(); panel.Children.Add(Text(p, 18)); panel.Children.Add(Btn("返回", Render));
        var dest = Field(panel, "目标文件夹相对路径（留空为根目录）"); foreach (var op in new[] { "move", "copy" }) panel.Children.Add(Btn(op == "move" ? "移动到" : "复制到", () => { db.Action(user, op, p, target: dest.Text); Render(); }));
        if (Directory.Exists(Safe(db.Folder(user), p))) return; if (p.EndsWith(".zip", StringComparison.OrdinalIgnoreCase)) panel.Children.Add(TaskBtn("解压到当前目录", async () => { var saved = await Task.Run(() => Documents.Extract(db, user, p)); Render(); Status.Text = "已解压到 " + saved; }));
        panel.Children.Add(Text("分享提取码 · 六位数字，可留空"));
        var sharePin = new PasswordBox { Padding = new Thickness(10), MaxLength=6 }; panel.Children.Add(sharePin);
        var shareLimit = Field(panel,"下载次数上限 · 0 表示不限","0");
        panel.Children.Add(TaskBtn("生成 24 小时局域网分享链接", async () => {
            var pin = sharePin.Password;
            Require(int.TryParse(shareLimit.Text,out var maximum) && maximum is >=0 and <=10000,"下载次数应在 0 到 10000 之间");
            var link = lan.Url + await Task.Run(() => db.Share(user, p, 24,pin,maximum)); var box = Field(panel, "链接", link); box.IsReadOnly = true; box.SelectAll(); Status.Text = "链接已生成"; }));
        panel.Children.Add(Btn("加密复制到保险箱", () => Vault(p)));
        panel.Children.Add(TaskBtn("保存当前版本", async () => { await Task.Run(() => db.Version(user, p, "save")); More(p); Status.Text = "已保存"; }));
        foreach (var v in db.All("versions:" + uid).Where(x => x.S("path") == p))
        {
            panel.Children.Add(Text(DateTimeOffset.FromUnixTimeMilliseconds(v.N("time")).LocalDateTime + "   " + Size(v.N("size"))));
            foreach (var op in new[] { "restore", "delete" }) panel.Children.Add(TaskBtn(op == "restore" ? "恢复版本" : "永久删除版本", async () => { if (Confirm("确认操作该版本？")) await Task.Run(() => db.Version(user, p, op, v.S("id"))); More(p); Status.Text = "版本列表已更新"; }));
        }
    }
    void Vault(string? source = null)
    {
        var panel = Form(); bool create = db.Get("vault-keys", uid) == null;
        panel.Children.Add(Text(create ? "创建保险箱 · 请牢记独立密码（至少 10 位）" : "输入保险箱独立密码"));
        var pass = new PasswordBox { Padding = new Thickness(10) }; panel.Children.Add(pass);
        panel.Children.Add(TaskBtn(create ? "创建" : "解锁", async () =>
        {
            var pwd = pass.Password; pass.Clear(); var key = await Task.Run(() => db.Unlock(user, pwd, create));
            var list = Form(); list.Unloaded += (_, _) => CryptographicOperations.ZeroMemory(key);
            if (source != null) await Task.Run(() => db.Seal(user, key, Path.GetFileName(source), Extras.SmallFile(Safe(db.Folder(user), source))));
            list.Children.Add(Btn("上锁", Render)); Status.Text = "离开页面将自动上锁";
            foreach (var v in db.All("vault:" + uid))
            {
                list.Children.Add(Text(v.S("name") + "   " + Size(v.N("size"))));
                list.Children.Add(TaskBtn("解密另存为", async () => { var pick = new Microsoft.Win32.SaveFileDialog { FileName = Leaf(v.S("name")) }; if (pick.ShowDialog() == true) { var file = pick.FileName; await Task.Run(() => File.WriteAllBytes(file, db.ReadVault(user, key, v.S("id")))); } Status.Text = "保险箱"; }));
                if (user.B("write")) list.Children.Add(Btn("删除加密副本", () => { if (Confirm("永久删除加密副本？")) { db.ReadVault(user, key, v.S("id"), true); Render(); } }));
            }
        }));
    }
    void Accounts()
    {
        Require(user.Admin()); var panel = Form(); if (page == "账号与设备") panel.Children.Add(Btn("新建账号", () => Account(null)));
        foreach (var u in db.All("users"))
        {
            var id = u.S("id"); bool manage = uid == "owner" || !u.Admin() || uid == id;
            panel.Children.Add(Text(u.S("name") + "    " + (u.Admin() ? "管理员" : "普通账号") + (u.B("disabled") ? " · 已停用" : ""), 19));
            var row = new WrapPanel(); panel.Children.Add(row);
            if (page == "存储管理")
            {
                panel.Children.Add(Text(db.Root(u) + "    配额 " + (u.N("quota") == 0 ? "不限" : Size(u.N("quota")))));
                if (manage) { panel.Children.Add(TaskBtn("迁移到其他磁盘", async () => { var picker = new Microsoft.Win32.OpenFolderDialog(); if (picker.ShowDialog() == true && Confirm("校验复制完成后切换存储目录，保留原文件。继续？")) { var path = picker.FolderName; await Task.Run(() => db.Migrate(u, path)); } Render(); })); var quota = Field(panel, "容量上限（GiB，0 不限）", (u.N("quota") / 1073741824d).ToString()); panel.Children.Add(Btn("保存配额", () => { var value = checked((long)(double.Parse(quota.Text) * 1073741824)); Require(value >= 0); u["quota"] = value; db.Put("users", id, u); db.Log(user, "修改配额", u.S("name")); Render(); })); }
                continue;
            }
            if (!manage) continue;
            row.Children.Add(Btn("修改密码", () => Account(u)));
            void Change(string title, string key, JsonNode value) { row.Children.Add(Btn(title, () => { if (!Confirm(title + "并断开此账号的所有设备？")) return; u[key] = value; if (u.Admin()) u["write"] = true; db.Revoke(u); db.Log(user, title, u.S("name")); Render(); })); }
            if (id != uid && id != "owner")
            {
                Change(u.B("disabled") ? "恢复账号" : "停用账号", "disabled", !u.B("disabled"));
                if (uid == "owner") Change(u.Admin() ? "改为普通账号" : "设为管理员", "role", u.Admin() ? "user" : "admin");
                if (!u.Admin()) Change(u.B("write") ? "设为只读" : "允许写入", "write", !u.B("write"));
            }
            foreach (var device in db.All("devices").Where(x => x.S("user") == id && !x.B("desktop")))
            {
                panel.Children.Add(Text(device.S("peer") + "  " + device.S("agent")));
                panel.Children.Add(Btn("撤销设备", () => { if (Confirm("断开此设备并更新配对码？")) { db.Del("devices", device.S("id")); u["code"] = Pin(); db.Put("users", id, u); db.Log(user, "撤销设备", device.S("peer")); Render(); } }));
            }
        }
    }
    void Account(J? target)
    {
        var panel = Form(); var name = Field(panel, "账号", target?.S("name") ?? ""); name.IsReadOnly = target != null;
        var admin = new CheckBox { Content = "管理员", IsChecked = target?.Admin() == true, IsEnabled = uid == "owner" && target == null }; panel.Children.Add(admin);
        panel.Children.Add(Text("新密码 · 至少 10 位")); var pass = new PasswordBox { Padding = new Thickness(10) }; panel.Children.Add(pass);
        panel.Children.Add(TaskBtn("保存", async () =>
        {
            var pwd = pass.Password; var n = name.Text.Trim(); var elevated = admin.IsChecked == true && uid == "owner";
            if (target == null) { Require(user.Admin()); await Task.Run(() => db.Create(n, pwd, elevated)); }
            else { Require(uid == target.S("id") || user.Admin() && (!target.Admin() || uid == "owner")); target["password"] = await Task.Run(() => Password(pwd)); db.Revoke(target); db.Log(user, "修改密码", n); }
            Render();
        }));
        panel.Children.Add(Btn("返回", Render));
    }
    void Settings()
    {
        var p = Form(); var cfg = db.Config; var path = Field(p, "备份目录（留空关闭）", cfg.S("backupDir")); var hour = Field(p, "每日备份时间（0–23 时）", cfg.N("hour").ToString());
        var up = Field(p, "上传 KiB/s（0 不限）", cfg.N("upload").ToString()); var down = Field(p, "下载 KiB/s（0 不限）", cfg.N("download").ToString());
        if (dirty) { path.Text = draftPath; hour.Text = draftHour; up.Text = draftUp; down.Text = draftDown; }
        foreach (var input in new[] { path, hour, up, down }) input.TextChanged += (_, _) => { dirty = true; draftPath = path.Text; draftHour = hour.Text; draftUp = up.Text; draftDown = down.Text; };
        p.Children.Add(Btn("保存设置", () => { int h = int.Parse(hour.Text), a = int.Parse(up.Text), b = int.Parse(down.Text); Require(h >= 0 && h < 24 && a >= 0 && b >= 0); Require(path.Text == "" || Directory.Exists(path.Text), "请选择已有目录"); cfg["backupDir"] = path.Text; cfg["hour"] = h; cfg["upload"] = a; cfg["download"] = b; db.Put("config", "options", cfg); dirty = false; db.Log(user, "保存配置"); Status.Text = "设置已保存"; }));
        p.Children.Add(TaskBtn("按已保存配置立即备份", async () => { await Task.Run(db.Backup); Status.Text = "备份完成"; }));
    }
    internal void Verify(J u) { Opacity = 0; ShowInTaskbar = false; Show(); Workspace.Visibility = Visibility.Visible; Login.Visibility = Visibility.Collapsed; user = u; model.Load(u.Admin()); for (int i = 0; i < model.Menu.Count; i++) { Nav.SelectedIndex = i; UpdateLayout(); Require(Status.Text.StartsWith(lan.Url), page + " " + Status.Text); } exiting = true; Close(); }
}




