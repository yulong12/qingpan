using System.IO.Compression;
using System.Net.Http;
using System.Net.Http.Json;
namespace Qing;

static class MediaTests
{
    public static async Task Run(HttpClient client, string folder)
    {
        void Archive(string file, string path, string data)
        {
            using var zip = ZipFile.Open(Path.Combine(folder, file), ZipArchiveMode.Create);
            using var w = new StreamWriter(zip.CreateEntry(path).Open()); w.Write(data);
        }
        foreach (var (file, path, xml) in new[]{
        ("doc.docx","word/document.xml","<document><p><t>原生预览</t></p></document>"),
        ("sheet.xlsx","xl/worksheets/sheet1.xml","<sheet><row><c><v>原生预览</v></c></row></sheet>"),
        ("slides.pptx","ppt/slides/slide1.xml","<slide><p><t>原生预览</t></p></slide>")})
        {
            Archive(file, path, xml);
            var response = await client.GetFromJsonAsync<J>("/document?name=" + file);
            Require(response!.S("text").Contains("原生预览"), file);
        }
        Archive("test.zip", "sub/note.txt", "轻盘测试"); (await client.PostAsync("/extract?name=test.zip", null)).EnsureSuccessStatusCode();
        Require(File.ReadAllText(Safe(folder, "test/sub/note.txt")) == "轻盘测试");
        Archive("invalid.zip", "../out.txt", "invalid"); Require(!(await client.PostAsync("/extract?name=invalid.zip", null)).IsSuccessStatusCode && !Directory.Exists(Safe(folder, "invalid")));
        var icon = Path.Combine(AppContext.BaseDirectory, "mobile", "icon.png");
        File.Copy(icon, Safe(folder, "a.png")); File.Copy(icon, Safe(folder, "b.png"));
        File.WriteAllBytes(Safe(folder, "c.png"), [.. File.ReadAllBytes(icon), 0]);
        File.WriteAllText(Safe(folder, "damaged.png"), "invalid");
        var image = await client.GetByteArrayAsync("/file?name=a.png&view&thumb");
        Require(image.Length > 100 && image[0] == 255 && image[1] == 216);
        var groups = await client.GetFromJsonAsync<J>("/photos");
        Require(groups!["duplicates"]!.AsArray().Count == 1 && groups["similar"]!.AsArray().Count == 1, "相似照片检查失败");
    }
}
