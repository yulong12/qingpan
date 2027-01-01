using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using System.Diagnostics;
namespace Qing;

public partial class Shell
{
    void Preview(string p)
    {
        var f = Safe(db.Folder(user), p); db.Action(user, "recent", p);
        var panel = Form(); panel.Children.Add(Btn("← 返回", Render)); panel.Children.Add(Text(p, 18));
        if (Photos.Image(p)) panel.Children.Add(new Image { Source = Photos.Decode(f, 1440), Stretch = Stretch.Uniform });
        else { var text = Field(panel, "只读文本预览", Documents.Preview(f)); text.IsReadOnly = true; text.TextWrapping = TextWrapping.Wrap; }
    }
    void Album(string root, List<J> files)
    {
        var tools = new WrapPanel(); Add(tools); var query = Search();
        var panel = new StackPanel(); var scroll = new ScrollViewer { Content = panel, VerticalScrollBarVisibility = ScrollBarVisibility.Auto }; Add(scroll, false);
        var all = files.Where(f => !f.B("dir")).OrderByDescending(f => f.N("time")).Select(f => f.S("path")).Where(p => Photos.Image(p) || Path.GetExtension(p).ToLowerInvariant() is ".mov" or ".mp4").ToList();
        int generation = 0;
        async Task Tiles(IEnumerable<string> paths, int version)
        {
            var grid = new WrapPanel(); panel.Children.Add(grid);
            foreach (var p in paths)
            {
                if (version != generation || !ContentArea.Children.Contains(scroll)) return;
                var box = new StackPanel { Width = 145 };
                var tile = Btn("", () => { if (Photos.Image(p)) Preview(p); else { queries["我的网盘"] = Path.GetFileName(p); Nav.SelectedIndex = 0; } });
                tile.ToolTip = p; tile.Content = box; tile.Padding = new Thickness(5); grid.Children.Add(tile);
                var pic = new Image { Height = 108, Stretch = Stretch.UniformToFill }; box.Children.Add(pic);
                box.Children.Add(new TextBlock { Text = Path.GetFileName(p), TextTrimming = TextTrimming.CharacterEllipsis, Margin = new Thickness(4) });
                try { if (Photos.Image(p)) pic.Source = await Task.Run(() => Photos.Decode(Safe(root, p))); else box.Children.Insert(0, Text("▶ 视频")); }
                catch { box.Children.Insert(0, Text("图片解码器不可用")); }
            }
        }
        async void ShowAll() { panel.Children.Clear(); await Tiles(all.Where(p => p.Contains(query.Text, StringComparison.OrdinalIgnoreCase)), ++generation); }
        query.TextChanged += (_, _) => ShowAll(); tools.Children.Add(Btn("全部照片和视频", ShowAll));
        tools.Children.Add(TaskBtn("整理照片", async () =>
        {
            var token = ++generation; panel.Children.Clear(); var g = await Task.Run(() => Photos.Analyze(root));
            Status.Text = "照片整理完成 · 相似候选仅供人工核对";
            foreach (var kind in new[] { "完全重复", "相似候选", "拍摄区域" })
            {
                panel.Children.Add(Text(kind, 19));
                if (kind == "拍摄区域")
                {
                    if (g.Places.Count == 0) panel.Children.Add(Text("没有可读取的位置记录"));
                    foreach (var row in g.Places) { panel.Children.Add(Text((string)row[0])); await Tiles((List<string>)row[1], token); }
                }
                else
                {
                    IEnumerable<IEnumerable<string>> groups = kind == "完全重复" ? g.Duplicates : g.Similar;
                    int i = 0; foreach (var members in groups) { panel.Children.Add(Text($"第 {++i} 组")); await Tiles(members, token); }
                    if (i == 0) panel.Children.Add(Text("暂无匹配照片"));
                }
            }
        }));
        ShowAll();
    }
    static async Task<string> DiskHealth()
    {
        const string script = @"[Console]::OutputEncoding=[Text.Encoding]::UTF8
        Get-PhysicalDisk | ForEach-Object {
        $d=$_; $fields=@($d.FriendlyName,$d.MediaType,$d.HealthStatus)
        try {$r=$d | Get-StorageReliabilityCounter -ErrorAction Stop
        foreach($k in 'Temperature','Wear','PowerOnHours','ReadErrorsUncorrected','WriteErrorsUncorrected'){
        if($null -ne $r.$k){$fields+=($k+' '+$r.$k)}}}catch{$fields+='Counters unavailable'}
        $fields -join '   '}";
        var start = new ProcessStartInfo(Path.Combine(Environment.SystemDirectory, @"WindowsPowerShell\v1.0\powershell.exe"))
        {
            UseShellExecute = false,
            CreateNoWindow = true,
            RedirectStandardOutput = true,
            StandardOutputEncoding = Encoding.UTF8,
            WindowStyle = ProcessWindowStyle.Hidden
        };
        start.ArgumentList.Add("-NoProfile"); start.ArgumentList.Add("-NonInteractive"); start.ArgumentList.Add("-EncodedCommand"); start.ArgumentList.Add(Convert.ToBase64String(Encoding.Unicode.GetBytes(script)));
        using var process = Process.Start(start)!; var read = process.StandardOutput.ReadToEndAsync();
        if (!await Task.Run(() => process.WaitForExit(15000))) { process.Kill(); return "读取硬盘健康信息超时"; }
        var text = await read;
        return string.IsNullOrWhiteSpace(text) ? "设备未提供健康数据" : text.Replace("Healthy", "健康").Replace("Counters unavailable", "详细计数器不可用").Replace("Temperature", "温度 °C").Replace("PowerOnHours", "通电小时").Replace("Wear", "磨损 %").Replace("ReadErrorsUncorrected", "未修复读错误").Replace("WriteErrorsUncorrected", "未修复写错误");
    }
    Task<string>? health; DateTime scanned;
    async void Health(Panel panel)
    {
        panel.Children.Add(Text("硬盘健康与 SMART 计数器", 18)); var status = Text("读取中…"); panel.Children.Add(status);
        try
        {
            if (health == null || DateTime.UtcNow - scanned > TimeSpan.FromMinutes(2)) { scanned = DateTime.UtcNow; health = DiskHealth(); }
            status.Text = await health;
        }
        catch { status.Text = "设备未提供硬盘健康信息"; }
    }
}
