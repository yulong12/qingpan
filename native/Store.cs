global using System;
global using System.Linq;
global using System.IO;
global using System.Collections.Generic;
global using System.Text;
global using System.Text.Json.Nodes;
global using System.Security.Cryptography;
global using System.Threading.Tasks;
global using J = System.Text.Json.Nodes.JsonObject;
global using static Qing.Util;
using Microsoft.Data.Sqlite;
using Org.BouncyCastle.Crypto.Generators;
namespace Qing;

static class Util
{
    public static string S(this JsonNode o, string k) => o[k]?.ToString() ?? "";
    public static long N(this JsonNode o, string k) => long.TryParse(o.S(k), out var v) ? v : 0;
    public static bool B(this JsonNode o, string k) => o[k]?.GetValue<bool>() == true;
    public static bool Admin(this J u) => u.S("id") == "owner" || u.S("role") == "admin";
    public static long Now => DateTimeOffset.UtcNow.ToUnixTimeMilliseconds();
    public static string Id() => Guid.NewGuid().ToString();
    public static string Hash(byte[] bytes) => Convert.ToHexStringLower(SHA256.HashData(bytes));
    public static string Digest(string file) { using var f = File.OpenRead(file); return Convert.ToHexStringLower(SHA256.HashData(f)); }
    public static void Require(bool ok, string error = "参数无效") { if (!ok) throw new InvalidOperationException(error); }
    public static string Leaf(string name)
    {
        Require(name.Length > 0 && name.TrimEnd(' ', '.') == name && name.IndexOfAny(Path.GetInvalidFileNameChars()) < 0 && !System.Text.RegularExpressions.Regex.IsMatch(name, @"^(CON|PRN|AUX|NUL|COM\d|LPT\d)(\.|$)", System.Text.RegularExpressions.RegexOptions.IgnoreCase), "文件名无效"); return name;
    }
    public static string Safe(string root, string p = "")
    {
        var f = root;
        void Check() { if (Path.Exists(f)) Require(!File.GetAttributes(f).HasFlag(FileAttributes.ReparsePoint), "不支持链接"); }
        Check(); if (p.Length > 0) foreach (var n in p.Split('/')) { f = Path.Combine(f, Leaf(n)); Check(); }
        return f;
    }
    public static string Unique(string dir, string n)
    {
        var f = Safe(dir, Leaf(n)); for (int i = 1; Path.Exists(f); i++) f = Safe(dir, $"{Path.GetFileNameWithoutExtension(n)} ({i}){Path.GetExtension(n)}"); return f;
    }
    public static string Rel(string root, string f) => Path.GetRelativePath(root, f).Replace('\\', '/');
    public static string Pin() => RandomNumberGenerator.GetInt32(10000000, 100000000).ToString();
    public static byte[] Key(string password, string salt) => SCrypt.Generate(Encoding.UTF8.GetBytes(password), Encoding.UTF8.GetBytes(salt), 32768, 8, 2, 32);
    public static J Password(string password)
    {
        Require(password.Length is >= 10 and <= 128, "密码长度须为 10 到 128 位");
        var salt = Convert.ToHexStringLower(RandomNumberGenerator.GetBytes(16)); return new() { ["salt"] = salt, ["digest"] = Convert.ToHexStringLower(Key(password, salt)) };
    }
    public static bool Match(J u, string pwd) => u["password"] is J p && CryptographicOperations.FixedTimeEquals(Key(pwd, p.S("salt")), Convert.FromHexString(p.S("digest")));
    public static IEnumerable<string> Walk(string root,bool recursive = true)
    {
        foreach (var f in Directory.EnumerateFileSystemEntries(root))
        {
            if (File.GetAttributes(f).HasFlag(FileAttributes.ReparsePoint)) continue;
            yield return f; if (recursive && Directory.Exists(f)) foreach (var sub in Walk(f)) yield return sub;
        }
    }
    public static string Size(long n) => n < 1024 ? n + " B" : n < 1048576 ? $"{n / 1024d:N1} KB" : n < 1073741824 ? $"{n / 1048576d:N1} MB" : $"{n / 1073741824d:N2} GB";
}
sealed class Store : IDisposable
{
    public readonly string Home;
    readonly SqliteConnection db;
    public readonly System.Threading.SemaphoreSlim Gate = new(1);
    public Store(string root)
    {
        Home = Directory.CreateDirectory(root).FullName;
        db = new(new SqliteConnectionStringBuilder { DataSource = Path.Combine(Home, "drive.db"), Pooling = false }.ToString()); db.Open();
        using var cmd = db.CreateCommand(); cmd.CommandText = "CREATE TABLE IF NOT EXISTS records(scope TEXT,id TEXT,value TEXT,PRIMARY KEY(scope,id))"; cmd.ExecuteNonQuery();
    }
    public void Dispose() => db.Dispose();
    List<J> Query(string sql, string scope, string id = "", string value = "")
    {
        lock (db)
        {
            using var cmd = db.CreateCommand(); cmd.CommandText = sql;
            cmd.Parameters.AddWithValue("$s", scope); cmd.Parameters.AddWithValue("$i", id); cmd.Parameters.AddWithValue("$v", value);
            using var r = cmd.ExecuteReader(); List<J> items = []; while (r.Read()) items.Add(JsonNode.Parse(r.GetString(0))!.AsObject()); return items;
        }
    }
    public J? Get(string s, string i) => Query("SELECT value FROM records WHERE scope=$s AND id=$i", s, i).FirstOrDefault();
    public List<J> All(string s) => Query("SELECT value FROM records WHERE scope=$s ORDER BY rowid DESC", s);
    readonly System.Collections.Concurrent.ConcurrentDictionary<string,long> revisions = new();
    public long Revision(string user) => revisions.GetValueOrDefault(user);
    void Changed(string scope)
    {
        if(scope.StartsWith("meta:") || scope.StartsWith("trash:"))
            revisions.AddOrUpdate(scope[(scope.IndexOf(':')+1)..],1,(_,n)=>n+1);
    }
    public void Put(string s,string i,J v)
    {
        Query("INSERT OR REPLACE INTO records VALUES($s,$i,$v)",s,i,v.ToJsonString());
        Changed(s);
    }
    public void Del(string s,string i)
    {
        Query("DELETE FROM records WHERE scope=$s AND id=$i",s,i);
        Changed(s);
    }
    public J Config => Get("config", "options") ?? new J { ["hour"] = 2 };
    public void Log(J u, string action, string detail = "", long? bytes = null)
    {
        var id = Id(); J row = new() { ["id"] = id, ["time"] = Now, ["user"] = u.S("name"), ["event"] = action, ["detail"] = detail, ["path"] = detail, ["bytes"] = bytes, ["state"] = "完成" };
        Put("logs", id, row); if (bytes != null) Put("history:" + u.S("id"), id, row);
    }
    public string Root(J u)
    {
        var root = u.S("volume"); if (root != "") { Require(File.ReadAllText(Path.Combine(root, ".drive-id")) == u.S("id"), "存储磁盘未就绪"); return root; }
        return u.S("id") == "owner" ? Home : Safe(Home, "users/" + u.S("id"));
    }
    public string Folder(J u, string dir = "files") => Directory.CreateDirectory(Safe(Root(u), dir)).FullName;
    public void Space(J u, long size)
    {
        Require(size >= 0 && new DriveInfo(Root(u)).AvailableFreeSpace > size + 104857600d, "磁盘空间不足");
        if (u.N("quota") > 0) Require(new[] { "files", "trash", "versions", "vault", "uploads" }.Sum(d => Walk(Folder(u, d)).Where(File.Exists).Sum(f => new FileInfo(f).Length)) + size <= u.N("quota"), "超出配额");
    }
    public J Create(string name, string password, bool admin = false)
    {
        Require(name.Trim().Length is > 0 and <= 40 && !All("users").Any(x => x.S("name").Equals(name, StringComparison.OrdinalIgnoreCase)), "账号为空或已存在");
        var id = Get("users", "owner") == null ? "owner" : Id();
        J u = new() { ["id"] = id, ["name"] = name, ["role"] = admin || id == "owner" ? "admin" : "user", ["code"] = Pin(), ["write"] = true, ["password"] = Password(password) };
        Put("users", id, u); Log(u, "创建账号"); return u;
    }
    public void Revoke(J u)
    {
        foreach (var d in All("devices").Where(d => d.S("user") == u.S("id"))) Del("devices", d.S("id"));
        u["code"] = Pin(); Put("users", u.S("id"), u);
    }
    public IEnumerable<J> List(J u,string? directory = null)
    {
        // Read metadata in one query rather than opening a SQL reader per file.
        var metadata = new Dictionary<string,J>(StringComparer.Ordinal);
        lock (db)
        {
            using var cmd = db.CreateCommand();
            cmd.CommandText = "SELECT id,value FROM records WHERE scope=$s AND id NOT LIKE ':%'";
            cmd.Parameters.AddWithValue("$s","meta:"+u.S("id"));
            using var reader = cmd.ExecuteReader();
            while (reader.Read()) metadata.Add(reader.GetString(0),JsonNode.Parse(reader.GetString(1))!.AsObject());
        }
        var root = Folder(u); foreach (var f in Walk(directory==null ? root : Safe(root,directory),directory==null))
        {
            var info = new FileInfo(f); var p = Rel(root, f); var m = metadata.GetValueOrDefault(p) ?? new J();
            yield return new J { ["path"] = p, ["name"] = info.Name, ["dir"] = Directory.Exists(f), ["size"] = info.Exists ? info.Length : 0, ["time"] = new DateTimeOffset(info.LastWriteTimeUtc).ToUnixTimeMilliseconds(), ["star"] = m.B("star"), ["recent"] = m.N("recent"), ["taken"] = m.N("taken"), ["live"] = m.S("live") };
        }
    }
    public void Action(J u, string op, string p, string name = "", string target = "")
    {
        var root = Folder(u); var trash = "trash:" + u.S("id"); var meta = "meta:" + u.S("id");
        Require(u.B("write") || op is "recent" or "star", "账号只读");
        var dest = Safe(root, target);
        void Remap(string from, string? to, bool copy = false)
        {
            foreach (var item in All(meta).Where(x => x.S("path") == from || x.S("path").StartsWith(from + "/", StringComparison.Ordinal)))
            {
                var old = item.S("path");
                if (to != null) { var next = to + old[from.Length..]; item["path"] = next; Put(meta, next, item); }
                if (!copy) Del(meta, old);
            }
            if (copy) return;
            var scope = "versions:" + u.S("id");
            foreach (var item in All(scope).Where(x => x.S("path") == from || x.S("path").StartsWith(from + "/", StringComparison.Ordinal)))
            {
                if (to != null) { item["path"] = to + item.S("path")[from.Length..]; Put(scope, item.S("id"), item); }
                else { File.Delete(Safe(Folder(u, "versions"), Leaf(item.S("id")))); Del(scope, item.S("id")); }
            }
        }
        if (op == "mkdir") { var path = Safe(dest, Leaf(name)); Require(!Path.Exists(path), "同名目录已存在"); Directory.CreateDirectory(path); }
        else if (op is "restore" or "purge")
        {
            var t = Get(trash, p) ?? throw new Exception("记录不存在"); var src = Safe(Folder(u, "trash"), Leaf(p));
            if (op == "restore") { var old = Safe(root, t.S("path")); var parent = Directory.CreateDirectory(Path.GetDirectoryName(old)!).FullName; var restored = Unique(parent, t.S("name")); Move(src, restored); Remap(":" + p, Rel(root, restored)); }
            else { if (Directory.Exists(src)) Directory.Delete(src, true); else File.Delete(src); Remap(":" + p, null); }
            Del(trash, p);
        }
        else
        {
            Require(p != ""); var src = Safe(root, p); Require(Path.Exists(src), "文件不存在");
            if (op is "star" or "recent") { var m = Get(meta, p) ?? new J(); m["path"] = p; if (op == "star") m["star"] = !m.B("star"); else m["recent"] = Now; Put(meta, p, m); return; }
            if (op == "trash")
            {
                var id = Id(); var info = new FileInfo(src); J t = new() { ["id"] = id, ["name"] = info.Name, ["path"] = p, ["dir"] = Directory.Exists(src), ["size"] = info.Exists ? info.Length : 0, ["time"] = Now };
                Move(src, Safe(Folder(u, "trash"), id)); Put(trash, id, t); Remap(p, ":" + id);
            }
            else
            {
                Require(op is "rename" or "move" or "copy");
                var to = op == "rename" ? Safe(Path.GetDirectoryName(src)!, Leaf(name)) : Unique(dest, Path.GetFileName(src));
                Require(!to.StartsWith(src + "\\", StringComparison.OrdinalIgnoreCase));
                if (op == "copy") { if (File.Exists(src)) { Space(u, new FileInfo(src).Length); File.Copy(src, to); } else { var tree = Walk(src).ToList(); Space(u, tree.Where(File.Exists).Sum(x => new FileInfo(x).Length)); Directory.CreateDirectory(to); foreach (var item in tree) { var output = Safe(to, Rel(src, item)); if (Directory.Exists(item)) Directory.CreateDirectory(output); else File.Copy(item, output); } } }
                else Move(src, to);
                Remap(p, Rel(root, to), op == "copy");
            }
        }
        Log(u, op, p == "" ? name : p);
    }
    static void Move(string a, string b) { if (Directory.Exists(a)) Directory.Move(a, b); else File.Move(a, b); }
    public void Backup()
    {
        var cfg = Config; var dest = cfg.S("backupDir"); Require(Path.IsPathFullyQualified(dest) && Directory.Exists(dest), "请先设置已有备份目录");
        var roots = All("users").Where(a => a.S("volume") != "").Select(Root).Append(Home).Distinct().ToList();
        foreach (var root in roots) Require(!(Path.GetFullPath(dest) + "\\").StartsWith(root.TrimEnd('\\') + "\\", StringComparison.OrdinalIgnoreCase), "备份目录不能位于存储区");
        var tmp = Directory.CreateDirectory(Path.Combine(dest, "partial-" + Id())).FullName;
        foreach (var root in roots)
        {
            var output = root == Home ? tmp : Path.Combine(tmp, "volumes", File.ReadAllText(Path.Combine(root, ".drive-id")));
            foreach (var f in Walk(root).Where(File.Exists))
            {
                var rel = Rel(root, f); if (root == Home && (rel.StartsWith("drive.db") || rel == ".desktop.json")) continue;
                var copy = Path.Combine(output, rel); Directory.CreateDirectory(Path.GetDirectoryName(copy)!); File.Copy(f, copy); Require(Digest(f) == Digest(copy), "备份校验失败");
            }
        }
        lock (db) { using var dst = new SqliteConnection(new SqliteConnectionStringBuilder { DataSource = Path.Combine(tmp, "drive.db"), Pooling = false }.ToString()); dst.Open(); db.BackupDatabase(dst); }
        Directory.Move(tmp, Path.Combine(dest, "轻盘-" + DateTime.Now.ToString("yyyyMMdd-HHmmss"))); cfg["lastBackup"] = DateTime.Now.ToString("yyyy-MM-dd"); Put("config", "options", cfg);
    }
}
