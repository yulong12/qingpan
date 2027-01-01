using Microsoft.Data.Sqlite;
namespace Qing;

static class Migration
{
    public static void Import(string source, string destination)
    {
        source = Path.GetFullPath(source);
        Require(!Directory.Exists(destination) && !destination.StartsWith(source + "\\", StringComparison.OrdinalIgnoreCase), "目标数据目录必须尚未创建，不能覆盖已有数据");
        string temp = destination + "-import-" + Id();
        using (var src = new SqliteConnection(new SqliteConnectionStringBuilder { DataSource = Path.Combine(source, "drive.db"), Mode = SqliteOpenMode.ReadOnly, Pooling = false }.ToString()))
        {
            src.Open(); Directory.CreateDirectory(temp);
            using var dst = new SqliteConnection(new SqliteConnectionStringBuilder { DataSource = Path.Combine(temp, "drive.db"), Pooling = false }.ToString());
            dst.Open(); src.BackupDatabase(dst);
            using var cmd = dst.CreateCommand(); cmd.CommandText = "PRAGMA integrity_check"; Require((string?)cmd.ExecuteScalar() == "ok", "数据库校验失败");
        }
        using (var copy = new Store(temp))
        {
            Require(copy.Get("users", "owner") != null, "找不到原管理员");
            foreach (var d in copy.All("devices").Where(d => d.B("desktop"))) copy.Del("devices", d.S("id"));
            foreach (var u in copy.All("users"))
            {
                var id = Leaf(u.S("id")); string root = u.S("volume") == "" ? (id == "owner" ? source : Safe(source, "users/" + id)) : copy.Root(u);
                u.Remove("volume"); copy.Put("users", id, u);
                foreach (var name in new[] { "files", "uploads", "trash", "versions", "vault" })
                {
                    var folder = Safe(root, name); if (!Directory.Exists(folder)) continue; var target = copy.Folder(u, name);
                    foreach (var path in Walk(folder))
                    {
                        var to = Safe(target, Rel(folder, path));
                        if (Directory.Exists(path)) Directory.CreateDirectory(to);
                        else { File.Copy(path, to); Require(Digest(path) == Digest(to), "文件校验失败"); }
                    }
                }
            }
            var cfg = copy.Config; cfg["backupDir"] = ""; copy.Put("config", "options", cfg);
        }
        Directory.Move(temp, destination);
    }
}
