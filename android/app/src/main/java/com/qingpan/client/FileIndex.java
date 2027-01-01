package com.qingpan.client;

import android.content.Context;
import android.database.sqlite.SQLiteDatabase;
import android.database.sqlite.SQLiteOpenHelper;
import java.io.IOException;
import java.net.URLEncoder;
import java.util.HashSet;
import org.json.JSONArray;
import org.json.JSONObject;

/** Local metadata only. Each pairing owns a separate database. */
final class FileIndex extends SQLiteOpenHelper {
    static String filename(String owner){return "library-"+owner+".db";}
    FileIndex(Context context,String owner){super(context,filename(owner),null,1);}
    public void onCreate(SQLiteDatabase db){
        db.execSQL("CREATE TABLE items(trash INTEGER NOT NULL, key TEXT NOT NULL, data TEXT NOT NULL, PRIMARY KEY(trash,key))");
        db.execSQL("CREATE TABLE state(id INTEGER PRIMARY KEY,revision TEXT NOT NULL)");
    }
    public void onUpgrade(SQLiteDatabase db,int oldVersion,int newVersion){
        db.execSQL("DROP TABLE IF EXISTS items");
        db.execSQL("DROP TABLE IF EXISTS state");onCreate(db);
    }
    private void apply(SQLiteDatabase db,JSONObject page,boolean trash)throws Exception{
        int kind=trash?1:0;
        JSONArray deleted=page.getJSONArray(trash?"removedTrash":"removed");
        for(int i=0;i<deleted.length();i++)
            db.execSQL("DELETE FROM items WHERE trash=? AND key=?",new Object[]{kind,deleted.getString(i)});
        JSONArray changed=page.getJSONArray(trash?"trash":"entries");
        try(var insert=db.compileStatement("INSERT OR REPLACE INTO items VALUES(?,?,?)")){
            insert.bindLong(1,kind);
            for(int i=0;i<changed.length();i++){
                JSONObject item=changed.getJSONObject(i);
                insert.bindString(2,item.getString(trash?"id":"path"));
                insert.bindString(3,item.toString());
                insert.executeInsert();
            }
        }
    }
    private static String escape(String value)throws Exception{return URLEncoder.encode(value,"UTF-8");}
    JSONObject refresh(Drive drive)throws Exception{
        SQLiteDatabase db=getWritableDatabase();
        String prior="";
        try(var row=db.rawQuery("SELECT revision FROM state WHERE id=1",null)){
            if(row.moveToFirst())prior=row.getString(0);
        }
        for(int attempt=0;attempt<2;attempt++){
            JSONObject page=drive.request("GET","files?deep=1&sync=1&limit=256&since="+escape(prior),null,null);
            if(!page.has("revision")){
                // Legacy endpoint. Do not overwrite the local revision with an unversioned response.
                page.getJSONArray("entries");page.getJSONArray("trash");return page;
            }
            String revision=page.getString("revision");
            boolean reset=page.getBoolean("reset");
            if(revision.isEmpty()||(!reset&&prior.isEmpty()))throw new IOException("无效的文件索引版本");
            HashSet<String> cursors=new HashSet<>();
            db.beginTransaction();
            try{
                if(reset)db.execSQL("DELETE FROM items");
                while(true){
                    if(!revision.equals(page.getString("revision"))||reset!=page.getBoolean("reset"))
                        throw new IOException("文件列表版本不一致");
                    apply(db,page,false);apply(db,page,true);
                    String cursor=page.getString("next");
                    if(cursor.isEmpty())break;
                    if(!cursors.add(cursor))throw new IOException("分页游标重复");
                    if(Thread.currentThread().isInterrupted())throw new java.io.InterruptedIOException();
                    page=drive.request("GET","files?sync=1&cursor="+escape(cursor),null,null);
                    if(page.optBoolean("restart"))break;
                }
                if(page.optBoolean("restart"))continue;
                db.execSQL("INSERT OR REPLACE INTO state VALUES(1,?)",new Object[]{revision});
                JSONArray entries=new JSONArray(),trash=new JSONArray();
                try(var rows=db.rawQuery("SELECT trash,data FROM items ORDER BY rowid",null)){
                    while(rows.moveToNext())(rows.getInt(0)==1?trash:entries).put(new JSONObject(rows.getString(1)));
                }
                page.put("entries",entries).put("trash",trash);
                db.setTransactionSuccessful();
                return page;
            }finally{db.endTransaction();}
        }
        throw new IOException("列表已过期，请重新刷新");
    }
}
