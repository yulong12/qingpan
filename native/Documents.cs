using System.IO.Compression;
using System.Xml;
using System.Xml.Linq;
using System.Runtime.InteropServices;
namespace Qing;

static class Documents
{
    public static bool Supported(string f) => Path.GetExtension(f).ToLowerInvariant() is ".txt" or ".csv" or ".md" or ".doc" or ".xls" or ".ppt" or ".docx" or ".xlsx" or ".pptx";
    public static string Preview(string file)
    {
        Require(Supported(file) && new FileInfo(file).Length <= 64 * 1024 * 1024, "不支持此文件或文件大于 64 MB");
        var ext = Path.GetExtension(file).ToLowerInvariant();
        if (ext is ".txt" or ".md" or ".csv")
        {
            using var reader = File.OpenText(file); char[] buf = new char[200000]; return new string(buf, 0, reader.ReadBlock(buf, 0, buf.Length));
        }
        if (ext is ".doc" or ".xls" or ".ppt") return Legacy(file);
        using var zip = ZipFile.OpenRead(file);
        Require(zip.Entries.Count <= 5000 && zip.Entries.Sum(e => e.Length) <= 104857600, "文档解压后超过限制");
        XDocument Load(ZipArchiveEntry entry)
        {
            using var input = entry.Open();
            using var xml = XmlReader.Create(input, new XmlReaderSettings { DtdProcessing = DtdProcessing.Prohibit, XmlResolver = null, MaxCharactersInDocument = 12000000 });
            return XDocument.Load(xml);
        }
        static string Runs(XElement x) => string.Concat(x.Descendants().Where(t => t.Name.LocalName == "t").Select(t => t.Value));
        var result = new StringBuilder();
        string[] shared = [];
        if (ext == ".xlsx" && zip.GetEntry("xl/sharedStrings.xml") is { } ss)
            shared = Load(ss).Descendants().Where(x => x.Name.LocalName == "si").Select(Runs).ToArray();
        foreach (var part in zip.Entries.Where(e => ext switch
        {
            ".docx" => e.FullName == "word/document.xml",
            ".xlsx" => e.FullName.StartsWith("xl/worksheets/sheet") && e.FullName.EndsWith(".xml"),
            _ => e.FullName.StartsWith("ppt/slides/slide") && e.FullName.EndsWith(".xml")
        }).OrderBy(e => e.Name.Length).ThenBy(e => e.Name))
        {
            var xml = Load(part);
            if (ext != ".docx") result.AppendLine("【" + Path.GetFileNameWithoutExtension(part.Name) + "】");
            foreach (var row in xml.Descendants().Where(n => n.Name.LocalName == (ext == ".xlsx" ? "row" : "p")))
            {
                if (ext != ".xlsx") result.Append(Runs(row));
                else foreach (var cell in row.Elements().Where(c => c.Name.LocalName == "c"))
                {
                    var v = cell.Elements().FirstOrDefault(x => x.Name.LocalName == "v")?.Value ?? Runs(cell);
                    if ((string?)cell.Attribute("t") == "s" && int.TryParse(v, out int index) && index >= 0 && index < shared.Length) v = shared[index];
                    result.Append(v).Append('\t'); if (result.Length >= 200000) break;
                }
                result.AppendLine(); if (result.Length >= 200000) return result.ToString(0, 200000) + "\n…";
            }
        }
        return result.ToString();
    }
    [ComImport, Guid("89BCB740-6119-101A-BCB7-00DD010655AF"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IFilter
    {
        [PreserveSig] int Init(uint flags, uint count, IntPtr props, out uint flagsOut);
        [PreserveSig] int GetChunk(IntPtr chunk);
        [PreserveSig] int GetText(ref uint count, IntPtr text);
    }
    [DllImport("query.dll", CharSet = CharSet.Unicode, ExactSpelling = true)]
    static extern int LoadIFilter(string path, IntPtr unknown, out IFilter result);
    static string Legacy(string file)
    {
        const string hint = "Windows 缺少此格式的文档筛选器，或文件已损坏。请另存为新版 Office 格式。";
        Require(LoadIFilter(file, IntPtr.Zero, out var filter) >= 0, hint);
        var mem = Marshal.AllocHGlobal(8192); var output = new StringBuilder();
        try
        {
            Require(filter.Init(0, 0, IntPtr.Zero, out _) >= 0, hint);
            for (int i = 0; i < 10000 && output.Length < 200000 && filter.GetChunk(mem) >= 0; i++)
            {
                if ((Marshal.ReadInt32(mem, 8) & 1) == 0) continue;
                while (output.Length < 200000)
                {
                    uint len = 4096; var code = filter.GetText(ref len, mem); if (code < 0 || len == 0 || len > 4096) break;
                    output.Append(Marshal.PtrToStringUni(mem, (int)len)); if (code != 0) break;
                }
                output.AppendLine();
            }
            Require(output.Length > 0, hint); return output.ToString();
        }
        finally { Marshal.FreeHGlobal(mem); Marshal.ReleaseComObject(filter); }
    }
    [DllImport("ntdll.dll")] static extern uint RtlComputeCrc32(uint initial, byte[] data, int length);
    public static string Extract(Store db, J user, string p)
    {
        Require(user.B("write") && Path.GetExtension(p).Equals(".zip", StringComparison.OrdinalIgnoreCase), "需要写权限及 ZIP 文件");
        var root = db.Folder(user); var file = Safe(root, p);
        using var zip = ZipFile.OpenRead(file);
        Require(zip.Entries.Count is > 0 and <= 5000, "压缩包为空或项目过多");
        var total = zip.Entries.Sum(x => x.Length); Require(total <= 4294967296L, "解压上限 4 GiB"); db.Space(user, total);
        var temp = Directory.CreateDirectory(Safe(db.Folder(user, "uploads"), Id())).FullName;
        try
        {
            byte[] buffer = new byte[65536];
            foreach (var e in zip.Entries)
            {
                var name = e.FullName.Replace('\\', '/'); var path = Safe(temp, name.TrimEnd('/'));
                Require(path.Length <= 3000 && name.Length > 0 && ((e.ExternalAttributes >> 16) & 0xf000) != 0xa000, "压缩包路径不受支持");
                if (name.EndsWith('/')) { Directory.CreateDirectory(path); continue; }
                Directory.CreateDirectory(Path.GetDirectoryName(path)!);
                using var input = e.Open(); using var output = new FileStream(path, FileMode.CreateNew, FileAccess.Write);
                int n; uint crc = 0; long written = 0;
                while ((n = input.Read(buffer)) != 0) { written += n; Require(written <= e.Length); crc = RtlComputeCrc32(crc, buffer, n); output.Write(buffer, 0, n); }
                Require(written == e.Length && crc == e.Crc32, "ZIP 校验失败");
            }
            var target = Unique(Path.GetDirectoryName(file)!, Path.GetFileNameWithoutExtension(file));
            Directory.Move(temp, target); db.Log(user, "解压", p); return Rel(root, target);
        }
        finally { if (Directory.Exists(temp)) Directory.Delete(temp, true); }
    }
}
