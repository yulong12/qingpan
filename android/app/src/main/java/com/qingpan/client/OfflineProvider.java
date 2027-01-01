package com.qingpan.client;

import android.content.Context;
import android.database.Cursor;
import android.database.MatrixCursor;
import android.os.CancellationSignal;
import android.os.ParcelFileDescriptor;
import android.provider.DocumentsContract;
import android.provider.DocumentsContract.Document;
import android.provider.DocumentsContract.Root;
import android.provider.DocumentsProvider;
import java.io.File;
import java.io.FileNotFoundException;
import java.net.URLConnection;

/** User-enabled, read-only view. A document ID never becomes a path. */
public final class OfflineProvider extends DocumentsProvider {
    private static final String[] ROOTS={Root.COLUMN_ROOT_ID,Root.COLUMN_DOCUMENT_ID,Root.COLUMN_TITLE,Root.COLUMN_FLAGS,Root.COLUMN_ICON};
    private static final String[] DOCS={Document.COLUMN_DOCUMENT_ID,Document.COLUMN_DISPLAY_NAME,Document.COLUMN_MIME_TYPE,
        Document.COLUMN_SIZE,Document.COLUMN_LAST_MODIFIED,Document.COLUMN_FLAGS};

    public boolean onCreate(){return true;}
    static void changed(Context c){
        c.getContentResolver().notifyChange(DocumentsContract.buildRootsUri(c.getPackageName()+".offline"),null);
    }
    private String account()throws FileNotFoundException{
        try{
            String owner=Drive.current(getContext()).scope();
            var prefs=Transfers.prefs(getContext(),owner);
            if(prefs.getBoolean("publishOffline",false)&&!prefs.getBoolean("lock",false))return owner;
        }catch(Exception ignored){}
        throw new FileNotFoundException("离线共享未开启");
    }
    public Cursor queryRoots(String[] projection){
        var cursor=new MatrixCursor(projection==null?ROOTS:projection);
        try{
            String owner=account();
            cursor.newRow().add(Root.COLUMN_ROOT_ID,owner).add(Root.COLUMN_DOCUMENT_ID,owner)
                .add(Root.COLUMN_TITLE,"轻盘离线").add(Root.COLUMN_FLAGS,Root.FLAG_LOCAL_ONLY)
                .add(Root.COLUMN_ICON,getContext().getApplicationInfo().icon);
        }catch(FileNotFoundException ignored){}
        return cursor;
    }
    private File[] files(String owner){
        File folder=new File(getContext().getFilesDir(),"offline-"+owner);
        File[] found=folder.listFiles(f->f.isFile()&&!java.nio.file.Files.isSymbolicLink(f.toPath())&&f.getName().matches("[A-Za-z0-9_-]{8}-.+"));
        return found==null?new File[0]:found;
    }
    private String id(String owner,File f)throws FileNotFoundException{
        try{return Drive.hash(owner+"/"+f.getName());}catch(Exception e){throw new FileNotFoundException();}
    }
    private File find(String owner,String key)throws FileNotFoundException{
        for(File f:files(owner))if(id(owner,f).equals(key))return f;
        throw new FileNotFoundException();
    }
    private void add(MatrixCursor cursor,String owner,File f)throws FileNotFoundException{
        String type=f==null?Document.MIME_TYPE_DIR:URLConnection.guessContentTypeFromName(f.getName());
        cursor.newRow().add(Document.COLUMN_DOCUMENT_ID,f==null?owner:id(owner,f))
            .add(Document.COLUMN_DISPLAY_NAME,f==null?"轻盘离线":f.getName().substring(9))
            .add(Document.COLUMN_MIME_TYPE,type==null?"application/octet-stream":type)
            .add(Document.COLUMN_FLAGS,0).add(Document.COLUMN_SIZE,f==null?null:f.length())
            .add(Document.COLUMN_LAST_MODIFIED,f==null?null:f.lastModified());
    }
    public Cursor queryDocument(String key,String[] projection)throws FileNotFoundException{
        String owner=account();
        var result=new MatrixCursor(projection==null?DOCS:projection);
        add(result,owner,owner.equals(key)?null:find(owner,key));
        return result;
    }
    public Cursor queryChildDocuments(String parent,String[] projection,String order)throws FileNotFoundException{
        String owner=account();
        if(!owner.equals(parent))throw new FileNotFoundException();
        var result=new MatrixCursor(projection==null?DOCS:projection);
        for(File f:files(owner))add(result,owner,f);
        return result;
    }
    public ParcelFileDescriptor openDocument(String key,String mode,CancellationSignal signal)throws FileNotFoundException{
        if(!"r".equals(mode))throw new FileNotFoundException();
        return ParcelFileDescriptor.open(find(account(),key),ParcelFileDescriptor.MODE_READ_ONLY);
    }
}
