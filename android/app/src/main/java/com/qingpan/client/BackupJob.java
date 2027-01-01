package com.qingpan.client;

import android.app.job.*;
import android.content.*;
import android.net.*;
import android.provider.DocumentsContract;
import android.provider.DocumentsContract.Document;
import java.util.concurrent.*;
import java.io.*;
import org.json.*;

public final class BackupJob extends JobService {
    private Thread worker;
    static void schedule(Context c,boolean charging){
        JobScheduler scheduler=c.getSystemService(JobScheduler.class);
        var builder=new JobInfo.Builder(8789,new ComponentName(c,BackupJob.class))
            .setRequiredNetworkType(JobInfo.NETWORK_TYPE_UNMETERED).setRequiresCharging(charging)
            .setPersisted(true).setPeriodic(3600000);
        scheduler.schedule(builder.build());
    }
    public boolean onStartJob(JobParameters params){
        worker=new Thread(()->{
            boolean retry=false;
            try{scan(this,Drive.current(this));}catch(Exception ex){retry=true;}
            if(!Thread.currentThread().isInterrupted())jobFinished(params,retry);
        });worker.start();return true;
    }
    public boolean onStopJob(JobParameters p){if(worker!=null)worker.interrupt();return true;}
    static synchronized void scan(Context c,Drive drive)throws Exception{
        var prefs=Transfers.prefs(c,drive.scope());
        String uri=prefs.getString("tree","");
        if(uri.isEmpty())return;
        var network=c.getSystemService(ConnectivityManager.class);
        var cap=network.getNetworkCapabilities(network.getActiveNetwork());
        if(cap==null||!cap.hasTransport(NetworkCapabilities.TRANSPORT_WIFI))throw new IOException("等待 Wi-Fi");
        if(prefs.getBoolean("charging",false)&&!c.getSystemService(android.os.BatteryManager.class).isCharging())throw new IOException("等待充电");
        drive.limit=prefs.getInt("limit",0);
        drive.checkpoint=()->{
            if(Thread.currentThread().isInterrupted()||!uri.equals(prefs.getString("tree","")))throw new CancellationException();
        };
        Uri tree=Uri.parse(uri);
        walk(c,drive,tree,DocumentsContract.getTreeDocumentId(tree),"相册备份/Android",0,prefs);
        prefs.edit().putLong("lastScan",System.currentTimeMillis()).apply();
    }
    static void walk(Context c,Drive drive,Uri tree,String parent,String dir,int depth,SharedPreferences prefs)throws Exception{
        if(depth>8)return;
        Uri children=DocumentsContract.buildChildDocumentsUriUsingTree(tree,parent);
        String[] cols={Document.COLUMN_DOCUMENT_ID,Document.COLUMN_DISPLAY_NAME,Document.COLUMN_MIME_TYPE,Document.COLUMN_LAST_MODIFIED,Document.COLUMN_SIZE};
        try(var cursor=c.getContentResolver().query(children,cols,null,null,null)){
            if(cursor==null)throw new IOException("无法读取备份目录");
            while(cursor.moveToNext()){
                drive.checkpoint.run();
                String id=cursor.getString(0),name=cursor.getString(1);
                if(Document.MIME_TYPE_DIR.equals(cursor.getString(2))){walk(c,drive,tree,id,dir+"/"+name,depth+1,prefs);continue;}
                Uri item=DocumentsContract.buildDocumentUriUsingTree(tree,id);
                String key="receipt-"+Drive.hash(item.toString()+dir+name);
                String stamp=cursor.getLong(3)+":"+cursor.getLong(4);
                if(cursor.getLong(3)>0&&stamp.equals(prefs.getString(key,null)))continue;
                drive.upload(c,item,name,dir,text->{},true);
                prefs.edit().putString(key,stamp).apply();
            }
        }
    }
}
