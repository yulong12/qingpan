package com.qingpan.client;

import android.app.*;
import android.content.*;
import android.net.Uri;
import android.os.*;
import org.json.*;
import java.io.*;
import java.util.*;
import java.util.concurrent.*;

public final class Transfers extends Service {
    static final int ID=8788;
    static final String CHANNEL="drive-transfers";
    static volatile String running="",progress="";
    final ExecutorService pool=Executors.newSingleThreadExecutor();
    static SharedPreferences prefs(Context c,String owner){return c.getSharedPreferences("tasks-"+owner,0);}
    static synchronized List<String> ids(Context c,String owner){
        ArrayList<String> items=new ArrayList<>();
        for(String id:prefs(c,owner).getAll().keySet())if(id.startsWith("task-"))items.add(id);
        Collections.sort(items);
        String first=prefs(c,owner).getString("priority","");
        if(items.remove(first))items.add(0,first);
        return items;
    }
    static JSONObject read(Context c,String owner,String id)throws JSONException{
        return new JSONObject(prefs(c,owner).getString(id,"{}"));
    }
    static void queue(Context c,Drive drive,Uri uri,String name,String folder,boolean download,boolean zip)throws Exception{
        if(!"content".equals(uri.getScheme()))throw new IOException("需要系统文件选择器授权");
        int flags=download?Intent.FLAG_GRANT_WRITE_URI_PERMISSION:Intent.FLAG_GRANT_READ_URI_PERMISSION;
        try{c.getContentResolver().takePersistableUriPermission(uri,flags);}catch(SecurityException ignored){}
        JSONObject item=new JSONObject().put("uri",uri.toString()).put("name",name).put("folder",folder)
                .put("download",download).put("zip",zip).put("state","排队中");
        prefs(c,drive.scope()).edit().putString("task-"+System.currentTimeMillis()+UUID.randomUUID(),item.toString()).commit();
    }
    static void start(Context context){
        context.startForegroundService(new Intent(context,Transfers.class));
    }
    static synchronized void set(Context c,String owner,String id,String state)throws Exception{
        if(!prefs(c,owner).contains(id))return;
        if(state==null)prefs(c,owner).edit().remove(id).commit();
        else prefs(c,owner).edit().putString(id,read(c,owner,id).put("state",state).toString()).commit();
    }
    Notification notice(String text,boolean ongoing){
        var open=PendingIntent.getActivity(this,0,new Intent(this,MainActivity.class).addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP),PendingIntent.FLAG_IMMUTABLE);
        var builder=new Notification.Builder(this,CHANNEL).setSmallIcon(android.R.drawable.stat_sys_upload)
            .setContentTitle("轻盘 · 文件传输").setContentText(text).setOngoing(ongoing).setOnlyAlertOnce(true).setContentIntent(open);
        String task=running;
        if(ongoing&&!task.isEmpty()){
            Intent pause=new Intent(this,Transfers.class).setAction("pause").setData(Uri.fromParts("qingpan",task,null));
            var action=PendingIntent.getService(this,0,pause,PendingIntent.FLAG_IMMUTABLE);
            builder.addAction(new Notification.Action.Builder(android.graphics.drawable.Icon.createWithResource(this,android.R.drawable.ic_media_pause),"暂停当前任务",action).build());
        }
        return builder.build();
    }
    public IBinder onBind(Intent i){return null;}
    public int onStartCommand(Intent intent,int flags,int startId){
        NotificationManager manager=getSystemService(NotificationManager.class);
        manager.createNotificationChannel(new NotificationChannel(CHANNEL,"传输任务",NotificationManager.IMPORTANCE_LOW));
        startForeground(ID,notice("准备传输",true));
        if(intent!=null&&"pause".equals(intent.getAction())&&intent.getData()!=null){
            String target=intent.getData().getSchemeSpecificPart();
            if(!running.isEmpty()&&running.equals(target)){
                try{set(this,Drive.current(this).scope(),target,"已暂停");}catch(Exception ignored){}
            }
        }
        pool.submit(()->{
            int done=0,failed=0;
            try{
                Drive drive=Drive.current(this);String owner=drive.scope();var store=prefs(this,owner);
                var pending=ids(this,owner);
                while(!pending.isEmpty()){
                    String next=store.getString("priority","");
                    String id=pending.remove(next)?next:pending.remove(0);
                    JSONObject task=read(this,owner,id);
                    if(!"排队中".equals(task.optString("state")))continue;
                    running=id;
                    drive.limit=store.getInt("limit",0);
                    drive.checkpoint=()->{
                        try{if(Thread.currentThread().isInterrupted()||!"排队中".equals(read(this,owner,id).optString("state"))||!Drive.current(this).scope().equals(owner))throw new CancellationException();}
                        catch(Exception e){throw new CancellationException();}
                    };
                    for(int n=0;n<3;n++){
                        try{
                            drive.checkpoint.run();
                            java.util.function.Consumer<String> update=text->{drive.checkpoint.run();progress=text;manager.notify(ID,notice(text,true));};
                            Uri uri=Uri.parse(task.getString("uri"));
                            if(task.getBoolean("download"))drive.download(this,task.getString("name"),task.getBoolean("zip"),uri,update);
                            else drive.upload(this,uri,task.getString("name"),task.getString("folder"),update);
                            set(this,owner,id,null);done++;break;
                        }catch(CancellationException e){break;}
                        catch(Exception e){
                            if(e instanceof IOException&&n<2){Thread.sleep(2000L<<n);continue;}
                            set(this,owner,id,"失败 · "+e.getMessage());failed++;break;
                        }
                    }
                    running="";
                }
            }catch(Exception e){failed++;}
            finally{
                running="";progress="";
                if(done+failed>0)manager.notify(ID+1,notice("完成 "+done+" 项，失败 "+failed+" 项",false));
                stopSelfResult(startId);
            }
        });return START_STICKY;
    }
    @Override public void onTimeout(int id,int type){pool.shutdownNow();stopSelf();}
    public void onDestroy(){pool.shutdownNow();super.onDestroy();}
}
