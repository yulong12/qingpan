using Microsoft.AspNetCore.Http;
namespace Qing;

// All calls run under Store.Gate. A continuation owns an immutable set of changes,
// so another device can refresh or rename files between pages without shifting offsets.
sealed class CatalogPages
{
    readonly record struct Key(bool Trash, string Id);
    sealed record Snapshot(string Revision, Dictionary<Key, J> Rows);
    sealed record Batch(string User, string Device, string Revision, bool Reset,
        (Key Key, J? Value)[] Changes, int Limit, long Expires);
    readonly Dictionary<string,Snapshot> latest = [];
    readonly Dictionary<string,Batch> pending = [];
    const int MaxAccounts = 8, MaxBatches = 16;

    public IResult Read(Store db, J user, string device, HttpRequest request)
    {
        var uid = user.S("id");
        var query = request.Query;
        int limit = 256;
        if (query.ContainsKey("limit"))
            Require(int.TryParse(query["limit"],out limit) && limit is >= 1 and <= 512, "分页大小应为 1 到 512");
        foreach (var key in pending.Where(p => p.Value.Expires <= Now).Select(p => p.Key).ToArray()) pending.Remove(key);
        string cursor = query["cursor"].ToString();
        Batch batch;
        int start = 0;
        string ticket;
        if (cursor.Length != 0)
        {
            var parts = cursor.Split('.');
            if (parts.Length != 2 || !int.TryParse(parts[1],out start) ||
                !pending.TryGetValue(parts[0],out var found) || found.User != uid || found.Device != device ||
                start <= 0 || start >= found.Changes.Length || start % found.Limit != 0)
                return Results.Json(new { restart = true });
            ticket = parts[0]; batch = found;
        }
        else
        {
            string? directory = query.ContainsKey("dir") ? query["dir"].ToString() : null;
            var scope = directory == null ? uid : uid + ":" + directory;
            var rows = new Dictionary<Key,J>();
            foreach (var item in db.List(user,directory)) rows.Add(new(false,item.S("path")),item);
            if(directory==null) foreach (var item in db.All("trash:"+uid)) rows.Add(new(true,item.S("id")),item);
            latest.TryGetValue(scope,out var old);
            bool reset = old == null || old.Revision != query["since"].ToString();
            var changes = new List<(Key,J?)>();
            foreach (var (key,value) in rows)
            {
                if (!reset && old!.Rows.TryGetValue(key,out var prior) && JsonNode.DeepEquals(value,prior)) continue;
                changes.Add((key,value));
            }
            if (!reset)
                foreach (var key in old!.Rows.Keys)
                    if (!rows.ContainsKey(key)) changes.Add((key,null));
            var revision = changes.Count == 0 && !reset ? old!.Revision : Id();
            // A second client's initial sync must not invalidate an unchanged revision.
            if (reset && old != null && old.Rows.Count == rows.Count &&
                rows.All(p => old.Rows.TryGetValue(p.Key,out var previous) && JsonNode.DeepEquals(p.Value,previous)))
                revision = old.Revision;
            if (old == null && latest.Count >= MaxAccounts) latest.Remove(latest.Keys.First());
            latest[scope] = new(revision,rows);
            batch = new(uid,device,revision,reset,changes.ToArray(),limit,Now+300000);
            ticket = Id();
            if (changes.Count > limit)
            {
                if (pending.Count >= MaxBatches) pending.Remove(pending.MinBy(p=>p.Value.Expires).Key);
                pending[ticket] = batch;
            }
        }
        List<J> entries = [], trash = [];
        List<string> removed = [], removedTrash = [];
        int end = Math.Min(start+batch.Limit,batch.Changes.Length);
        for (int i=start;i<end;i++)
        {
            var (key,value) = batch.Changes[i];
            if (value == null) (key.Trash ? removedTrash : removed).Add(key.Id);
            else (key.Trash ? trash : entries).Add(value);
        }
        string next = end < batch.Changes.Length ? ticket+"."+end : "";
        if (next == "") pending.Remove(ticket);
        return Results.Json(new { entries,trash,removed,removedTrash,next,revision=batch.Revision,
            reset=batch.Reset,uid,user=user.S("name"),write=user.B("write"),quota=user.N("quota"),
            free=new DriveInfo(db.Folder(user)).AvailableFreeSpace,secure=request.IsHttps });
    }
}
