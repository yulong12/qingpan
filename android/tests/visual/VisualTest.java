package com.qingpan.client;

import android.app.*;
import android.os.*;
import android.content.*;
import android.view.*;
import android.widget.*;
import android.graphics.*;
import android.view.accessibility.*;
import java.io.*;
import java.net.*;
import java.util.*;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import org.json.*;

// Runs only in the disposable com.qingpan.visual package. No production data or network.
public final class VisualTest extends Instrumentation {
    MainActivity a;
    File out;
    String mode;
    final List<String> captured = new ArrayList<>();
    static final long NOW=1798758000000L;
    static final String[] names={"项目资料","湖畔.jpg","会议记录.txt","年度报告.pdf","资料归档.zip","演示视频.mp4","语音备忘.wav","山间.png","这是一份用来验证超长中文文件名显示及省略行为的测试文档-最终版.docx"};
    final List<JSONObject> rows=new ArrayList<>();
    String files;
    final Queue<String> replies=new ArrayDeque<>();
    final List<String> queries=new ArrayList<>();
    String reply(URL url){
        queries.add(url.getQuery());
        return replies.isEmpty()?files:replies.remove();
    }
    public void onCreate(Bundle args){super.onCreate(args);mode=args.getString("mode","full");start();}
    byte[] asset(String name)throws IOException{
        try(InputStream in=getContext().getAssets().open(name);ByteArrayOutputStream b=new ByteArrayOutputStream()){
            Drive.copy(in,b);return b.toByteArray();
        }
    }
    class Fixture extends HttpURLConnection {
        byte[] data;
        String hashFor(URL url)throws IOException{
            try{
                String name=URLDecoder.decode(url.getQuery(),"UTF-8");
                String ext=name.substring(name.lastIndexOf('.')+1).split("&")[0];
                byte[] data=asset("sample."+ext);
                StringBuilder hash=new StringBuilder();
                for(byte b:java.security.MessageDigest.getInstance("SHA-256").digest(data))hash.append(String.format("%02x",b&255));
                return hash.toString();
            }catch(Exception e){return "ab".repeat(32);}
        }
        Fixture(URL url)throws IOException{
            super(url);
            String response=switch(url.getPath()){
                case "/login","/pair" -> "{\"token\":\"55555555-5555-4555-9555-555555555555\"}";
                case "/files" -> reply(url);
                case "/details" -> "{\"hash\":\""+hashFor(url)+"\",\"versions\":[{\"id\":\"1\",\"time\":"+NOW+"}]}";
                case "/document" -> "{\"text\":\"会议记录\\n\\n第一项  确认本地备份路径\\n第二项  验证离线文件\"}";
                case "/photos" -> "{\"duplicates\":[[\"湖畔.jpg\",\"湖畔副本.jpg\"]],\"similar\":[],\"places\":[[\"杭州\",[\"湖畔.jpg\"]]]}";
                case "/share" -> "[{\"id\":\"1\",\"p\":\"会议记录.txt\",\"expires\":"+NOW+"}]";
                case "/history" -> "[{\"event\":\"上传\",\"path\":\"年度报告.pdf\",\"time\":"+NOW+"}]";
                case "/vault" -> "[{\"name\":\"私人文档.pdf\",\"id\":\"1\",\"size\":1024}]";
                default -> "{}";
            };
            data=response.getBytes(StandardCharsets.UTF_8);
            if(url.getPath().equals("/file")){
                String q=URLDecoder.decode(url.getQuery(),"UTF-8");
                String ext=q.split("\\.")[1].split("&")[0];
                data=asset("sample."+ext);
            }
        }
        public void disconnect(){} public boolean usingProxy(){return false;}public void connect(){}
        public int getResponseCode(){return getRequestProperty("Range")==null?200:206;}
        public long getContentLengthLong(){return data.length;}
        public String getHeaderField(String key){return "ETag".equalsIgnoreCase(key)?"\"fixture-1\"":null;}
        public OutputStream getOutputStream(){return new ByteArrayOutputStream();}
        public InputStream getInputStream(){
            String range=getRequestProperty("Range");
            if(range==null)return new ByteArrayInputStream(data);
            String[] parts=range.substring(6).split("-");
            int start=Integer.parseInt(parts[0]);return new ByteArrayInputStream(data,start,Integer.parseInt(parts[1])-start+1);
        }
    }
    void setup()throws Exception{
        for(int i=0;i<names.length;i++)rows.add(new JSONObject().put("name",names[i]).put("path",names[i]).put("dir",i==0).put("size",19206*i).put("time",NOW-i*10000).put("star",i==1).put("recent",i==2?NOW:0));
        files=new JSONObject().put("user","视觉测试").put("write",true).put("entries",new JSONArray(rows)).put("trash",new JSONArray().put(new JSONObject(rows.get(2).toString()).put("id","trash1"))).toString();
        URL.setURLStreamHandlerFactory(protocol->protocol.equals("https")||protocol.equals("http")?new URLStreamHandler(){
            protected URLConnection openConnection(URL u)throws IOException{return new Fixture(u);}
            protected URLConnection openConnection(URL u,Proxy p)throws IOException{return new Fixture(u);}
        }:null);
    }
    void ui(Runnable r){runOnMainSync(r);waitForIdleSync();}
    View find(View v,String text){
        if(v.getVisibility()!=View.VISIBLE)return null;
        if(v instanceof TextView t && (text.equals(t.getText().toString())||text.equals(String.valueOf(t.getHint()))))return v;
        if(v instanceof ViewGroup g)for(int i=0;i<g.getChildCount();i++){View match=find(g.getChildAt(i),text);if(match!=null)return match;}
        return null;
    }
    GridView grid(View view){
        if(view instanceof GridView g)return g;
        if(view instanceof ViewGroup group)for(int i=0;i<group.getChildCount();i++){GridView v=grid(group.getChildAt(i));if(v!=null)return v;}
        return null;
    }
    View get(String s){return find(a.getWindow().getDecorView(),s);}
    void await(String s)throws Exception{
        for(int i=0;i<100;i++){boolean[] ok={false};ui(()->ok[0]=get(s)!=null);if(ok[0])return;Thread.sleep(60);}
        throw new Exception("Missing "+s);
    }
    void click(String text)throws Exception{await(text);ui(()->get(text).performClick());}
    final List<String> warnings=new ArrayList<>();
    void audit(String id, View view){
        if(!view.isShown())return;
        if(view instanceof TextView v && v.getLayout()!=null && v.getText().length()>0){
            if(v.getLayout().getHeight()>v.getHeight()-v.getCompoundPaddingTop()-v.getCompoundPaddingBottom()+2)
                warnings.add(id+" | clipped: "+v.getText());
            if(v instanceof Button && v.getText().length()<12 && v.getLayout().getLineCount()>0 && v.getLayout().getEllipsisCount(0)>0)
                warnings.add(id+" | truncated control: "+v.getText());
        }
        if(view instanceof GridView grid && grid.getHeight()<64*a.getResources().getDisplayMetrics().density)
            warnings.add(id+" | insufficient file viewport: "+grid.getHeight());
        if(view instanceof ViewGroup group)for(int i=0;i<group.getChildCount();i++)audit(id,group.getChildAt(i));
    }
    boolean scrollForward(AccessibilityNodeInfo node){
        if(node==null)return false;
        if(node.isScrollable() && node.performAction(AccessibilityNodeInfo.ACTION_SCROLL_FORWARD))return true;
        for(int i=0;i<node.getChildCount();i++)if(scrollForward(node.getChild(i)))return true;
        return false;
    }
    void option(String label)throws Exception{
        ui(a::more);
        selectPopup(label);
    }
    void selectPopup(String label)throws Exception{
        Thread.sleep(320);
        for(int i=0;i<10;i++){
            AccessibilityNodeInfo root=getUiAutomation().getRootInActiveWindow();
            if(root!=null){
                for(AccessibilityNodeInfo node:root.findAccessibilityNodeInfosByText(label)){
                    if(!label.contentEquals(String.valueOf(node.getText())))continue;
                    while(node!=null&&!node.isClickable())node=node.getParent();
                    if(node!=null && node.performAction(AccessibilityNodeInfo.ACTION_CLICK)){Thread.sleep(350);return;}
                }
            }
            scrollForward(root);Thread.sleep(300);
        }
        throw new Exception("Missing menu entry "+label);
    }
    void shot(String id)throws Exception{
        Thread.sleep(190);waitForIdleSync();
        ui(()->audit(id,a.getWindow().getDecorView()));
        Files.write(new File(out,"layout.txt").toPath(),warnings,StandardCharsets.UTF_8);
        Bitmap b=getUiAutomation().takeScreenshot();
        try(FileOutputStream f=new FileOutputStream(new File(out,id+".png"))){if(!b.compress(Bitmap.CompressFormat.PNG,100,f))throw new IOException(id);}
        b.recycle();captured.add(id);android.util.Log.i("QingPanVisual",id);
    }
    void back(){sendKeyDownUpSync(KeyEvent.KEYCODE_BACK);SystemClock.sleep(160);waitForIdleSync();}
    void dialog(String id,Runnable r)throws Exception{ui(r);shot(id);back();}
    void page(String id,Runnable r,String label)throws Exception{ui(r);await(label);shot(id);ui(a::home);}
    String page(String revision,boolean reset,String next,int index)throws Exception{
        JSONArray entries=new JSONArray();
        if(index>=0)entries.put(rows.get(index));
        return new JSONObject(files).put("revision",revision).put("next",next).put("reset",reset)
            .put("entries",entries).put("trash",new JSONArray()).put("removed",new JSONArray())
            .put("removedTrash",new JSONArray()).toString();
    }
    void indexTest(Context c)throws Exception{
        Drive client=new Drive("192.168.1.6","fixture-index");
        c.deleteDatabase(FileIndex.filename(client.scope()));
        replies.add(page("A",true,"ticket.1",1));replies.add(page("A",true,"",2));
        try(var index=new FileIndex(c,client.scope())){
            if(index.refresh(client).getJSONArray("entries").length()!=2||!queries.get(1).contains("cursor=ticket.1"))throw new AssertionError("initial pages");
            replies.add(page("B",false,"ticket.2",3));replies.add(page("mixed",false,"",4));
            try{index.refresh(client);throw new AssertionError("mixed revision accepted");}catch(IOException expected){}
        }
        try(var index=new FileIndex(c,client.scope())){
            replies.add(page("A",false,"",-1));
            if(index.refresh(client).getJSONArray("entries").length()!=2||!queries.get(4).contains("since=A"))throw new AssertionError("rollback");
            JSONObject change=new JSONObject(page("B",false,"",4)).put("removed",new JSONArray().put(names[1]));
            change.getJSONArray("trash").put(new JSONObject(rows.get(1).toString()).put("id","deleted"));
            replies.add(change.toString());
            var result=index.refresh(client);
            if(result.getJSONArray("trash").length()!=1||result.getJSONArray("entries").length()!=2||
                result.getJSONArray("entries").toString().contains(names[1]))throw new AssertionError("delta");
            replies.add(page("C",false,"expired",1));replies.add("{\"restart\":true}");replies.add(page("D",true,"",3));
            result=index.refresh(client);
            if(result.getJSONArray("entries").length()!=1||result.getJSONArray("trash").length()!=0)throw new AssertionError("restart");
            if(index.refresh(client).getJSONArray("entries").length()!=rows.size())throw new AssertionError("legacy fallback");
        }
        captured.add("index");
    }
    void test()throws Exception{
        setup();
        Context c=getTargetContext();
        if(!"com.qingpan.visual".equals(c.getPackageName()))throw new IllegalStateException();
        if(mode.equals("index")){indexTest(c);return;}
        out=new File(c.getExternalFilesDir(null),"screens");out.mkdirs();
        a=(MainActivity)startActivitySync(new Intent(c,MainActivity.class).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK));
        await("连接轻盘");shot("01-login");click("通过 HTTPS 登录账号");shot("02-password");
        ui(()->{
            ((EditText)get("192.168.1.6:8788")).setText("https://192.168.1.6:8788");
            ((EditText)get("账号")).setText("demo");
            ((EditText)get("密码")).setText("test-only");
        });
        click("连接轻盘");await("上传文件");shot("03-files");
        for(String tab:new String[]{"相册","收藏","回收站","最近"}){click(tab);shot("04-"+tab);}
        click("文件");ui(()->((EditText)get("搜索文件")).setText("不存在"));shot("05-empty");ui(()->((EditText)get("搜索文件")).setText(""));
        dialog("06-menu",a::more);
        page("07-settings",a::settings,"备份与设置");
        page("53-storage",a::storageReport,"空间与连接");
        page("54-backup",a::backupRules,"备份规则与目录");
        page("55-share",()->a.share(rows.get(4)),"生成限时分享");
        page("08-transfers",a::tasks,"传输中心");
        page("09-offline",a::offlineList,"离线文件");
        if(!mode.equals("short")){
            option("排序");shot("26-sort");back();
            option("筛选");shot("27-filter");back();
            option("网格显示");shot("28-grid");option("列表显示");
            option("多选管理");shot("29-select");click("完成");
            click("断开");shot("30-confirm");back();
            ui(a::settings);click("传输限速 · 0 KiB/s");shot("31-limit");back();ui(a::home);
        }
        if(mode.equals("short"))return;
        click("上传文件");Thread.sleep(950);shot("35-documents");back();await("上传文件");
        click("照片视频");Thread.sleep(750);shot("36-media");back();await("上传文件");
        ui(a::settings);click("选择备份目录");Thread.sleep(700);shot("37-directory");back();ui(a::home);
        dialog("10-new",()->a.edit(null));dialog("11-rename",()->a.edit(rows.get(2)));
        dialog("12-filemenu",()->a.options(rows.get(4)));
        dialog("13-foldermenu",()->a.options(rows.get(0)));
        dialog("14-destination",()->a.destination("copy",rows.get(1)));
        dialog("15-share",()->a.share(rows.get(1)));
        page("16-history",()->a.records(false),"传输历史");
        page("17-links",()->a.records(true),"我的分享");
        page("18-versions",()->a.versions(rows.get(1)),"历史版本");
        page("19-groups",a::groups,"照片整理");
        dialog("20-vault",()->a.vault(null));
        dialog("38-seal",()->a.vault(rows.get(1)));
        page("21-vaultfiles",()->a.vaultAction("list","test-only",""),"保险箱 · 返回即锁定");
        dialog("22-accounts",a::accounts);
        for(int i=1;i<=6;i++){
            JSONObject item=rows.get(i);
            ui(()->a.preview(item));await("← 返回网盘");Thread.sleep(400);shot("preview"+i);
            if(i==3){click("下一页");await("2 / 2");shot("40-pdfnext");click("上一页");await("1 / 2");}
            if(i==6){click("暂停");click("播放速度");shot("39-speed");back();click("播放");}
            ui(a::home);
        }
        ui(()->a.offline(rows.get(1)));await("已保存到离线文件");
        var info=c.getPackageManager().resolveContentProvider(c.getPackageName()+".offline",0);
        if(info==null||!"android.permission.MANAGE_DOCUMENTS".equals(info.readPermission))throw new AssertionError("provider permission");
        var provider=new OfflineProvider();
        provider.attachInfo(c,info);
        var owner=Drive.current(c).scope();
        var prefs=Transfers.prefs(c,owner);
        try(var roots=provider.queryRoots(null)){if(roots.getCount()!=0)throw new AssertionError("must opt in");}
        prefs.edit().putBoolean("publishOffline",true).commit();
        try(var docs=provider.queryChildDocuments(owner,null,(String)null)){
            if(!docs.moveToFirst())throw new AssertionError("missing offline file");
            String key=docs.getString(0);
            try(var fd=provider.openDocument(key,"r",null)){if(fd.getStatSize()<=0)throw new AssertionError("empty offline");}
            try{provider.openDocument(key,"w",null);throw new AssertionError("write allowed");}catch(FileNotFoundException expected){}
            try{provider.openDocument("../secret","r",null);throw new AssertionError("path allowed");}catch(FileNotFoundException expected){}
            prefs.edit().putBoolean("lock",true).commit();
            try{provider.openDocument(key,"r",null);throw new AssertionError("lock bypass");}catch(FileNotFoundException expected){}
        }finally{prefs.edit().remove("publishOffline").remove("lock").commit();}
        page("23-saved",a::offlineList,"移除离线副本");
        click("回收站");dialog("24-trash",()->a.options(rows.get(2)));click("文件");
        a.prefs().edit().putString("task-demo",new JSONObject().put("state","已暂停").put("download",false).put("name",names[3]).toString()).commit();
        page("25-pending",a::tasks,"传输中心");
        ui(()->a.confirm("移入回收站？",()->{}));shot("32-remove");back();
        a.prefs().edit().putString("tree","content://fixture").commit();
        page("33-backup",a::settings,"立即备份");
        ui(()->{GridView grid=grid(a.getWindow().getDecorView());grid.performItemClick(grid.getChildAt(0),0,0);});shot("34-folder");
        if(mode.equals("extended")){
            ui(a::parent);
            ui(()->a.options(rows.get(2)));selectPopup("下载到手机");
            Thread.sleep(700);shot("41-save");back();await("上传文件");
            ui(()->{a.setIntent(new Intent(Intent.ACTION_SEND).putExtra(Intent.EXTRA_STREAM,android.net.Uri.parse("content://visual/sample")));a.receiveShared();});
            shot("42-incoming");back();
            ui(()->{a.prefs().edit().putBoolean("lock",true).apply();a.unlock();});
            Thread.sleep(850);shot("43-lock");
            a.prefs().edit().putBoolean("lock",false).apply();
        }
    }
    public void onStart(){
        Bundle result=new Bundle();
        try{test();result.putString("result","PASS "+captured.size());finish(Activity.RESULT_OK,result);}
        catch(Throwable e){try{shot("failed");}catch(Throwable ignored){}result.putString("result",android.util.Log.getStackTraceString(e));finish(Activity.RESULT_CANCELED,result);}
    }
}
