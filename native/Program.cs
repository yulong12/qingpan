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
    static async Task VerifyCatalog(HttpClient client,Store db,J owner,J other)
    {
        async Task<J> Page(string query)
        {
            using var reply = await client.GetAsync("/files?sync=1&"+query);
            reply.EnsureSuccessStatusCode();
            return JsonNode.Parse(await reply.Content.ReadAsStringAsync())!.AsObject();
        }
        var root = db.Folder(owner);
        var stamp = JsonNode.Parse(await client.GetStringAsync("/changes"))!.S("stamp");
        File.WriteAllText(Path.Combine(root,"分页.txt"),"2");
        for(int i=0;i<50 && JsonNode.Parse(await client.GetStringAsync("/changes"))!.S("stamp")==stamp;i++)await Task.Delay(40);
        Require(JsonNode.Parse(await client.GetStringAsync("/changes"))!.S("stamp")!=stamp);
        File.WriteAllText(Path.Combine(db.Folder(other),"隔离.txt"),"private");
        Require(!(await client.GetAsync("/files?sync=1&limit=0")).IsSuccessStatusCode);
        Require(!(await client.GetAsync("/files?sync=1&limit=513")).IsSuccessStatusCode);
        var first = await Page("limit=1");
        var revision = first.S("revision");
        Require(first.B("reset") && first["entries"]!.AsArray().Count==1 && first.S("next")!="");
        var cursor = "cursor="+first.S("next");
        using var second = new HttpClient(new HttpClientHandler {UseProxy=false,UseCookies=false}) {BaseAddress=client.BaseAddress};
        second.DefaultRequestHeaders.Add("X-Code",other.S("code"));
        var pair = await second.PostAsync("/pair",null);
        var token = JsonNode.Parse(await pair.Content.ReadAsStringAsync())!.S("token");
        second.DefaultRequestHeaders.Authorization = new("Bearer",token);
        var foreign = JsonNode.Parse(await second.GetStringAsync("/files?sync=1&"+cursor))!;
        Require(foreign.B("restart") && foreign["entries"]==null);
        File.Delete(Path.Combine(db.Folder(other),"隔离.txt"));
        db.Action(owner,"trash","分页.txt");
        var delta = await Page("since="+revision+"&limit=1");
        Require(!delta.B("reset") && delta.S("next")!="");
        var last = await Page(cursor);
        Require(last.S("revision")==revision && last.S("next")=="" && last["entries"]![0]!.S("path")!=first["entries"]![0]!.S("path"));
        Require((await Page(cursor)).B("restart"));
        var next = await Page("cursor="+delta.S("next"));
        Require(delta["trash"]!.AsArray().Count==1 && next["removed"]![0]!.ToString()=="分页.txt");
        db.Action(owner,"purge",delta["trash"]![0]!.S("id"));
        var clean = await Page("since="+delta.S("revision"));
        Require(clean["removedTrash"]!.AsArray().Count==1 && !clean.B("reset"));
        var same = await Page("since="+clean.S("revision"));
        Require(same.S("revision")==clean.S("revision") && !same.B("reset") && same["entries"]!.AsArray().Count==0);
        Require((await Page("since=unknown")).B("reset"));

        // The verification server uses a fresh temporary home. Exercise multiple default-size pages.
        var testDir = Directory.CreateDirectory(Path.Combine(root,"catalog-"+Id())).FullName;
        try
        {
            int count = Environment.GetEnvironmentVariable("QINGPAN_STRESS")=="1" ? 100000 : 1000;
            int expectedPages = (count+257)/256;
            for (int i=0;i<count;i++) File.WriteAllText(Path.Combine(testDir,$"{i:D4}.txt"),"data");
            Require((await Page("dir="))["entries"]!.AsArray().Count==2);
            Require((await Page("dir="+Path.GetFileName(testDir)))["entries"]!.AsArray().Count==256);
            var paths = new HashSet<string>();
            var page = await Page("limit=256");
            var snapshot = page.S("revision");
            int pages = 0;
            while (true)
            {
                var entries = page["entries"]!.AsArray();
                Require(entries.Count <= 256 && page.S("revision")==snapshot && ++pages<=expectedPages);
                foreach (var row in entries) Require(paths.Add(row!.S("path")));
                if (page.S("next")=="") break;
                page = await Page("cursor="+page.S("next"));
            }
            Require(paths.Count==count+2 && pages==expectedPages);
            File.AppendAllText(Path.Combine(testDir,"0256.txt"),"changed");
            var changed = await Page("since="+snapshot);
            Require(!changed.B("reset") && changed["entries"]!.AsArray().Count==1 &&
                changed["entries"]![0]!.S("name")=="0256.txt" && changed.S("next")=="");
        }
        finally { Directory.Delete(testDir,true); }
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
        var ticket = (await Read(await client.PostAsJsonAsync("/stream", new {path=input.name}))).S("ticket");
        using var media = new HttpClient {BaseAddress=client.BaseAddress};
        media.DefaultRequestHeaders.Range = new(2,6);
        var range = await media.GetAsync("/stream/"+ticket+"?name=other&view=1");
        Require((int)range.StatusCode==206 && (await range.Content.ReadAsByteArrayAsync()).SequenceEqual(bytes[2..7]));
        Require((int)(await media.GetAsync("/stream/bad")).StatusCode==401);
        var created = await Read(await client.PostAsJsonAsync("/share/limited",new {op="create",p=input.name,hours=1,pin="123456",maximum=1}));
        var protectedLink = created.S("link");
        var listings = await (await client.PostAsJsonAsync("/share",new {op="list"})).Content.ReadAsStringAsync();
        Require(!listings.Contains("password") && !listings.Contains("digest") && listings.Contains("\"locked\":true"));
        Require((await media.GetStringAsync(protectedLink)).Contains("name=pin"));
        async Task<HttpResponseMessage> Unlock(string pin) => await media.PostAsync(protectedLink,new FormUrlEncodedContent(new Dictionary<string,string>{{"pin",pin}}));
        Require(!(await Unlock("000000")).IsSuccessStatusCode);
        Require((await Unlock("123456")).IsSuccessStatusCode);
        Require(!(await Unlock("123456")).IsSuccessStatusCode);
        await VerifyCatalog(client,db,owner,user);
        Require(!(await client.GetAsync("/file?name=../drive.db")).IsSuccessStatusCode);
        db.Action(owner, "star", input.name); db.Action(owner, "trash", input.name);
        db.Action(owner, "restore", db.All("trash:owner").Single().S("id"));
        Require(db.List(owner).Single().B("star") && !db.List(user).Any());
        db.Version(owner, input.name, "save"); db.Version(owner, input.name, "replace", replacement: new byte[] { 42 }); var old = db.All("versions:owner").Last(); db.Version(owner, input.name, "restore", old.S("id")); Require(Digest(Safe(db.Folder(owner), input.name)) == Hash(bytes));
        var key = db.Unlock(owner, "test-vault-only", true); var sealedId = db.Seal(owner, key, input.name, bytes); Require(db.ReadVault(owner, key, sealedId).SequenceEqual(bytes));
        var link = db.Share(owner, input.name, 1); Require((await client.GetByteArrayAsync(link)).SequenceEqual(bytes));
        await MediaTests.Run(client, db.Folder(owner));
        var active = (await Read(await client.PostAsJsonAsync("/stream", new {path=input.name}))).S("ticket");
        db.Revoke(owner);
        Require((int)(await media.GetAsync("/stream/"+active)).StatusCode==401); Require((int)(await client.GetAsync("/files")).StatusCode == 401);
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


