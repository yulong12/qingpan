package com.qingpan.client;
import java.util.*;import java.io.*;import java.net.*;import java.nio.file.*;import java.security.*;import org.json.*;
class Smoke{
 public static void main(String[] args)throws Exception{
  for(String bad:new String[]{"https://example.com","8.8.8.8","http://10.0.0.1@8.8.8.8","172.32.1.1"}){
   try{new Drive(bad,null);throw new AssertionError();}catch(IOException|URISyntaxException ok){}
  }
  Drive a=new Drive(args[0],null);
  String key=a.request("POST","pair",new byte[0],new BufferedReader(new InputStreamReader(System.in)).readLine()).getString("token");
  Drive d=new Drive(a.server,key);
  String name="轻盘 Android+"+UUID.randomUUID()+".bin";
  byte[] bytes=new byte[4915201];new SecureRandom().nextBytes(bytes);
  File tmp=File.createTempFile("qptest",".bin");
  try{
   Files.write(tmp.toPath(),bytes);
   byte[] hash=MessageDigest.getInstance("SHA-256").digest(bytes);
   var start=d.post("begin",new JSONObject().put("name",name).put("dir","").put("size",bytes.length).put("hash",HexFormat.of().formatHex(hash)));
   d.request("PUT","chunk?id="+start.getString("id")+"&offset=0",Arrays.copyOf(bytes,524288),null);
   var job=d.sendStream(new ByteArrayInputStream(bytes){
     @Override public long skip(long length){return 0;}
   },bytes.length,name,"",hash,m->{},false);
   if(!d.post("verify",new JSONObject().put("path",name).put("hash",HexFormat.of().formatHex(hash))).getBoolean("verified"))throw new AssertionError();
   System.out.println("PASS non-seekable resume and backup digest");
   if(!job.getString("path").equals(name))throw new AssertionError();
   if(!d.sendFile(tmp,name,"",hash,m->{}).getBoolean("duplicate"))throw new AssertionError();
   var c=d.connect("GET","file?name="+URLEncoder.encode(name,"UTF-8"),null,null);
   try(InputStream in=c.getInputStream()){if(!Arrays.equals(in.readAllBytes(),bytes))throw new AssertionError();}
   Path cache=Files.createTempDirectory("qingpan-test");
   try{
    try{d.fetchTo(cache.toFile(),name,false,m->{throw new java.util.concurrent.CancellationException();});throw new AssertionError("missing pause");}
    catch(java.util.concurrent.CancellationException expected){}
    File[] parts=cache.toFile().listFiles();
    if(parts.length!=1||parts[0].length()!=2097152L)throw new AssertionError("wrong offset");
    List<String> updates=new ArrayList<>();
    File result=d.fetchTo(cache.toFile(),name,false,updates::add);
    if(updates.size()!=2||!Arrays.equals(Files.readAllBytes(result.toPath()),bytes))throw new AssertionError("resume mismatch");
    d.verifyCopy(result,name);
    Files.write(result.toPath(),new byte[]{1,2,3});
    try{d.verifyCopy(result,name);throw new AssertionError("corruption missed");}catch(IOException expected){if(result.exists())throw expected;}
    System.out.println("PASS corrupted download rejected");
    System.out.println("PASS paused at 2097152 and resumed using two HTTP ranges");
   }finally{for(File f:cache.toFile().listFiles())f.delete();Files.delete(cache);}
   System.out.println("PASS Android Java transport, address checks, pair, 2 chunks, duplicate, download "+bytes.length);
  }finally{
   tmp.delete();
   try{
    var files=d.request("GET","files?deep",null,null).getJSONArray("entries");
    for(int i=0;i<files.length();i++)if(files.getJSONObject(i).getString("path").equals(name)){
     d.post("action",new JSONObject().put("op","trash").put("paths",new JSONArray().put(name)));
     var trash=d.request("GET","files?deep",null,null).getJSONArray("trash");
     for(int j=0;j<trash.length();j++)if(trash.getJSONObject(j).getString("path").equals(name))
         d.post("action",new JSONObject().put("op","purge").put("paths",new JSONArray().put(trash.getJSONObject(j).getString("id"))));
     System.out.println("fixture removed");
    }
   }finally{d.post("logout",new JSONObject());}
  }
 }
}
