using System.Net;
using System.Net.NetworkInformation;
using Microsoft.AspNetCore.Builder;
using Microsoft.AspNetCore.Hosting;
using Microsoft.AspNetCore.Http;
using Microsoft.Extensions.Logging;
using System.Text.Json;
namespace Qing;

sealed class Lan(Store db, int port, bool local = false)
{
    WebApplication? host; Discovery? discovery;
    public string Url = "";
    public long Received, Sent;
    sealed class Watch : IDisposable
    {
        readonly FileSystemWatcher watcher;
        string version=Id();
        public string Version => System.Threading.Volatile.Read(ref version);
        public string Root => watcher.Path;
        public Watch(string path)
        {
            watcher=new FileSystemWatcher(path){IncludeSubdirectories=true};
            void Mark(object sender,EventArgs args)=>System.Threading.Volatile.Write(ref version,Id());
            watcher.Changed+=Mark; watcher.Created+=Mark; watcher.Deleted+=Mark;
            watcher.Renamed+=Mark; watcher.Error+=Mark;
            watcher.EnableRaisingEvents=true;
        }
        public void Dispose()=>watcher.Dispose();
    }
    readonly Dictionary<string,Watch> watchers=[];
    readonly CatalogPages catalog = new();
    sealed record StreamGrant(string Device,string Path,long Size,long Modified,long Until);
    readonly Dictionary<string,StreamGrant> streams = [];
    readonly Dictionary<string, (long, int)> failures = [];
    public async Task Start()
    {
        var b = WebApplication.CreateBuilder(Array.Empty<string>()); b.Logging.ClearProviders();
        var nic = NetworkInterface.GetAllNetworkInterfaces().Where(n => !local && n.OperationalStatus == OperationalStatus.Up && n.NetworkInterfaceType is NetworkInterfaceType.Wireless80211 or NetworkInterfaceType.Ethernet && !System.Text.RegularExpressions.Regex.IsMatch(n.Description, "virtual|vpn|tunnel|hyper-v|vmware", System.Text.RegularExpressions.RegexOptions.IgnoreCase)).SelectMany(n => n.GetIPProperties().UnicastAddresses).FirstOrDefault(n => n.Address.GetAddressBytes() is [10, _, _, _] or [192, 168, _, _] or [172, >= 16 and <= 31, _, _]);
        var ip = nic?.Address ?? IPAddress.Loopback;
        Require(nic == null || nic.PrefixLength >= 8, "局域网掩码无效"); var net = new System.Net.IPNetwork(new IPAddress(ip.GetAddressBytes().Zip((nic?.IPv4Mask ?? IPAddress.Parse("255.0.0.0")).GetAddressBytes(), (a, m) => (byte)(a & m)).ToArray()), nic?.PrefixLength ?? 8);
        var pem = local ? null : Environment.GetEnvironmentVariable("TLS_CERT"); var privateKey = local ? null : Environment.GetEnvironmentVariable("TLS_KEY");
        Require((pem == null) == (privateKey == null), "请同时设置 TLS_CERT 和 TLS_KEY");
        var scheme = pem == null ? "http" : "https"; Url = $"{scheme}://{ip}:{port}";
        void Listen(Microsoft.AspNetCore.Server.Kestrel.Core.ListenOptions opt)
        {
            if (pem == null) return;
            using var cert = System.Security.Cryptography.X509Certificates.X509Certificate2.CreateFromPemFile(pem, privateKey);
            opt.UseHttps(System.Security.Cryptography.X509Certificates.X509CertificateLoader.LoadPkcs12(cert.Export(System.Security.Cryptography.X509Certificates.X509ContentType.Pkcs12), null));
        }
        b.WebHost.ConfigureKestrel(k => { k.Listen(IPAddress.Loopback, port, Listen); if (nic != null) k.Listen(ip, port, Listen); k.Limits.MaxRequestBodySize = 8388608; });
        host = b.Build();
        host.Run(async c =>
        {
            var r = c.Request; var peer = c.Connection.RemoteIpAddress!;
            if (!(net.Contains(peer) && peer.GetAddressBytes() is [10, _, _, _] or [192, 168, _, _] or [172, >= 16 and <= 31, _, _]) && !IPAddress.IsLoopback(peer) || r.Host.Host != c.Connection.LocalIpAddress!.ToString() || r.Headers.Origin.Count > 0 && r.Headers.Origin.ToString() != r.Scheme + "://" + r.Host) { c.Response.StatusCode = 403; return; }
            c.Response.Headers["X-Content-Type-Options"] = "nosniff"; c.Response.Headers["Cache-Control"] = "no-store";
            try
            {
                var route = r.Path.Value!;
                if (HttpMethods.IsGet(r.Method) && new[] { "/", "/app.js", "/style.css", "/icon.png", "/app.webmanifest", "/sha2.js", "/_md.js", "/_u64.js", "/utils.js" }.Contains(route))
                {
                    var asset = route == "/" ? "index.html" : route[1..];
                    await Results.File(Path.Combine(AppContext.BaseDirectory, "mobile", asset), Mime(asset)).ExecuteAsync(c); return;
                }
                if (route == "/client") { await c.Response.WriteAsJsonAsync(new { desktop = false, passwordLogin = r.IsHttps }); return; }
                await db.Gate.WaitAsync(c.RequestAborted); IResult result;
                try { result = await Handle(c, route, peer.ToString()); } finally { db.Gate.Release(); }
                await result.ExecuteAsync(c);
            }
            catch (Exception e) { if (!c.Response.HasStarted) { c.Response.StatusCode = 400; await c.Response.WriteAsJsonAsync(new { error = e is InvalidOperationException ? e.Message : "操作失败，请检查文件与磁盘空间" }); } }
        });
        await host.StartAsync(); if (nic != null) try { discovery = new Discovery(ip, port, Url); } catch (System.Net.Sockets.SocketException) { /* manual pairing remains available */ }
    }
    public async Task Stop() { discovery?.Dispose(); if (host != null) { await host.StopAsync(); await host.DisposeAsync(); host = null; } foreach(var watch in watchers.Values) watch.Dispose(); watchers.Clear(); streams.Clear(); }
    static string Mime(string f) => Path.GetExtension(f).ToLowerInvariant() switch { ".js" => "text/javascript", ".css" => "text/css", ".html" => "text/html; charset=utf-8", ".png" => "image/png", ".jpg" or ".jpeg" => "image/jpeg", ".gif" => "image/gif", ".webp" => "image/webp", ".mp4" or ".mov" => "video/mp4", ".mp3" => "audio/mpeg", ".pdf" => "application/pdf", ".webmanifest" => "application/manifest+json", _ => "application/octet-stream" };
    async Task<IResult> Handle(HttpContext c, string route, string peer)
    {
        var r = c.Request; string Q(string k) => r.Query[k].ToString();
        bool post = r.Method == "POST", get = r.Method == "GET";
        async Task<J> Body() => await r.ReadFromJsonAsync<J>() ?? throw new Exception();
        if (route.StartsWith("/shared/") && (get || post))
        {
            var code = route[8..];
            c.Response.Headers.CacheControl="no-store";
            if(get && db.Get("shares",Hash(Encoding.UTF8.GetBytes(code)))?["password"] != null)
                return Results.Content("<meta charset=utf-8><meta name=viewport content='width=device-width'><form method=post>轻盘 · 提取码 <input name=pin type=password inputmode=numeric pattern='[0-9]{6}' required><button>下载</button></form>","text/html; charset=utf-8");
            if(post) Require(r.HasFormContentType && r.ContentLength is >0 and <128);
            var file = db.Shared(code,post ? (await r.ReadFormAsync())["pin"].ToString() : "");
            return Results.File(file, "application/octet-stream", Path.GetFileName(file));
        }
        if ((route == "/pair" || route == "/login" && r.IsHttps) && post)
        {
            var (start, count) = failures.GetValueOrDefault(peer); if (Now - start > 60000) { start = Now; count = 0; }
            Require(count < 8, "请稍后再试");
            var code = r.Headers["X-Code"].ToString(); var account = db.All("users").FirstOrDefault(a => !a.B("disabled") && code.Length == 8 && a.S("code") == code);
            if (route == "/login") { var login = await Body(); account = db.All("users").FirstOrDefault(x => !x.B("disabled") && x.S("name") == login.S("name") && login.S("password").Length <= 128 && Match(x, login.S("password"))); }
            if (account == null) { failures[peer] = (start, count + 1); return Results.Json(new { error = "配对码错误" }, statusCode: 401); }
            var token = Id(); var key = Hash(Encoding.UTF8.GetBytes(token)); db.Put("devices", key, new J { ["id"] = key, ["user"] = account.S("id"), ["peer"] = peer, ["time"] = Now, ["agent"] = r.Headers.UserAgent.ToString() });
            db.Log(account, "配对", peer); c.Response.Cookies.Append("drive", token, new() { HttpOnly = true, SameSite = SameSiteMode.Strict, Path = "/" }); return Results.Json(new { token });
        }
        var auth = r.Headers.Authorization.ToString(); var sid = Hash(Encoding.UTF8.GetBytes(auth.StartsWith("Bearer ") ? auth[7..] : r.Cookies["drive"] ?? ""));
        StreamGrant? grant = null;
        if (route.StartsWith("/stream/"))
        {
            if (!(get || r.Method == "HEAD") || !streams.TryGetValue(route[8..],out grant) || grant.Until <= Now)
                return Results.Unauthorized();
            sid = grant.Device;
            route = "/file";
        }
        var device = db.Get("devices", sid); var u = device == null ? null : db.Get("users", device.S("user"));
        if (u == null || device == null || u.B("disabled") || device.B("desktop") || device.N("expires") > 0 && device.N("expires") < Now) return Results.Json(new { error = "请重新配对" }, statusCode: 401);
        var uid = u.S("id"); var root = db.Folder(u);
        if (route == "/changes" && get)
        {
            if (!watchers.TryGetValue(uid,out var watch) || watch.Root!=root)
            {
                watch?.Dispose();
                if(watchers.Count>=32){var first=watchers.First();first.Value.Dispose();watchers.Remove(first.Key);}
                watchers[uid]=watch=new Watch(root);
            }
            c.Response.Headers.CacheControl="no-store";
            return Results.Json(new {stamp=watch.Version+"-"+db.Revision(uid), protocol=3});
        }
        if (route == "/stream" && post)
        {
            var path = (await Body()).S("path");
            var file = new FileInfo(Safe(root,path));
            Require(file.Exists,"文件不存在");
            foreach (var k in streams.Where(x=>x.Value.Until<=Now).Select(x=>x.Key).ToArray()) streams.Remove(k);
            if(streams.Count>=512) streams.Remove(streams.MinBy(x=>x.Value.Until).Key);
            var ticket = Convert.ToHexString(System.Security.Cryptography.RandomNumberGenerator.GetBytes(32));
            streams[ticket] = new(sid,path,file.Length,file.LastWriteTimeUtc.Ticks,Now+14400000);
            c.Response.Headers.CacheControl = "no-store";
            return Results.Json(new {ticket});
        }
        if (route == "/logout" && post) { db.Del("devices", sid); return Results.Json(new { ok = true }); }
        if (route == "/files" && get && Q("sync") == "1") return catalog.Read(db,u,sid,r);
        if (route == "/files" && get) return Results.Json(new { entries = db.List(u).ToArray(), trash = db.All("trash:" + uid), free = new DriveInfo(root).AvailableFreeSpace, quota = u.N("quota"), uid, user = u.S("name"), write = u.B("write"), admin = false, desktop = false, secure = r.IsHttps });
        if (route == "/history" && get) return Results.Json(db.All("history:" + uid));
        if (route == "/verify" && post) { var data = await Body(); Require(Digest(Safe(root, data.S("path"))) == data.S("hash"), "校验失败"); return Results.Json(new { verified = true }); }
        if (route == "/action" && post) { var data = await Body(); var op = data.S("op"); foreach (var p in op == "mkdir" ? new[] { "" } : data["paths"]!.AsArray().Select(x => x!.ToString()).ToArray()) db.Action(u, op, p, data.S("name"), data.S("target")); return Results.Json(new { ok = true }); }
        if (route == "/zip" && get) return Results.File(Extras.Zip(root, r.Query["path"].Select(x => x!)), "application/zip", "轻盘.zip");
        if ((route == "/share" || route == "/share/limited") && post)
        {
            var data = await Body(); var op = data.S("op"); var id = data.S("id");
            if (op == "create") return Results.Json(new { link = Url + db.Share(u, data.S("p"), data.N("hours"),data.S("pin"),data.N("maximum")) });
            if (op == "cancel") { Require(db.Get("shares", id)?.S("user") == uid); db.Del("shares", id); }
            return Results.Json(db.All("shares").Where(x => x.S("user") == uid && x.N("expires") > Now).Select(x=>new {id=x.S("id"),p=x.S("p"),expires=x.N("expires"),downloads=x.N("downloads"),maximum=x.N("maximum"),locked=x["password"]!=null}));
        }
        async Task<byte[]> Bytes() { using var mem = new MemoryStream(); await r.Body.CopyToAsync(mem); return mem.ToArray(); }
        if (route == "/version" && (post || r.Method == "PUT"))
        {
            var data = post ? await Body() : new J(); db.Version(u, Q("name"), post ? data.S("op") : "replace", data.S("id"), post ? null : await Bytes()); return Results.Json(new { ok = true });
        }
        if (route == "/vault" && r.IsHttps && (post || r.Method == "PUT"))
        {
            var data = post ? await Body() : new J { ["op"] = "upload", ["password"] = Encoding.UTF8.GetString(Convert.FromBase64String(r.Headers["X-Vault"].ToString())) };
            var op = data.S("op"); if (op == "status") return Results.Json(new { exists = db.Get("vault-keys", uid) != null });
            var key = db.Unlock(u, data.S("password"), op == "init");
            try
            {
                if (op is "list" or "init") return Results.Json(db.All("vault:" + uid));
                if (op is "read" or "remove") { var bytes = db.ReadVault(u, key, data.S("id"), op == "remove"); return op == "read" ? Results.Bytes(bytes) : Results.Json(new { ok = true }); }
                var name = op == "upload" ? Q("name") : Path.GetFileName(data.S("p"));
                return Results.Json(new { id = db.Seal(u, key, name, op == "upload" ? await Bytes() : Extras.SmallFile(Safe(root, data.S("p")))) });
            }
            finally { CryptographicOperations.ZeroMemory(key); }
        }
        if (route == "/photos" && get)
        {
            return Results.Json(Photos.Analyze(root));
        }
        if (get || r.Method == "HEAD")
        {
            var p = grant?.Path ?? Q("name"); var f = Safe(root, p); var info = new FileInfo(f);
            if (grant != null && (!info.Exists || grant.Size!=info.Length || grant.Modified!=info.LastWriteTimeUtc.Ticks)) return Results.Unauthorized(); Require(info.Exists, "文件不存在");
            if (route == "/details") return Results.Json(new { created = new DateTimeOffset(info.CreationTimeUtc).ToUnixTimeMilliseconds(), hash = Digest(f), versions = db.All("versions:" + uid).Where(v => v.S("path") == p) });
            if (route == "/document") return Results.Json(new { text = Documents.Preview(f) });
            if (route == "/file")
            {
                if (Photos.Image(f) && r.Query.ContainsKey("view") && (r.Query.ContainsKey("thumb") || Mime(f) == "application/octet-stream")) return Results.Bytes(Photos.Jpeg(f, r.Query.ContainsKey("thumb") ? 320 : 1600), "image/jpeg"); var mime = Mime(f); if (mime.StartsWith("text/")) mime = "application/octet-stream";
                var tag = new Microsoft.Net.Http.Headers.EntityTagHeaderValue($"\"{info.Length:x}-{info.LastWriteTimeUtc.Ticks:x}\"");
                var speed = db.Config.N("download");
                if (r.Method == "GET") { db.Log(u, "下载", p, info.Length); Sent += info.Length; }
                return Results.File(new Paced(f, speed), mime, r.Query.ContainsKey("view") ? null : info.Name, enableRangeProcessing: true, entityTag: tag);
            }
        }
        Require(u.B("write"), "账号只读");
        if (route == "/extract" && post) return Results.Json(new { path = Documents.Extract(db, u, Q("name")) }); if (route == "/begin" && post)
        {
            var request = await Body(); J d = new() { ["name"] = request.S("name"), ["dir"] = request.S("dir"), ["hash"] = request.S("hash"), ["size"] = request.N("size"), ["live"] = request.S("live")[..Math.Min(100, request.S("live").Length)], ["taken"] = request.N("taken"), ["backup"] = request.B("backup") }; var dir = d.S("dir"); var name = Leaf(d.S("name")); var hash = d.S("hash"); var size = d.N("size");
            Require(size >= 0 && hash.Length == 64 && hash.All(Uri.IsHexDigit)); var folder = Safe(root, dir);
            if (d.B("backup")) { Require(dir.StartsWith("相册备份/") && dir.Split('/').Length <= 10); Directory.CreateDirectory(folder); }
            Require(Directory.Exists(folder));
            foreach (var m in db.All("meta:" + uid).Where(m => m.S("hash") == hash && !m.S("path").StartsWith(':')))
            {
                var path = m.S("path"); var saved = Safe(root, path); if ((!d.B("backup") || Path.GetDirectoryName(saved) == folder) && File.Exists(saved) && Digest(saved) == hash) return Results.Json(new { path, name = Path.GetFileName(saved), duplicate = true });
            }
            var id = Hash(JsonSerializer.SerializeToUtf8Bytes(new object[] { dir, name, hash, size }, new JsonSerializerOptions { Encoder = System.Text.Encodings.Web.JavaScriptEncoder.UnsafeRelaxedJsonEscaping }));
            var tmp = Safe(db.Folder(u, "uploads"), id); long offset = File.Exists(tmp) ? new FileInfo(tmp).Length : 0; db.Space(u, size - offset); d["id"] = id; d["updated"] = Now; db.Put("uploads:" + uid, id, d); return Results.Json(new { id, offset });
        }
        if (route == "/chunk" || route == "/file" && r.Method == "PUT")
        {
            var direct = route == "/file"; var id = direct ? Id() : Leaf(Q("id")); var scope = "uploads:" + uid;
            J d = direct ? new J { ["name"] = Leaf(Q("name")), ["dir"] = Q("dir"), ["hash"] = r.Headers["X-SHA256"].ToString(), ["size"] = r.ContentLength } : db.Get(scope, id) ?? throw new Exception();
            var tmp = Safe(db.Folder(u, "uploads"), id);
            if (r.Method == "DELETE") { File.Delete(tmp); db.Del(scope, id); return Results.Json(new { ok = true }); }
            Require(r.Method == "PUT" && r.ContentLength.HasValue); long len = r.ContentLength!.Value, offset = direct ? 0 : long.Parse(Q("offset"));
            Require(offset >= 0 && offset + len <= d.N("size")); db.Space(u, len);
            await using (var output = new FileStream(tmp, FileMode.OpenOrCreate, FileAccess.Write, FileShare.None))
            {
                Require(output.Length == offset, "分块偏移不匹配"); output.Position = offset;
                var speed = db.Config.N("upload"); byte[] buffer = new byte[65536]; int n;
                while ((n = await r.Body.ReadAsync(buffer, c.RequestAborted)) > 0) { await output.WriteAsync(buffer.AsMemory(0, n)); Received += n; if (speed > 0) await Task.Delay((int)(n * 1000L / 1024 / speed), c.RequestAborted); }
            }
            offset += len; if (offset < d.N("size")) return Results.Json(new { id, offset });
            var hash = Digest(tmp); if (d.S("hash") != "" && hash != d.S("hash")) { File.Delete(tmp); db.Del(scope, id); throw new InvalidOperationException("完整性校验失败"); }
            var to = Unique(Safe(root, d.S("dir")), d.S("name")); File.Move(tmp, to); var path = Rel(root, to);
            d["path"] = path; d["hash"] = hash; d["time"] = new DateTimeOffset(File.GetLastWriteTimeUtc(to)).ToUnixTimeMilliseconds(); db.Put("meta:" + uid, path, d); db.Del(scope, id); db.Log(u, "上传", path, offset); return Results.Json(new { path, name = Path.GetFileName(to), hash });
        }
        return Results.Json(new { error = "暂不支持此操作" }, statusCode: 404);
    }
    sealed class Paced(string file, long speed) : FileStream(file, FileMode.Open, FileAccess.Read, FileShare.Read)
    {
        public override async ValueTask<int> ReadAsync(Memory<byte> buffer, System.Threading.CancellationToken token = default)
        {
            var n = await base.ReadAsync(buffer, token); if (speed > 0) await Task.Delay((int)(n * 1000L / 1024 / speed), token); return n;
        }
    }
}

