using System.IO.Compression;
namespace Qing;

static class Extras
{
    public static string Share(this Store db, J u, string path, long hours, string pin = "", long maximum = 0)
    {
        Require(u.B("write") && hours >= 1 && hours <= 168);
        var code = Convert.ToHexStringLower(RandomNumberGenerator.GetBytes(24)); var id = Hash(Encoding.UTF8.GetBytes(code));
        Require(maximum is >= 0 and <= 10000 && (pin == "" || System.Text.RegularExpressions.Regex.IsMatch(pin, @"\A[0-9]{6}\z")), "请输入六位数字提取码或留空");
        db.Put("shares", id, new J { ["password"] = pin=="" ? null : Password("share:"+pin), ["maximum"]=maximum, ["downloads"]=0, ["id"] = id, ["user"] = u.S("id"), ["p"] = path, ["hash"] = Digest(Safe(db.Folder(u), path)), ["expires"] = Now + hours * 3600000 });
        db.Log(u, "生成限时分享", path); return "/shared/" + code;
    }
    public static string Shared(this Store db, string code, string pin = "")
    {
        var v = db.Get("shares", Hash(Encoding.UTF8.GetBytes(code))) ?? throw new Exception();
        var u = db.Get("users", v.S("user")) ?? throw new Exception(); Require(!u.B("disabled") && u.B("write") && v.N("expires") > Now, "链接已失效");
        Require(v.N("maximum")==0 || v.N("downloads")<v.N("maximum"),"下载次数已用完");
        if(v["password"] != null)
        {
            Require(v.N("blocked")<=Now,"请稍后重试");
            if(pin.Length!=6 || !Match(v,"share:"+pin))
            {
                v["attempts"]=v.N("attempts")+1;
                if(v.N("attempts")>=5){v["blocked"]=Now+60000;v["attempts"]=0;}
                db.Put("shares",v.S("id"),v);
                throw new Exception("提取码错误");
            }
            v["attempts"]=0;
        }
        var f = Safe(db.Folder(u), v.S("p")); Require(v.S("hash") == Digest(f), "内容已变化");
        v["downloads"]=v.N("downloads")+1;
        db.Put("shares",v.S("id"),v);
        db.Log(u, "分享下载", v.S("p")); return f;
    }
    public static void Version(this Store db, J u, string path, string op, string id = "", byte[]? replacement = null)
    {
        Require(u.B("write")); var scope = "versions:" + u.S("id"); var root = db.Folder(u, "versions"); var file = Safe(db.Folder(u), path);
        var size = new FileInfo(file).Length; var key = Id(); var old = Safe(root, key); string? temp = null;
        try
        {
            if (op is "restore" or "delete")
            {
                var item = db.Get(scope, id) ?? throw new Exception(); Require(item.S("path") == path);
                var backup = Safe(root, Leaf(id)); if (op == "delete") { File.Delete(backup); db.Del(scope, id); return; }
                Require(item.S("hash") == Digest(backup), "版本校验失败"); db.Space(u, new FileInfo(backup).Length); temp = Safe(db.Folder(u, "uploads"), key); File.Copy(backup, temp);
            }
            else if (op == "replace" && replacement != null) { db.Space(u, replacement.Length); temp = Safe(db.Folder(u, "uploads"), key); File.WriteAllBytes(temp, replacement); }
            else { Require(op == "save"); db.Space(u, size); }
            File.Copy(file, old); db.Put(scope, key, new J { ["path"] = path, ["id"] = key, ["size"] = size, ["time"] = Now, ["hash"] = Digest(old) });
            if (temp != null) File.Move(temp, file, true); db.Log(u, "版本 " + op, path);
        }
        finally { if (temp != null) File.Delete(temp); }
    }
    public static byte[] Unlock(this Store db, J u, string password, bool init)
    {
        var uid = u.S("id"); var v = db.Get("vault-keys", uid); Require(password.Length is >= 10 and <= 128, "保险箱密码须为 10 到 128 位");
        var salt = v?.S("salt") ?? Convert.ToHexStringLower(RandomNumberGenerator.GetBytes(16)); var key = Key(password, salt);
        if (v == null) { Require(init && u.B("write"), "请先创建保险箱"); db.Put("vault-keys", uid, new J { ["salt"] = salt, ["proof"] = Hash(key) }); }
        else Require(CryptographicOperations.FixedTimeEquals(SHA256.HashData(key), Convert.FromHexString(v.S("proof"))), "保险箱密码错误");
        return key;
    }
    public static string Seal(this Store db, J u, byte[] key, string name, byte[] bytes)
    {
        Require(u.B("write")); Leaf(name); db.Space(u, bytes.Length); var id = Id(); var iv = RandomNumberGenerator.GetBytes(12); byte[] tag = new byte[16], cipher = new byte[bytes.Length];
        using var aes = new AesGcm(key, 16); aes.Encrypt(iv, bytes, cipher, tag, Encoding.UTF8.GetBytes(id)); File.WriteAllBytes(Safe(db.Folder(u, "vault"), id), cipher);
        db.Put("vault:" + u.S("id"), id, new J { ["id"] = id, ["name"] = name, ["iv"] = Convert.ToHexString(iv), ["tag"] = Convert.ToHexString(tag), ["size"] = bytes.Length, ["time"] = Now }); db.Log(u, "加密保存"); return id;
    }
    public static byte[] ReadVault(this Store db, J u, byte[] key, string id, bool remove = false)
    {
        var scope = "vault:" + u.S("id"); var v = db.Get(scope, id) ?? throw new Exception(); var f = Safe(db.Folder(u, "vault"), Leaf(id));
        if (remove) { Require(u.B("write")); File.Delete(f); db.Del(scope, id); return []; }
        var bytes = SmallFile(f); var plain = new byte[bytes.Length]; using var aes = new AesGcm(key, 16);
        aes.Decrypt(Convert.FromHexString(v.S("iv")), bytes, Convert.FromHexString(v.S("tag")), plain, Encoding.UTF8.GetBytes(id)); return plain;
    }
    public static byte[] SmallFile(string f) { Require(new FileInfo(f).Length <= 134217728, "此操作单文件上限为 128 MB"); return File.ReadAllBytes(f); }
    public static void Migrate(this Store db, J u, string parent)
    {
        Require(Directory.Exists(parent) && Path.IsPathFullyQualified(parent), "请选择已有目录");
        var old = db.Root(u); var target = Path.Combine(parent, "QingPan-" + Id());
        foreach (var path in db.All("users").Select(db.Root).Append(db.Home)) Require(!target.StartsWith(path.TrimEnd('\\') + "\\", StringComparison.OrdinalIgnoreCase), "请选用存储区以外的目录");
        Directory.CreateDirectory(target);
        foreach (var dir in new[] { "files", "versions", "trash", "uploads", "vault" })
        {
            var src = Safe(old, dir); if (!Directory.Exists(src)) continue; var dst = Directory.CreateDirectory(Safe(target, dir)).FullName;
            foreach (var f in Walk(src)) { var to = Safe(dst, Rel(src, f)); if (Directory.Exists(f)) Directory.CreateDirectory(to); else { File.Copy(f, to); Require(Digest(f) == Digest(to), "复制校验失败"); } }
        }
        File.WriteAllText(Path.Combine(target, ".drive-id"), u.S("id")); u["volume"] = target; db.Put("users", u.S("id"), u); db.Log(u, "迁移存储", target);
    }
    public static FileStream Zip(string root, IEnumerable<string> paths)
    {
        var stream = new FileStream(Path.Combine(Path.GetTempPath(), Id()), FileMode.CreateNew, FileAccess.ReadWrite, FileShare.None, 65536, FileOptions.DeleteOnClose);
        try
        {
            using (var zip = new ZipArchive(stream, ZipArchiveMode.Create, true))
            {
                foreach (var p in paths.Distinct())
                {
                    var src = Safe(root, p); Require(p != "");
                    foreach (var f in Directory.Exists(src) ? Walk(src).Prepend(src) : new[] { src })
                    {
                        if (Directory.Exists(f)) zip.CreateEntry(Rel(root, f) + "/"); else zip.CreateEntryFromFile(f, Rel(root, f), CompressionLevel.Fastest);
                    }
                }
            }
            stream.Position = 0; return stream;
        }
        catch { stream.Dispose(); throw; }
    }
}
