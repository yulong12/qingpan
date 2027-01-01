package com.qingpan.client;

import android.content.Context;
import android.net.Uri;
import android.security.keystore.KeyGenParameterSpec;
import android.security.keystore.KeyProperties;
import android.util.Base64;
import org.json.*;
import java.io.*;
import java.net.*;
import java.nio.charset.StandardCharsets;
import java.security.*;
import javax.crypto.*;
import javax.crypto.spec.GCMParameterSpec;

final class Drive {
    final String server, token;
    static final String KEY = "QingPan-device";
    Drive(String address, String token) throws Exception {
        address=address.trim();
        URI u=new URI(address.contains("://")?address:"http://"+address);
        String h=u.getHost();
        if(h==null || !("https".equals(u.getScheme())||"http".equals(u.getScheme())) ||
            u.getUserInfo()!=null || u.getPort()>65535 || u.getPort()==0 ||
            !h.matches("(10\\.|192\\.168\\.|172\\.(1[6-9]|2[0-9]|3[01])\\.).*") ||
            h.split("\\.").length!=4 || !InetAddress.getByName(h).getHostAddress().equals(h))
            throw new IOException("请输入局域网 IPv4 地址");
        server=u.getScheme()+"://"+h+":"+(u.getPort()<0?8788:u.getPort());
        this.token=token;
    }
    static String session(Context c,String save) throws Exception {
        KeyStore ks=KeyStore.getInstance("AndroidKeyStore");ks.load(null);
        var prefs=c.getSharedPreferences("drive",0);
        if(save!=null && save.isEmpty()){prefs.edit().clear().commit();if(c.getSharedPreferences("cards",0).getAll().isEmpty())ks.deleteEntry(KEY);return "";}
        if(save==null&&!prefs.contains("secret"))return "";
        if(!ks.containsAlias(KEY)){
            KeyGenerator g=KeyGenerator.getInstance("AES","AndroidKeyStore");
            g.init(new KeyGenParameterSpec.Builder(KEY,KeyProperties.PURPOSE_ENCRYPT|KeyProperties.PURPOSE_DECRYPT)
              .setBlockModes("GCM").setEncryptionPaddings("NoPadding").build());g.generateKey();
        }
        Key key=ks.getKey(KEY,null);
        Cipher cipher=Cipher.getInstance("AES/GCM/NoPadding");
        if(save==null){
            cipher.init(Cipher.DECRYPT_MODE,key,new GCMParameterSpec(128,Base64.decode(prefs.getString("iv",""),0)));
            return new String(cipher.doFinal(Base64.decode(prefs.getString("secret",""),0)),StandardCharsets.UTF_8);
        }
        cipher.init(Cipher.ENCRYPT_MODE,key);
        if(!prefs.edit().putString("iv",Base64.encodeToString(cipher.getIV(),2))
                .putString("secret",Base64.encodeToString(cipher.doFinal(save.getBytes(StandardCharsets.UTF_8)),2)).commit())
            throw new IOException("无法保存登录信息");
        return save;
    }
    volatile int limit;
    volatile Runnable checkpoint=()->{};
    HttpURLConnection connect(String method,String path,byte[] data,String code) throws Exception {
        HttpURLConnection c=(HttpURLConnection)new URL(server+"/"+path).openConnection(Proxy.NO_PROXY);
        c.setConnectTimeout(10000);c.setReadTimeout(120000);c.setInstanceFollowRedirects(false);
        c.setRequestMethod(method);
        if(token!=null)c.setRequestProperty("Authorization","Bearer "+token);
        if(code!=null)c.setRequestProperty("X-Code",code);
        if(data!=null){
            c.setRequestProperty("Content-Type",method.equals("PUT")?"application/octet-stream":"application/json");
            c.setFixedLengthStreamingMode(data.length);c.setDoOutput(true);
            try(OutputStream out=c.getOutputStream()){out.write(data);}
        }
        int status=c.getResponseCode();
        if(status<200||status>=300){
            String message="请求失败 "+status;
            try(InputStream in=c.getErrorStream()){message=new JSONObject(read(in)).optString("error",message);}
            catch(Exception ignored){}finally{c.disconnect();}
            if(status==401&&token!=null)throw new SecurityException("设备授权已失效，请重新配对");
            throw new IOException(message);
        }
        return c;
    }
    static String read(InputStream stream)throws IOException{
        ByteArrayOutputStream out=new ByteArrayOutputStream();copy(stream,out);
        return new String(out.toByteArray(),StandardCharsets.UTF_8);
    }
    static void copy(InputStream in,OutputStream out)throws IOException{
        byte[] buf=new byte[65536];int n;
        while((n=in.read(buf))!=-1){if(Thread.currentThread().isInterrupted())throw new InterruptedIOException();out.write(buf,0,n);}
    }
    JSONObject request(String method,String path,byte[] data,String code)throws Exception{
        HttpURLConnection c=connect(method,path,data,code);
        try(InputStream in=c.getInputStream()){return new JSONObject(read(in));}finally{c.disconnect();}
    }
    JSONObject post(String path,JSONObject obj)throws Exception{
        return request("POST",path,obj.toString().getBytes(StandardCharsets.UTF_8),null);
    }
    static Drive current(Context c)throws Exception{
        JSONObject auth=new JSONObject(session(c,null));
        return new Drive(auth.getString("address"),auth.getString("token"));
    }
    static String hash(String value)throws Exception{
        return java.util.Base64.getUrlEncoder().encodeToString(MessageDigest.getInstance("SHA-256").digest(value.getBytes(StandardCharsets.UTF_8)));
    }
    String scope()throws Exception{return hash(server+"|"+token);}
    JSONArray list(String endpoint)throws Exception{
        var c=connect("GET",endpoint,null,null);
        try(InputStream in=c.getInputStream()){return new JSONArray(read(in));}finally{c.disconnect();}
    }
    byte[] bytes(String route,JSONObject payload)throws Exception{
        var c=connect(payload==null?"GET":"POST",route,payload==null?null:payload.toString().getBytes(StandardCharsets.UTF_8),null);
        try(InputStream in=c.getInputStream();var out=new ByteArrayOutputStream()){copy(in,out);return out.toByteArray();}finally{c.disconnect();}
    }
    File offline(Context context)throws Exception{
        File dir=new File(context.getFilesDir(),"offline-"+scope());dir.mkdirs();return dir;
    }
    File fetch(Context context,String path,boolean zip,java.util.function.Consumer<String> progress)throws Exception{
        return fetchTo(new File(context.getCacheDir(),scope()),path,zip,progress);
    }
    File fetchTo(File dir,String path,boolean zip,java.util.function.Consumer<String> progress)throws Exception{
        String route=(zip?"zip?path=":"file?name=")+URLEncoder.encode(path,"UTF-8").replace("+","%20");
        dir.mkdirs();
        if(zip){
            File z=File.createTempFile("archive",".zip",dir);
            var c=connect("GET",route,null,null);
            try(var in=c.getInputStream();var out=new FileOutputStream(z)){copy(in,out);return z;}finally{c.disconnect();}
        }
        var head=connect("HEAD",route,null,null);
        String tag=head.getHeaderField("ETag");long size=head.getContentLengthLong();head.disconnect();
        if(size<0||tag==null)throw new IOException("不能获取文件版本");
        File f=new File(dir,hash(path+tag)+".part");
        try(var out=new RandomAccessFile(f,"rw");var lock=out.getChannel().tryLock()){
            if(lock==null)throw new IOException("此文件正在下载");
            if(out.length()>size)out.setLength(0);
            out.seek(out.length());
            while(out.length()<size){
                checkpoint.run();
                long start=out.length(),end=Math.min(size-1,start+2097151);
                var c=(HttpURLConnection)new URL(server+"/"+route).openConnection(Proxy.NO_PROXY);
                c.setInstanceFollowRedirects(false);c.setReadTimeout(60000);c.setConnectTimeout(10000);
                c.setRequestProperty("Authorization","Bearer "+token);
                c.setRequestProperty("Range","bytes="+start+"-"+end);c.setRequestProperty("If-Match",tag);
                c.setRequestProperty("Accept-Encoding","identity");
                long before=System.currentTimeMillis();
                try{
                    if(c.getResponseCode()!=206||!tag.equals(c.getHeaderField("ETag")))throw new IOException("文件版本已变化，请重试");
                    try(InputStream in=c.getInputStream()){
                        byte[] block=new byte[(int)(end-start+1)];
                        new DataInputStream(in).readFully(block);out.write(block);
                    }
                }finally{c.disconnect();}
                checkpoint.run();
                if(limit>0)while(System.currentTimeMillis()-before<(end-start+1)*1000/(1024L*limit)){checkpoint.run();Thread.sleep(150);}
                progress.accept("下载 "+path+" · "+out.length()*100/size+"%");
            }
        }
        return f;
    }
    void verifyCopy(File file,String path)throws Exception{
        var digest=MessageDigest.getInstance("SHA-256");
        try(var stream=new FileInputStream(file)){
            byte[] block=new byte[262144];int n;
            while((n=stream.read(block))!=-1){checkpoint.run();digest.update(block,0,n);}
        }
        StringBuilder hex=new StringBuilder();
        for(byte b:digest.digest())hex.append(String.format("%02x",b&255));
        String expected=request("GET","details?name="+URLEncoder.encode(path,"UTF-8").replace("+","%20"),null,null).getString("hash");
        if(!expected.equalsIgnoreCase(hex.toString())){
            file.delete();throw new IOException("下载校验失败，请重新下载");
        }
    }
    void download(Context context,String path,boolean zip,Uri target,java.util.function.Consumer<String> progress)throws Exception{
        File tmp=fetch(context,path,zip,progress);
        if(!zip)verifyCopy(tmp,path);
        try(var in=new FileInputStream(tmp);OutputStream out=context.getContentResolver().openOutputStream(target,"wt")){
            if(out==null)throw new IOException("不能打开目标");copy(in,out);
        }
        tmp.delete();
    }
    void upload(Context context,Uri source,String name,String folder,java.util.function.Consumer<String> progress)throws Exception{
        upload(context,source,name,folder,progress,false);
    }
    void upload(Context context,Uri source,String name,String folder,java.util.function.Consumer<String> progress,boolean backup)throws Exception{
        progress.accept("校验中 · "+name);
        MessageDigest hash=MessageDigest.getInstance("SHA-256");
        long size=0;
        try(InputStream in=context.getContentResolver().openInputStream(source)){
            if(in==null)throw new IOException("无法读取文件");
            byte[] buffer=new byte[128*1024];int count;
            while((count=in.read(buffer))!=-1){
                checkpoint.run();
                if(Thread.currentThread().isInterrupted())throw new InterruptedIOException();
                hash.update(buffer,0,count);size+=count;
            }
        }
        try(InputStream in=context.getContentResolver().openInputStream(source)){
            if(in==null)throw new IOException("无法重新打开文件");
            sendStream(in,size,name,folder,hash.digest(),progress,backup);
        }
    }
    JSONObject sendFile(File tmp,String name,String folder,byte[] digest,java.util.function.Consumer<String> progress)throws Exception{
        return sendFile(tmp,name,folder,digest,progress,false);
    }
    JSONObject sendFile(File tmp,String name,String folder,byte[] digest,java.util.function.Consumer<String> progress,boolean backup)throws Exception{
        try(InputStream in=new FileInputStream(tmp)){
            return sendStream(in,tmp.length(),name,folder,digest,progress,backup);
        }
    }
    JSONObject sendStream(InputStream input,long size,String name,String folder,byte[] digest,java.util.function.Consumer<String> progress,boolean backup)throws Exception{
            StringBuilder hex=new StringBuilder();for(byte b:digest)hex.append(String.format("%02x",b&255));
            checkpoint.run();
            JSONObject job=post("begin",new JSONObject().put("backup",backup).put("dir",folder).put("name",name).put("size",size).put("hash",hex.toString()));
            String id=job.optString("id");
            long position=0;
            try(DataInputStream reader=new DataInputStream(input)){
                while(!job.has("path")){
                    checkpoint.run();
                    if(Thread.currentThread().isInterrupted())throw new InterruptedIOException();
                    long offset=job.getLong("offset");
                    if(id.isEmpty()||offset<0||offset>size)throw new IOException("续传位置无效");
                    byte[] part=new byte[(int)Math.min(4*1024*1024,size-offset)];
                    if(offset<position)throw new IOException("续传位置回退");
                    while(position<offset){
                        checkpoint.run();
                        long skipped=reader.skip(Math.min(offset-position,4194304L));
                        if(skipped==0){reader.readByte();skipped=1;}
                        position+=skipped;
                    }
                    reader.readFully(part);position+=part.length;
                    progress.accept("上传 "+name+" · "+(offset*100/Math.max(1,size))+"%");
                    long start=System.currentTimeMillis();
                    job=request("PUT","chunk?id="+URLEncoder.encode(id,"UTF-8")+"&offset="+offset,part,null);
                    if(limit>0&&!job.has("path")){
                        long until=start+part.length*1000L/(1024L*limit);
                        while(System.currentTimeMillis()<until){checkpoint.run();Thread.sleep(150);}
                    }
                    long elapsed=Math.max(1,System.currentTimeMillis()-start);
                    progress.accept(name+" · "+(offset+part.length)*100/Math.max(1,size)+"% · "+part.length*1000L/elapsed/1024+" KiB/s");
                    if(!job.has("path")&&job.getLong("offset")<=offset)throw new IOException("续传中断，请重新选取原文件");
                }
            }
            if(backup&&!post("verify",new JSONObject().put("path",job.getString("path")).put("hash",hex.toString())).optBoolean("verified"))
                throw new IOException("备份校验失败");
            return job;
    }
}
