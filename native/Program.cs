using System.Windows;
using System.Net.Http;
using System.Net.Http.Json;
using System.Threading;
namespace Qing;

static class Program
{
    [STAThread]
    public static int Main(string[] args)
    {
        var verify = args.Contains("--verify"); var profile = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "QingPanNative");
        var home = verify ? Path.Combine(Path.GetTempPath(), "qing-native-" + Id()) : Path.Combine(profile, "storage");
        using var mutex = new Mutex(true, verify ? Id() : "Local\\QingPanNative", out bool first);
        try
        {
            var configPath = Path.Combine(profile, "storage.path"); if (!verify && File.Exists(configPath)) { home = Path.GetFullPath(File.ReadAllText(configPath).Trim()); Require(Directory.Exists(Path.GetDirectoryName(home)), "找不到存储磁盘"); }
            Require(first, "轻盘已在运行，请双击托盘图标。");
            SQLitePCL.raw.SetProvider(new SQLitePCL.SQLite3Provider_winsqlite3());
            if (args.Length == 2 && args[0] == "--import") { Migration.Import(args[1], home); return 0; }
            var app = new Application(); if (verify) app.ShutdownMode = ShutdownMode.OnExplicitShutdown;
            using var db = new Store(home);
            var server = new Lan(db, verify ? 24817 : 8788, verify);
            Task.Run(server.Start).GetAwaiter().GetResult();
            try
            {
                if (verify)
                {
                    var owner = Task.Run(() => Test(db, server)).GetAwaiter().GetResult();
                    new Shell(db, server).Verify(owner); new Shell(db, server).Verify(db.All("users").First(x => !x.Admin()));
                    return 0;
                }
                var shell = new Shell(db, server); if (args.Contains("--tray")) shell.StartHidden(); return app.Run(shell);
            }
            finally { Task.Run(server.Stop).GetAwaiter().GetResult(); }
        }
        catch (Exception ex)
        {
            if (verify || args.Contains("--import")) File.WriteAllText(Path.Combine(AppContext.BaseDirectory, "verify-error.log"), ex.ToString());
            else MessageBox.Show(ex.Message, "轻盘启动失败"); return 1;
        }
        finally { if (verify && Directory.Exists(home)) Directory.Delete(home, true); }
    }
    static async Task<J> Test(Store db, Lan server)
    {
        var owner = db.Create("管理员", "native-only-test"); Require(Match(owner, "native-only-test") && !Match(owner, "wrong"));
        var user = db.Create("测试用户", "native-only-test"); Require(db.Root(user) != db.Root(owner));
        using var client = new HttpClient(new HttpClientHandler { UseProxy = false, UseCookies = false }) { BaseAddress = new Uri(server.Url) };
        Require((int)(await client.GetAsync("/files")).StatusCode == 401);
        client.DefaultRequestHeaders.Add("X-Code", owner.S("code"));
        async Task<J> Read(HttpResponseMessage r) { var s = await r.Content.ReadAsStringAsync(); Require(r.IsSuccessStatusCode, s); return JsonNode.Parse(s)!.AsObject(); }
        var token = (await Read(await client.PostAsync("/pair", null))).S("token");
        client.DefaultRequestHeaders.Authorization = new("Bearer", token);
        var bytes = Encoding.UTF8.GetBytes("原生轻盘 LAN 测试"); var input = new { name = "上传.txt", size = bytes.Length, hash = Hash(bytes), dir = "" };
        async Task<J> Begin() => await Read(await client.PostAsJsonAsync("/begin", input));
        var id = (await Begin()).S("id");
        await Read(await client.PutAsync("/chunk?id=" + id + "&offset=0", new ByteArrayContent(bytes[..3])));
        Require((await Begin()).N("offset") == 3);
        await Read(await client.PutAsync("/chunk?id=" + id + "&offset=3", new ByteArrayContent(bytes[3..])));
        Require((await Begin()).B("duplicate")); Require((await client.GetByteArrayAsync("/file?name=上传.txt")).SequenceEqual(bytes));
        Require((await Read(await client.GetAsync("/files?deep")))["entries"]!.AsArray().Count == 1);
        Require(!(await client.GetAsync("/file?name=../drive.db")).IsSuccessStatusCode);
        db.Action(owner, "star", input.name); db.Action(owner, "trash", input.name);
        db.Action(owner, "restore", db.All("trash:owner").Single().S("id"));
        Require(db.List(owner).Single().B("star") && !db.List(user).Any());
        db.Version(owner, input.name, "save"); db.Version(owner, input.name, "replace", replacement: new byte[] { 42 }); var old = db.All("versions:owner").Last(); db.Version(owner, input.name, "restore", old.S("id")); Require(Digest(Safe(db.Folder(owner), input.name)) == Hash(bytes));
        var key = db.Unlock(owner, "test-vault-only", true); var sealedId = db.Seal(owner, key, input.name, bytes); Require(db.ReadVault(owner, key, sealedId).SequenceEqual(bytes));
        var link = db.Share(owner, input.name, 1); Require((await client.GetByteArrayAsync(link)).SequenceEqual(bytes));
        await MediaTests.Run(client, db.Folder(owner)); db.Revoke(owner); Require((int)(await client.GetAsync("/files")).StatusCode == 401);
        var scratch = Directory.CreateDirectory(Path.Combine(Path.GetTempPath(), "qing-test-" + Id())).FullName;
        try
        {
            db.Put("config", "options", new J { ["backupDir"] = scratch }); db.Backup();
            var clone = Path.Combine(scratch, "clone"); Migration.Import(Directory.GetDirectories(scratch).Single(), clone);
            using var imported = new Store(clone); var migrated = imported.Get("users", "owner")!;
            Require(Match(migrated, "native-only-test") && Digest(Safe(imported.Folder(migrated), input.name)) == Hash(bytes));
            imported.Migrate(migrated, scratch); Require(Digest(Safe(imported.Folder(migrated), input.name)) == Hash(bytes));
        }
        finally { Directory.Delete(scratch, true); }
        return owner;
    }
}


