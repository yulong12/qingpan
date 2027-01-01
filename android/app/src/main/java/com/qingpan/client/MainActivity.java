package com.qingpan.client;

import android.app.*;
import android.content.*;
import android.database.Cursor;
import android.graphics.*;
import android.graphics.drawable.GradientDrawable;
import android.net.*;
import android.net.nsd.*;
import android.os.Bundle;
import android.provider.OpenableColumns;
import android.text.*;
import android.view.*;
import android.widget.*;
import org.json.*;
import java.util.*;
import java.io.*;
import android.app.job.*;
import android.os.Build;
import android.os.Handler;
import android.os.Looper;
import java.util.concurrent.*;

public final class MainActivity extends Activity {
    private final ExecutorService io=Executors.newSingleThreadExecutor();
    private LinearLayout body; private TextView status;
    private GridView files;
    private TextView empty;
    private boolean browsing;
    private int columnLimit;
    private Runnable adaptLogin;
    private boolean grid,selecting,subpage;
    private int order,kind;
    private String owner="";
    private final Set<String> selected=new HashSet<>();
    private final ExecutorService thumbnails=Executors.newFixedThreadPool(3);
    private final android.util.LruCache<String,Bitmap> pictures=new android.util.LruCache<>(48);
    private Drive drive;
    private JSONObject snapshot, saving;
    private String folder="",query="";
    private int section;
    private boolean busy;
    private NsdManager.DiscoveryListener discovery;
    private final ArrayList<JSONObject> visible=new ArrayList<>();
    private int BLUE=0xff225beb, INK=0xff19304c, surface=Color.WHITE, background=0xfff5f8fe, tint=0xffe6efff;
    private boolean dark;
    private static final String[] TABS={"文件","相册","收藏","回收站","最近"};

    int dp(int v){return Math.round(getResources().getDisplayMetrics().density*v);}
    LinearLayout box(boolean row){
        LinearLayout l=new LinearLayout(this);l.setOrientation(row?0:1);l.setGravity(Gravity.CENTER_VERTICAL);return l;
    }
    TextView text(String value,int size){
        TextView t=new TextView(this);t.setText(value);t.setTextSize(size);t.setTextColor(INK);t.setPadding(dp(6),dp(7),dp(6),dp(7));return t;
    }
    void style(View v,int color){GradientDrawable g=new GradientDrawable();g.setCornerRadius(dp(12));g.setColor(color);v.setBackground(g);}
    void space(LinearLayout parent,int gap){
        var spacer=new GradientDrawable();spacer.setColor(Color.TRANSPARENT);spacer.setSize(dp(gap),dp(gap));
        parent.setDividerDrawable(spacer);parent.setShowDividers(LinearLayout.SHOW_DIVIDER_MIDDLE);
    }
    void fit(TextView v,int largest){
        v.setSingleLine();v.setHorizontallyScrolling(false);v.setEllipsize(TextUtils.TruncateAt.END);
        v.setAutoSizeTextTypeUniformWithConfiguration(11,Math.max(12,Math.round(largest*getResources().getConfiguration().fontScale)),1,android.util.TypedValue.COMPLEX_UNIT_DIP);
    }
    Button button(String value,boolean primary,Runnable action){
        Button b=new Button(this);b.setText(value);b.setTextSize(14);b.setMinWidth(0);b.setPadding(dp(8),0,dp(8),0);
        b.setAllCaps(false);b.setMinimumWidth(0);b.setMinHeight(dp(48));b.setMinimumHeight(dp(48));
        b.setStateListAnimator(null);b.setGravity(Gravity.CENTER);b.setMaxLines(2);b.setEllipsize(TextUtils.TruncateAt.END);
        style(b,primary?BLUE:tint);
        b.setBackground(new android.graphics.drawable.RippleDrawable(android.content.res.ColorStateList.valueOf(0x334b89ff),b.getBackground(),null));b.setTextColor(primary?(dark?0xff102337:Color.WHITE):BLUE);
        b.setOnClickListener(v->{if(!busy)action.run();});return b;
    }
    void add(LinearLayout l,View v){
        LinearLayout.LayoutParams p=new LinearLayout.LayoutParams(0,dp(48),1);
        if(v instanceof Button b){b.setPadding(dp(2),0,dp(2),0);fit(b,14);}
        p.setMargins(dp(2),dp(3),dp(2),dp(3));l.addView(v,p);
    }
    EditText field(String hint,boolean password){
        EditText e=new EditText(this);e.setHint(hint);e.setSingleLine();e.setTextSize(16);e.setPadding(dp(14),dp(14),dp(14),dp(14));style(e,surface);e.setTextColor(INK);e.setHintTextColor(dark?0xffb3c4da:0xff566b85);
        if(password)e.setInputType(InputType.TYPE_CLASS_TEXT|InputType.TYPE_TEXT_VARIATION_PASSWORD);return e;
    }
    @Override public void onConfigurationChanged(android.content.res.Configuration config){
        super.onConfigurationChanged(config);
        if(browsing)home();
        else if(body!=null){if(adaptLogin!=null)adaptLogin.run();body.requestApplyInsets();}
    }
    void reset(){
        browsing=false;columnLimit=0;adaptLogin=null;
        body=box(false);body.setGravity(Gravity.TOP);body.setBackgroundColor(background);
        body.setOnApplyWindowInsetsListener((v,insets)->{
            int x=insets.getSystemWindowInsetLeft(),r=insets.getSystemWindowInsetRight();
            int margin=dp(14);
            if(columnLimit>0)margin=Math.max(margin,(getResources().getDisplayMetrics().widthPixels-x-r-dp(columnLimit))/2);
            boolean low=getResources().getConfiguration().screenHeightDp<480;
            v.setPadding(margin+x,dp(low?4:10)+insets.getSystemWindowInsetTop(),margin+r,dp(low?4:12)+insets.getSystemWindowInsetBottom());return insets;
        });
        status=text("",13);status.setTextColor(BLUE);status.setVisibility(View.GONE);body.addView(status);setContentView(body);
        if(Build.VERSION.SDK_INT>=30){
            var controller=getWindow().getInsetsController();
            int flags=WindowInsetsController.APPEARANCE_LIGHT_STATUS_BARS|WindowInsetsController.APPEARANCE_LIGHT_NAVIGATION_BARS;
            if(controller!=null)controller.setSystemBarsAppearance(dark?0:flags,flags);
        }else getWindow().getDecorView().setSystemUiVisibility(dark?0:View.SYSTEM_UI_FLAG_LIGHT_STATUS_BAR|View.SYSTEM_UI_FLAG_LIGHT_NAVIGATION_BAR);
    }
    interface Job{void run()throws Exception;}
    void message(String value){runOnUiThread(()->{status.setText(value);status.setVisibility(TextUtils.isEmpty(value)?View.GONE:View.VISIBLE);});}
    void work(Job job){
        if(busy)return;busy=true;message("处理中…");
        io.execute(()->{
            try{job.run();}
            catch(Exception e){runOnUiThread(()->{
                if(e instanceof SecurityException&&"设备授权已失效，请重新配对".equals(e.getMessage()))forget();
                message(e.getMessage()==null?"操作失败":e.getMessage());
            });}finally{runOnUiThread(()->busy=false);}
        });
    }
    @Override public void onCreate(Bundle state){
        dark=(getResources().getConfiguration().uiMode & android.content.res.Configuration.UI_MODE_NIGHT_MASK)==android.content.res.Configuration.UI_MODE_NIGHT_YES;
        if(dark){
            setTheme(android.R.style.Theme_Material_NoActionBar);
            BLUE=0xffa6c8ff; INK=0xffe2edff; surface=0xff172131; background=0xff101721; tint=0xff25354a;
        }
        super.onCreate(state);
        try{
            var shortcuts=getSystemService(android.content.pm.ShortcutManager.class);
            var links=new java.util.ArrayList<android.content.pm.ShortcutInfo>();
            String[] ids={"upload","album","tasks","offline"};
            String[] labels={"上传文件","我的相册","传输中心","离线文件"};
            for(int i=0;i<Math.min(ids.length,shortcuts.getMaxShortcutCountPerActivity());i++){
                var intent=new Intent(this,MainActivity.class).setAction(getPackageName()+"."+ids[i]);
                links.add(new android.content.pm.ShortcutInfo.Builder(this,ids[i]).setShortLabel(labels[i])
                    .setIcon(android.graphics.drawable.Icon.createWithResource(this,getApplicationInfo().icon)).setIntent(intent).build());
            }
            if(!shortcuts.isRateLimitingActive())shortcuts.setDynamicShortcuts(links);
        }catch(RuntimeException ignored){}
        try{
            String saved=Drive.session(this,null);
            if(!saved.isEmpty()){
                JSONObject auth=new JSONObject(saved);
                drive=new Drive(auth.getString("address"),auth.getString("token"));owner=drive.scope();unlock();return;
            }
        }catch(Exception ignored){}
        login();
    }
    void login(){
        reset();
        ScrollView scroll=new ScrollView(this);scroll.setFillViewport(true);
        var shell=box(false);var brand=box(false);var form=box(false);var actions=box(false);
        shell.setGravity(Gravity.CENTER_VERTICAL);space(shell,12);space(actions,8);
        scroll.addView(shell);body.addView(scroll,new LinearLayout.LayoutParams(-1,0,1));
        shell.addView(brand);shell.addView(form);
        var logo=new ImageView(this);logo.setImageResource(getApplicationInfo().icon);brand.addView(logo,new LinearLayout.LayoutParams(dp(64),dp(64)));
        TextView title=text("轻盘",32);title.setTextColor(BLUE);title.setTypeface(Typeface.DEFAULT_BOLD);
        brand.addView(title);var subtitle=text("连接同一 Wi-Fi 下的轻盘服务器",16);brand.addView(subtitle);
        EditText address=field("192.168.1.6:8788",false),secret=field("8 位配对码",true),name=field("账号",false);
        name.setVisibility(View.GONE);CheckBox account=new CheckBox(this);account.setText("通过 HTTPS 登录账号");
        account.setOnCheckedChangeListener((v,on)->{name.setVisibility(on?View.VISIBLE:View.GONE);secret.setText("");secret.setHint(on?"密码":"8 位配对码");});
        for(var entry:getSharedPreferences("cards",0).getAll().entrySet()){
            try{
                JSONObject card=new JSONObject((String)entry.getValue());
                form.addView(button(card.getString("label")+" · "+entry.getKey().substring(0,5),false,()->{
                    if(busy)return;
                    getSharedPreferences("drive",0).edit().putString("iv",card.optString("iv")).putString("secret",card.optString("secret")).commit();
                    recreate();
                }));
            }catch(Exception ignored){}
        }
        form.addView(address);form.addView(account);form.addView(name);form.addView(secret);
        actions.addView(button("连接轻盘",true,()->{
            String host=address.getText().toString(),key=secret.getText().toString(),user=name.getText().toString();boolean byPassword=account.isChecked();
            work(()->{
                Drive client=new Drive(host,null);
                if(byPassword&&!client.server.startsWith("https://"))throw new Exception("账号登录需要 HTTPS");
                JSONObject reply=byPassword?client.post("login",new JSONObject().put("name",user).put("password",key)):
                    client.request("POST","pair",new byte[0],key);
                String token=UUID.fromString(reply.getString("token")).toString();
                Drive paired=new Drive(client.server,token);
                Drive.session(this,new JSONObject().put("address",client.server).put("token",token).toString());
                String scope=paired.scope();runOnUiThread(()->{stopDiscovery();drive=paired;owner=scope;home();});
                load(paired);
            });
        }));
        LinearLayout results=box(false);
        actions.addView(button("查找局域网服务器",false,()->discover(address,results)));form.addView(actions);form.addView(results);
        adaptLogin=()->{
            var cfg=getResources().getConfiguration();
            boolean wide=cfg.screenHeightDp<480&&cfg.screenWidthDp>=540;
            columnLimit=wide?750:440;
            subtitle.setText(wide?"连接同一 Wi-Fi 下的\n轻盘服务器":"连接同一 Wi-Fi 下的轻盘服务器");
            for(EditText item:new EditText[]{address,name,secret}){
                int y=dp(wide?7:14);item.setPadding(dp(14),y,dp(14),y);item.setMinHeight(dp(48));
            }
            shell.setOrientation(wide?LinearLayout.HORIZONTAL:LinearLayout.VERTICAL);
            brand.setLayoutParams(new LinearLayout.LayoutParams(wide?dp(Math.min(230,cfg.screenWidthDp/3)):-1,-2));
            form.setLayoutParams(new LinearLayout.LayoutParams(wide?0:-1,-2,wide?1:0));
            form.setGravity(Gravity.CENTER_VERTICAL);space(form,wide?3:10);
            actions.setOrientation(wide?LinearLayout.HORIZONTAL:LinearLayout.VERTICAL);
            for(int i=0;i<actions.getChildCount();i++){
                var b=(Button)actions.getChildAt(i);
                b.setLayoutParams(new LinearLayout.LayoutParams(wide?0:-1,dp(48),wide?1:0));fit(b,14);
            }
            body.requestApplyInsets();
        };
        adaptLogin.run();
    }
    void stopDiscovery(){
        if(discovery!=null)try{getSystemService(NsdManager.class).stopServiceDiscovery(discovery);}catch(Exception ignored){}finally{discovery=null;}
    }
    void discover(EditText address,LinearLayout choices){
        stopDiscovery();choices.removeAllViews();NsdManager m=getSystemService(NsdManager.class);
        discovery=new NsdManager.DiscoveryListener(){
            public void onDiscoveryStarted(String t){message("正在查找…");}
            public void onDiscoveryStopped(String t){}
            public void onServiceLost(NsdServiceInfo s){}
            public void onStartDiscoveryFailed(String t,int code){message("无法发现，请输入地址");}
            public void onStopDiscoveryFailed(String t,int code){}
            public void onServiceFound(NsdServiceInfo s){
                m.resolveService(s,new NsdManager.ResolveListener(){
                    public void onResolveFailed(NsdServiceInfo item,int code){}
                    public void onServiceResolved(NsdServiceInfo item){
                        byte[] txt=item.getAttributes().get("url");if(txt==null)return;
                        try{
                            String found=new Drive(new String(txt,java.nio.charset.StandardCharsets.UTF_8),null).server;
                            runOnUiThread(()->{if(drive==null){message("请核对地址");choices.addView(button(found,false,()->address.setText(found)));}});
                        }catch(Exception ignored){}
                    }
                });
            }
        };
        m.discoverServices("_qingpan._tcp.",NsdManager.PROTOCOL_DNS_SD,discovery);
    }
    void forget(){
        try{Drive.session(this,"");}catch(Exception ignored){}
        OfflineProvider.changed(this);
        lastStamp="";getWindow().clearFlags(android.view.WindowManager.LayoutParams.FLAG_SECURE);
        if(!owner.isEmpty())deleteDatabase(FileIndex.filename(owner));
        if(!owner.isEmpty()){getSharedPreferences("cards",0).edit().remove(owner).commit();Transfers.prefs(this,owner).edit().remove("tree").remove("backupRoots").apply();}
        selected.clear();pictures.evictAll();selecting=false;owner="";drive=null;snapshot=null;folder=query="";section=0;visible.clear();login();
    }
    void confirm(String title,Runnable action){
        new AlertDialog.Builder(this).setTitle(title).setNegativeButton("取消",null).setPositiveButton("确定",(d,i)->action.run()).show();
    }
    void home(){
        stopVideo();
        subpage=false;
        reset();browsing=true;
        var cfg=getResources().getConfiguration();
        boolean split=cfg.screenWidthDp>=700 || (cfg.screenHeightDp<490 && cfg.screenWidthDp>=540);
        LinearLayout tools=box(false);tools.setGravity(Gravity.TOP);
        body.removeView(status);
        if(split){
            body.setOrientation(LinearLayout.HORIZONTAL);space(body,12);
            var pane=new ScrollView(this);pane.addView(tools);
            body.addView(pane,new LinearLayout.LayoutParams(dp(Math.min(340,cfg.screenWidthDp*46/100)),-1));
        }else body.addView(tools);
        var header=box(true);space(header,6);var title=text("轻盘",23);title.setPadding(dp(4),0,0,0);
        title.setTypeface(Typeface.DEFAULT_BOLD);fit(title,23);
        header.addView(title,new LinearLayout.LayoutParams(0,dp(48),1));
        var buttons=box(true);space(buttons,5);
        header.addView(buttons,new LinearLayout.LayoutParams(dp(Math.min(198,Math.max(150,(split?Math.min(340,cfg.screenWidthDp*46/100):cfg.screenWidthDp-28)-84))),-2));
        add(buttons,button("更多",false,this::more));add(buttons,button("刷新",false,this::refresh));add(buttons,button("断开",false,()->confirm("断开此设备的配对？",()->work(()->{
            if(!Transfers.ids(this,owner).isEmpty()||!prefs().getString("tree","").isEmpty())throw new IOException("请先清空待传任务并停止自动备份");
            try{drive.post("logout",new JSONObject());}finally{runOnUiThread(this::forget);}
        }))));tools.addView(header);fit(status,13);status.setPadding(dp(4),0,0,dp(3));tools.addView(status,new LinearLayout.LayoutParams(-1,dp(26)));
        var tabs=box(true);for(int i=0;i<TABS.length;i++){final int index=i;add(tabs,button(TABS[i],section==i,()->{section=index;kind=0;selecting=false;selected.clear();query="";home();}));}tools.addView(tabs);
        var search=field("搜索文件",false);search.setText(query);tools.addView(search);
        search.addTextChangedListener(new TextWatcher(){
            public void afterTextChanged(Editable e){query=e.toString();render();}
            public void beforeTextChanged(CharSequence s,int a,int b,int c){}
            public void onTextChanged(CharSequence s,int a,int b,int c){}
        });
        if(section==0){
            if(!folder.isEmpty())tools.addView(button("↑  "+folder,false,this::parent));
            if(!selecting&&snapshot!=null&&snapshot.optBoolean("write")){
                var actions=box(true);add(actions,button("上传文件",true,()->pick(false)));
                add(actions,button("照片视频",true,()->pick(true)));add(actions,button("新建目录",false,()->edit(null)));tools.addView(actions);
            }
        }
        if(selecting){
            var batch=box(true);add(batch,button("完成",false,()->{selecting=false;selected.clear();home();}));
            if(section!=3){add(batch,button("移动",false,()->destination("move",null)));add(batch,button("复制",false,()->destination("copy",null)));}
            else add(batch,button("恢复",false,()->batch("restore","")));
            add(batch,button("删除",false,()->confirm(section==3?"永久删除所选文件？":"移入回收站？",()->batch(section==3?"purge":"trash",""))));tools.addView(batch);
        }
        var content=new FrameLayout(this);style(content,surface);
        var contentParams=split?new LinearLayout.LayoutParams(0,-1,1):new LinearLayout.LayoutParams(-1,0,1);
        if(!split)contentParams.topMargin=dp(5);
        body.addView(content,contentParams);
        files=new GridView(this);
        int available=split?cfg.screenWidthDp-Math.min(340,cfg.screenWidthDp*46/100)-40:cfg.screenWidthDp-28;
        files.setNumColumns(grid||section==1?Math.max(2,available/155):1);files.setVerticalSpacing(dp(3));files.setHorizontalSpacing(dp(4));
        content.addView(files);
        empty=text("",16);empty.setGravity(Gravity.CENTER);empty.setTextColor(dark?0xffb3c4da:0xff566b85);content.addView(empty);
        files.setEmptyView(empty);
        files.setOnItemClickListener((a,v,i,id)->{
            if(busy)return;var file=visible.get(i);
            if(selecting){String key=file.optString(section==3?"id":"path");if(!selected.add(key))selected.remove(key);render();return;}
            if(section!=3&&file.optBoolean("dir")){section=0;folder=file.optString("path");query="";home();}else options(file);
        });
        files.setOnItemLongClickListener((a,v,i,id)->{if(!busy)options(visible.get(i));return true;});
        render();
    }
    void parent(){int i=folder.lastIndexOf('/');folder=i<0?"":folder.substring(0,i);query="";home();}
    @Override public void onBackPressed(){if(subpage){stopVideo();home();return;}if(!busy&&section==0&&!folder.isEmpty())parent();else super.onBackPressed();}
    private final android.os.Handler updates=new android.os.Handler(android.os.Looper.getMainLooper());
    private String lastStamp="";
    private boolean checking;
    private final Runnable checkChanges=new Runnable(){
        public void run(){
            updates.postDelayed(this,8000);
            Drive client=drive;
            if(client==null||snapshot==null||subpage||busy||selecting||checking||!hasWindowFocus())return;
            checking=true;String previous=lastStamp;
            io.execute(()->{
                try{
                    String stamp=client.request("GET","changes",null,null).optString("stamp");
                    if(stamp.isEmpty()||previous.equals(stamp))return;
                    JSONObject result;
                    try(var index=new FileIndex(getApplicationContext(),client.scope())){result=index.refresh(client);}
                    runOnUiThread(()->{
                        if(client!=drive||subpage||busy||selecting||isDestroyed())return;
                        lastStamp=stamp;snapshot=result;
                        int pos=files.getFirstVisiblePosition();render();files.setSelection(pos);
                    });
                }catch(Exception ignored){}finally{updates.post(()->checking=false);}
            });
        }
    };
    @Override protected void onStart(){super.onStart();updates.postDelayed(checkChanges,8000);}
    @Override protected void onStop(){updates.removeCallbacks(checkChanges);super.onStop();}
    void refresh(){work(()->load(drive));}
    void load(Drive client)throws Exception{
        JSONObject data;
        try(var index=new FileIndex(getApplicationContext(),client.scope())){data=index.refresh(client);}
        runOnUiThread(()->{if(drive==client){snapshot=data;home();receiveShared();}});
    }
    void render(){
        if(snapshot==null)return;
        visible.clear();var names=new ArrayList<String>();var rows=snapshot.optJSONArray(section==3?"trash":"entries");
        for(int i=0;rows!=null&&i<rows.length();i++){
            var row=rows.optJSONObject(i);String path=row.optString("path"),name=row.optString("name");
            if(!name.toLowerCase(Locale.ROOT).contains(query.toLowerCase(Locale.ROOT)))continue;
            if(section==0&&query.isEmpty()&&!path.substring(0,Math.max(0,path.lastIndexOf('/'))).equals(folder))continue;
            if(section==1&&(row.optBoolean("dir")||!name.matches("(?i).*\\.(jpg|jpeg|png|gif|heic|webp|mov|mp4)$")))continue;
            if(section==2&&!row.optBoolean("star"))continue;
            if(section==4&&row.optLong("recent")==0)continue;
            if(kind!=0&&category(row)!=kind)continue;
            visible.add(row);names.add((row.optBoolean("dir")?"▣  ":"")+(row.optBoolean("star")?"★  ":"")+name);
        }
        visible.sort((x,y)->{
            if(section==1&&order==0)return Long.compare(photoTime(y),photoTime(x));
            if(section==4)return Long.compare(y.optLong("recent"),x.optLong("recent"));
            if(x.optBoolean("dir")!=y.optBoolean("dir"))return x.optBoolean("dir")?-1:1;
            if(order==1)return x.optString("name").compareToIgnoreCase(y.optString("name"));
            String field=order==2?"size":"time";return Long.compare(y.optLong(field),x.optLong(field));
        });
        empty.setText(!query.isEmpty()||kind!=0?"没有符合条件的文件":new String[]{"文件夹为空","暂无照片或视频","暂无收藏","回收站为空","暂无最近使用的文件"}[section]);
        files.setAdapter(new FileAdapter());
        message(snapshot.optString("user")+"  ·  "+names.size()+" 项   "+(selecting?"已选 "+selected.size():drive.server));
    }
    void edit(JSONObject item){
        EditText name=field("名称",false);if(item!=null)name.setText(item.optString("name"));
        new AlertDialog.Builder(this).setTitle(item==null?"新建目录":"重命名").setView(name).setNegativeButton("取消",null)
            .setPositiveButton("保存",(d,n)->act(item==null?"mkdir":"rename",item,name.getText().toString())).show();
    }
    void act(String op,JSONObject row,String value){
        work(()->{JSONArray paths=new JSONArray();if(row!=null)paths.put(row.getString(section==3?"id":"path"));
            drive.post("action",new JSONObject().put("op",op).put("paths",paths).put("name",value).put("target",folder));load(drive);});
    }
    void options(JSONObject row){
        var choices=new LinkedHashMap<String,Runnable>();boolean write=snapshot.optBoolean("write");
        if(section==3){
            if(write){choices.put("恢复",()->act("restore",row,""));choices.put("永久删除",()->confirm("永久删除后无法恢复，继续？",()->act("purge",row,"")));}
        }else{
            if(!row.optBoolean("dir")){
                choices.put("预览",()->preview(row));choices.put("保存到离线",()->offline(row));
                choices.put("历史版本",()->versions(row));
                if(write){
                    choices.put("生成限时分享",()->share(row));
                    if(drive.server.startsWith("https://"))choices.put("复制到保险箱",()->vault(row));
                    if(row.optString("name").toLowerCase(Locale.ROOT).endsWith(".zip"))choices.put("解压到当前目录",()->work(()->{drive.post("extract?name="+Uri.encode(row.getString("path")),new JSONObject());load(drive);}));
                }
            }
            if(row.optBoolean("dir"))choices.put("离线保存目录",()->confirm("下载目录中的全部文件到离线空间？",()->offline(row)));
            if(write){choices.put("移动",()->destination("move",row));choices.put("复制",()->destination("copy",row));}
            choices.put("下载到手机",()->{saving=row;boolean zip=row.optBoolean("dir");
                startActivityForResult(new Intent(Intent.ACTION_CREATE_DOCUMENT).addCategory(Intent.CATEGORY_OPENABLE).setType(zip?"application/zip":"application/octet-stream").putExtra(Intent.EXTRA_TITLE,row.optString("name")+(zip?".zip":"")),2);});
            choices.put(row.optBoolean("star")?"取消收藏":"收藏",()->act("star",row,""));
            if(write){choices.put("重命名",()->edit(row));choices.put("移入回收站",()->confirm("确认移入回收站？",()->act("trash",row,"")));}
        }
        String[] labels=choices.keySet().toArray(new String[0]);
        new AlertDialog.Builder(this).setTitle(row.optString("name")).setItems(labels,(d,i)->choices.get(labels[i]).run()).setNegativeButton("关闭",null).show();
    }
    void pick(boolean media){
        Intent intent=new Intent(Intent.ACTION_OPEN_DOCUMENT).addCategory(Intent.CATEGORY_OPENABLE).setType("*/*").putExtra(Intent.EXTRA_ALLOW_MULTIPLE,true);
        if(media)intent.putExtra(Intent.EXTRA_MIME_TYPES,new String[]{"image/*","video/*"});
        startActivityForResult(intent,1);
    }
    @Override protected void onActivityResult(int code,int result,Intent intent){
        super.onActivityResult(code,result,intent);
        if(code==9){if(result==RESULT_OK)ready();else finish();return;}
        if(result!=RESULT_OK||intent==null||drive==null)return;
        if(code==11&&vaultId!=null){
            secretOutput=intent.getData();var key=field("请再次确认保险箱密码",true);
            new AlertDialog.Builder(this).setView(key).setPositiveButton("解密",(d,n)->vaultAction("read",key.getText().toString(),vaultId)).setNegativeButton("取消",null).show();return;
        }
        if(code==3){
            Uri tree=intent.getData();
            confirm("允许在 Wi-Fi 下每小时扫描所选目录并上传原件？",()->work(()->{
                getContentResolver().takePersistableUriPermission(tree,Intent.FLAG_GRANT_READ_URI_PERMISSION);
                String primary=prefs().getString("tree",tree.toString());
                var roots=new java.util.HashSet<>(prefs().getStringSet("backupRoots",java.util.Collections.singleton(primary)));
                roots.add(tree.toString());
                prefs().edit().putString("tree",primary).putStringSet("backupRoots",roots).commit();
                BackupJob.schedule(this,prefs().getBoolean("charging",false));BackupJob.scan(this,drive);load(drive);
            }));return;
        }
        if(code==2&&saving!=null&&intent.getData()!=null){
            work(()->{Transfers.queue(this,drive,intent.getData(),saving.getString("path"),"",true,saving.optBoolean("dir"));beginTransfers();});return;
        }
        if(code!=1)return;
        List<Uri> list=new ArrayList<>();ClipData clip=intent.getClipData();
        if(clip!=null){for(int i=0;i<clip.getItemCount();i++)list.add(clip.getItemAt(i).getUri());}
        else if(intent.getData()!=null)list.add(intent.getData());
        enqueue(list);
    }
    void enqueue(List<Uri> list){
        work(()->{
            for(Uri uri:list){
                String name=null;
                try(Cursor c=getContentResolver().query(uri,new String[]{OpenableColumns.DISPLAY_NAME},null,null,null)){
                    if(c!=null&&c.moveToFirst())name=c.getString(0);}
                if(name==null)throw new Exception("无法获取文件名");
                Transfers.queue(this,drive,uri,name,folder,false,false);
            }
            beginTransfers();
        });
    }
    @Override protected void onDestroy(){stopVideo();stopDiscovery();io.shutdownNow();thumbnails.shutdownNow();super.onDestroy();}

    SharedPreferences prefs(){return Transfers.prefs(this,owner);}
    int category(JSONObject row){
        if(row.optBoolean("dir"))return 5;
        String n=row.optString("name").toLowerCase(Locale.ROOT);
        if(n.matches(".*\\.(png|gif|jpe?g|webp|bmp|heic|avif)$"))return 1;
        if(n.matches(".*\\.(mov|mp4|mkv|m4v|webm)$"))return 2;
        if(n.matches(".*\\.(mp3|aac|wav|m4a|ogg|flac)$"))return 3;
        return 4;
    }
    class FileAdapter extends BaseAdapter {
        public int getCount(){return visible.size();}
        public JSONObject getItem(int i){return visible.get(i);}
        public long getItemId(int i){return i;}
        public View getView(int i,View recycled,ViewGroup parent){
            var row=getItem(i);String path=row.optString("path");boolean tile=grid||section==1;
            LinearLayout cell=box(!tile);cell.setPadding(dp(8),dp(8),dp(8),dp(8));int k=category(row);
            var icon=new ImageView(MainActivity.this);
            icon.setImageResource(k==5?android.R.drawable.ic_menu_agenda:k==1?android.R.drawable.ic_menu_gallery:k<=3?android.R.drawable.ic_media_play:android.R.drawable.ic_menu_save);
            icon.setColorFilter(BLUE);
            icon.setBackgroundColor(tint);icon.setScaleType(ImageView.ScaleType.CENTER_INSIDE);
            cell.addView(icon,new LinearLayout.LayoutParams(tile?-1:dp(44),dp(tile?104:44)));
            if(k==1&&section!=3){
                icon.setScaleType(ImageView.ScaleType.CENTER_CROP);
                String key=owner+path+row.optLong("time");Bitmap cached=pictures.get(key);
                if(cached!=null){icon.clearColorFilter();icon.setImageBitmap(cached);}
                else{
                    Drive client=drive;
                    thumbnails.submit(()->{
                        try{var b=client.bytes("file?name="+Uri.encode(path)+"&view&thumb",null);
                            Bitmap bitmap=BitmapFactory.decodeByteArray(b,0,b.length);
                            if(bitmap!=null){pictures.put(key,bitmap);runOnUiThread(()->{if(client==drive){icon.clearColorFilter();icon.setImageBitmap(bitmap);}});}
                        }catch(Exception ignored){}
                    });
                }
            }
            boolean checked=selected.contains(row.optString(section==3?"id":"path"));
            String label=(selecting?(checked?"☑ ":"☐ "):"")+(row.optBoolean("star")?"★ ":"")+row.optString("name");
            LinearLayout captions=box(false);var title=text(label,15);title.setSingleLine();title.setEllipsize(TextUtils.TruncateAt.MIDDLE);captions.addView(title);
            String date=android.text.format.DateFormat.format("yyyy-MM-dd",section==1?photoTime(row):row.optLong("time")).toString();
            var metadata=text((k==5?"目录":android.text.format.Formatter.formatShortFileSize(MainActivity.this,row.optLong("size")))+" · "+date,12);metadata.setSingleLine();metadata.setEllipsize(TextUtils.TruncateAt.END);captions.addView(metadata);
            cell.addView(captions);if(checked&&selecting)style(cell,dark?0xff2c456e:0xffdceaff);return cell;
        }
    }
    void menu(String title,LinkedHashMap<String,Runnable> actions){
        String[] labels=actions.keySet().toArray(new String[0]);
        new AlertDialog.Builder(this).setTitle(title).setItems(labels,(d,i)->actions.get(labels[i]).run()).setNegativeButton("关闭",null).show();
    }
    void choose(String title,String[] values,java.util.function.IntConsumer fn){
        new AlertDialog.Builder(this).setTitle(title).setItems(values,(d,i)->fn.accept(i)).show();
    }
    long photoTime(JSONObject row){return row.optLong("taken")>0?row.optLong("taken"):row.optLong("time");}
    void storageReport(){
        var p=page("空间与连接");
        p.addView(text(drive.server+" · "+(drive.server.startsWith("https:")?"HTTPS":"HTTP 未加密"),15));
        if(snapshot==null)return;
        var rows=snapshot.optJSONArray("entries");
        long[] sizes=new long[5];int[] counts=new int[5];
        for(int i=0;rows!=null&&i<rows.length();i++){
            var item=rows.optJSONObject(i);int type=category(item);if(type==5)continue;
            long size=item.optLong("size");counts[type]++;counts[0]++;sizes[type]+=size;sizes[0]+=size;
        }
        String[] labels={"网盘文件","照片","视频","音乐","文档与其他"};
        for(int i=0;i<5;i++){
            p.addView(text(labels[i]+" · "+counts[i]+" 项 · "+android.text.format.Formatter.formatFileSize(this,sizes[i]),16));
            if(i>0){
                var bar=new ProgressBar(this,null,android.R.attr.progressBarStyleHorizontal);
                bar.setProgress((int)(100.0*sizes[i]/Math.max(1,sizes[0])));p.addView(bar);
            }
        }
        p.addView(text("磁盘可用 "+android.text.format.Formatter.formatFileSize(this,snapshot.optLong("free")),16));
        p.addView(button("检测服务器",false,()->work(()->{
            long start=android.os.SystemClock.elapsedRealtime();
            int version=drive.request("GET","changes",null,null).getInt("protocol");
            String value="协议 "+version+" · "+(android.os.SystemClock.elapsedRealtime()-start)+" ms";
            runOnUiThread(()->p.addView(text(value,16)));
        })));
    }
    void more(){
        var m=new LinkedHashMap<String,Runnable>();
        m.put("传输中心",this::tasks);m.put("传输历史",()->records(false));m.put("离线文件",this::offlineList);
        if(snapshot!=null&&snapshot.optBoolean("write"))m.put("多选管理",()->{selected.clear();selecting=true;home();});
        m.put(grid?"列表显示":"网格显示",()->{grid=!grid;prefs().edit().putBoolean("grid",grid).apply();home();});
        m.put("排序",()->choose("排序",new String[]{"最新","名称","大小"},n->{order=n;render();}));
        m.put("筛选",()->choose("类型",new String[]{"全部","图片","视频","音频","文档与其他","目录"},n->{kind=n;render();}));
        m.put("照片整理",this::groups);m.put("我的分享",()->records(true));
        m.put("私密保险箱",()->vault(null));m.put("备份与设置",this::settings);
        m.put("空间与连接",this::storageReport);
        m.put("切换账号或服务器",this::accounts);
        menu("轻盘",m);
    }
    void destination(String op,JSONObject item){
        selected.remove("");if(item!=null){selected.clear();selected.add(item.optString("path"));}
        ArrayList<String> dirs=new ArrayList<>();dirs.add("根目录");
        JSONArray entries=snapshot.optJSONArray("entries");
        for(int i=0;i<entries.length();i++){JSONObject e=entries.optJSONObject(i);if(e.optBoolean("dir"))dirs.add(e.optString("path"));}
        choose("选择目标目录",dirs.toArray(new String[0]),i->batch(op,i==0?"":dirs.get(i)));
    }
    void batch(String op,String dir){
        if(selected.isEmpty())return;
        JSONArray paths=new JSONArray(selected);
        work(()->{drive.post("action",new JSONObject().put("op",op).put("paths",paths).put("target",dir));
            runOnUiThread(()->{selected.clear();selecting=false;});load(drive);});
    }
    LinearLayout pageHeader(String title,Runnable back){
        var bar=box(true);space(bar,8);
        var button=button("← 返回网盘",false,back);button.setPadding(dp(3),0,dp(3),0);fit(button,14);
        bar.addView(button,new LinearLayout.LayoutParams(dp(104),dp(48)));
        var label=text(title,18);label.setTypeface(Typeface.DEFAULT_BOLD);label.setSingleLine();label.setEllipsize(TextUtils.TruncateAt.MIDDLE);
        bar.addView(label,new LinearLayout.LayoutParams(0,-2,1));
        var params=new LinearLayout.LayoutParams(-1,-2);params.bottomMargin=dp(8);body.addView(bar,params);
        return bar;
    }
    LinearLayout page(String name){
        reset();columnLimit=640;subpage=true;
        pageHeader(name,()->{home();refresh();});
        ScrollView sc=new ScrollView(this);var p=box(false);space(p,8);sc.addView(p);body.addView(sc,new LinearLayout.LayoutParams(-1,0,1));return p;
    }
    void ready(){
        grid=prefs().getBoolean("grid",false);home();refresh();
        if(!Transfers.ids(this,owner).isEmpty())Transfers.start(this);
    }
    void beginTransfers(){
        runOnUiThread(()->{
            if(Build.VERSION.SDK_INT>=33&&checkSelfPermission("android.permission.POST_NOTIFICATIONS")!=0)
                requestPermissions(new String[]{"android.permission.POST_NOTIFICATIONS"},10);
            Transfers.start(this);tasks();
        });
    }
    void tasks(){
        var p=page("传输中心");var live=text("",14);live.setVisibility(View.GONE);p.addView(live);
        p.addView(button("刷新任务",false,this::tasks));
        Runnable ticker=new Runnable(){public void run(){if(live.isAttachedToWindow()){live.setText(Transfers.progress);live.setVisibility(Transfers.progress.isEmpty()?View.GONE:View.VISIBLE);live.postDelayed(this,700);}}};live.post(ticker);
        for(String id:Transfers.ids(this,owner)){
            try{
                var t=Transfers.read(this,owner,id);boolean active=t.getString("state").equals("排队中");
                p.addView(text((t.getBoolean("download")?"下载 · ":"上传 · ")+t.getString("name")+"\n"+t.getString("state"),15));
                var row=box(true);
                add(row,button(id.equals(prefs().getString("priority",""))?"取消置顶":"置顶",false,()->{
                    prefs().edit().putString("priority",id.equals(prefs().getString("priority",""))?"":id).apply();tasks();
                }));
                add(row,button(active?"暂停":"继续 / 重试",false,()->{try{Transfers.set(this,owner,id,active?"已暂停":"排队中");if(!active)Transfers.start(this);tasks();}catch(Exception e){message(e.getMessage());}}));
                add(row,button("取消",false,()->{try{Transfers.set(this,owner,id,null);tasks();}catch(Exception e){message(e.getMessage());}}));p.addView(row);
            }catch(Exception e){message(e.getMessage());}
        }
        if(Transfers.ids(this,owner).isEmpty())p.addView(text("暂无待传任务",15));
        p.addView(button("传输历史",false,()->records(false)));
    }
    void receiveShared(){
        Intent incoming=getIntent();if(incoming==null)return;
        String shortcut=incoming.getAction();
        if(shortcut!=null&&shortcut.startsWith(getPackageName()+".")){
            setIntent(new Intent());
            switch(shortcut.substring(getPackageName().length()+1)){
                case "tasks":tasks();return;
                case "offline":offlineList();return;
                case "album":section=1;home();return;
                case "upload":if(snapshot.optBoolean("write"))pick(false);return;
            }
        }
        ArrayList<Uri> list=new ArrayList<>();
        if(Intent.ACTION_SEND.equals(incoming.getAction())){
            Uri file=incoming.getParcelableExtra(Intent.EXTRA_STREAM);if(file!=null)list.add(file);
        }else if(Intent.ACTION_SEND_MULTIPLE.equals(incoming.getAction())){
            ArrayList<Uri> group=incoming.getParcelableArrayListExtra(Intent.EXTRA_STREAM);if(group!=null)list.addAll(group);
        }
        list.removeIf(uri->uri==null||!"content".equals(uri.getScheme()));
        setIntent(new Intent());
        if(!list.isEmpty()&&snapshot.optBoolean("write"))confirm("将 "+list.size()+" 个共享文件上传到 "+snapshot.optString("user")+" 的 /"+folder+"？",()->enqueue(list));
    }
    void explain(String name,String bodyText){
        var p=page(name);var t=text(bodyText,15);t.setTextIsSelectable(true);p.addView(t);
    }
    void groups(){
        work(()->{
            JSONObject g=drive.request("GET","photos",null,null);StringBuilder out=new StringBuilder();
            for(String k:new String[]{"duplicates","similar","places"}){
                out.append(k.equals("places")?"拍摄区域":k.equals("similar")?"相似候选":"完全重复").append("\n");
                JSONArray arr=g.getJSONArray(k);
                for(int i=0;i<arr.length();i++){
                    JSONArray group=arr.getJSONArray(i);
                    for(int j=0;j<group.length();j++){
                        if(j>0)out.append(" · ");
                        JSONArray nested=group.optJSONArray(j);
                        if(nested==null)out.append(group.optString(j));else for(int n=0;n<nested.length();n++)out.append(n==0?"":"、").append(nested.optString(n));
                    }
                    out.append("\n");
                }
                if(arr.length()==0)out.append("暂无数据\n");
                out.append("\n");
            }runOnUiThread(()->explain("照片整理",out.toString()));
        });
    }
    void share(JSONObject row){
        var panel=page("生成限时分享");
        var pin=field("六位数字提取码（可选）",true);
        var max=field("下载次数上限（留空不限）",false);
        max.setInputType(android.text.InputType.TYPE_CLASS_NUMBER);
        panel.addView(pin);panel.addView(max);
        panel.addView(button("选择有效期并分享",true,()->{
        String key=pin.getText().toString(),limit=max.getText().toString();
        if(!key.isEmpty()&&!key.matches("[0-9]{6}")){message("请输入六位数字提取码");return;}
        if(!limit.isEmpty()&&(!limit.matches("[1-9][0-9]{0,4}")||Integer.parseInt(limit)>10000)){message("次数范围 1 至 10000");return;}
        choose("分享有效期",new String[]{"1 小时","24 小时","7 天"},i->work(()->{
            String link=drive.post(key.isEmpty()&&limit.isEmpty()?"share":"share/limited",new JSONObject().put("op","create").put("p",row.getString("path")).put("pin",key).put("maximum",limit.isEmpty()?0:Integer.parseInt(limit)).put("hours",new int[]{1,24,168}[i])).getString("link");
            runOnUiThread(()->startActivity(Intent.createChooser(new Intent(Intent.ACTION_SEND).setType("text/plain").putExtra(Intent.EXTRA_TEXT,link),"局域网分享")));
        }));
        }));
    }
    void records(boolean shares){
        work(()->{
            JSONArray rows=shares?new JSONArray(new String(drive.bytes("share",new JSONObject().put("op","list")),java.nio.charset.StandardCharsets.UTF_8)):drive.list("history");
            runOnUiThread(()->{
                var p=page(shares?"我的分享":"传输历史");
                if(rows.length()==0)p.addView(text("暂无记录",15));
                for(int i=0;i<rows.length();i++){
                    JSONObject r=rows.optJSONObject(i);String date=android.text.format.DateFormat.format("yyyy-MM-dd HH:mm",r.optLong(shares?"expires":"time")).toString();
                    p.addView(text(shares?r.optString("p")+" · 到期 "+date+" · 下载 "+r.optInt("downloads")+(r.optInt("maximum")>0?"/"+r.optInt("maximum"):"")+(r.optBoolean("locked")?" · 需提取码":""):date+" · "+r.optString("event")+" · "+r.optString("path"),14));
                    if(shares)p.addView(button("撤销链接",false,()->confirm("确认撤销？",()->work(()->{
                        drive.bytes("share",new JSONObject().put("op","cancel").put("id",r.getString("id")));message("链接已撤销");
                    }))));
                }
            });
        });
    }
    void versions(JSONObject file){
        String q="?name="+Uri.encode(file.optString("path"));
        work(()->{
            var data=drive.request("GET","details"+q,null,null);var rows=data.getJSONArray("versions");
            runOnUiThread(()->{
                var p=page("历史版本");p.addView(text("SHA-256 · "+data.optString("hash"),13));
                if(!snapshot.optBoolean("write"))return;
                p.addView(button("保存版本",true,()->version(q,"save","")));
                for(int i=0;i<rows.length();i++){
                    var item=rows.optJSONObject(i);String id=item.optString("id");p.addView(text(android.text.format.DateFormat.format("yyyy-MM-dd HH:mm",item.optLong("time")).toString(),15));
                    p.addView(button("恢复版本",false,()->confirm("回滚到此版本？",()->version(q,"restore",id))));
                    p.addView(button("永久删除版本",false,()->confirm("永久删除此版本？",()->version(q,"delete",id))));
                }
            });
        });
    }
    void version(String q,String op,String id){
        work(()->{drive.post("version"+q,new JSONObject().put("op",op).put("id",id));load(drive);});
    }
    void vault(JSONObject row){
        if(!drive.server.startsWith("https://")){message("保险箱仅支持 HTTPS");return;}
        var pass=field("保险箱独立密码",true);
        var builder=new AlertDialog.Builder(this).setTitle("私密保险箱").setView(pass).setNegativeButton("取消",null)
        .setPositiveButton(row==null?"解锁":"加密保存",(d,n)->vaultAction(row==null?"list":"seal",pass.getText().toString(),row==null?"":row.optString("path")));
        if(row==null&&snapshot.optBoolean("write"))builder.setNeutralButton("首次创建",(d,n)->vaultAction("init",pass.getText().toString(),""));
        builder.show();
    }
    void vaultAction(String op,String password,String value){
        work(()->{
            var payload=new JSONObject().put("op",op).put("password",password).put("id",value).put("p",value);
            if(op.equals("read")){
                var uri=secretOutput;
                if(uri==null)return;
                byte[] plain=drive.bytes("vault",payload);
                try(OutputStream out=getContentResolver().openOutputStream(uri,"wt")){out.write(plain);}finally{Arrays.fill(plain,(byte)0);}
                message("已解密导出");return;
            }
            drive.bytes("vault",payload);
            var rows=new JSONArray(new String(drive.bytes("vault",new JSONObject().put("op","list").put("password",password)),java.nio.charset.StandardCharsets.UTF_8));
            runOnUiThread(()->{
                var p=page("保险箱 · 返回即锁定");
                for(int i=0;i<rows.length();i++){
                    var item=rows.optJSONObject(i);String id=item.optString("id");
                    p.addView(button("解密另存为 · "+item.optString("name"),false,()->{
                        vaultId=id;
                        startActivityForResult(new Intent(Intent.ACTION_CREATE_DOCUMENT).addCategory(Intent.CATEGORY_OPENABLE).setType("application/octet-stream").putExtra(Intent.EXTRA_TITLE,item.optString("name")),11);
                    }));
                    if(snapshot.optBoolean("write"))p.addView(button("移除",false,()->confirm("永久删除加密副本？",()->vaultAction("remove",password,id))));
                }
            });
        });
    }
    private String vaultId;
    private Uri secretOutput;


    void preview(JSONObject item){
        String path=item.optString("path");
        work(()->{
            drive.post("action",new JSONObject().put("op","recent").put("paths",new JSONArray().put(path)));
            if(category(item)==2||category(item)==3){
                Drive client=drive;
                String ticket="";
                try{ticket=client.post("stream",new JSONObject().put("path",path)).optString("ticket");}catch(IOException ignored){}
                if(client!=drive)return;
                if(ticket.matches("[A-F0-9]{64}")){
                    String url=client.server+"/stream/"+ticket+"?view=1";
                    runOnUiThread(()->{if(client==drive)display(null,item.optString("name"),category(item),path,url);});
                    return;
                }
            }
            if(category(item)==4&&!path.toLowerCase(Locale.ROOT).endsWith(".pdf")){
                if(path.toLowerCase(Locale.ROOT).endsWith(".zip")){
                    File file=drive.fetch(this,path,false,this::message);
                    StringBuilder out=new StringBuilder();
                    try(var zip=new java.util.zip.ZipFile(file)){
                        var it=zip.entries();int n=0;
                        while(it.hasMoreElements()&&n++<5000)out.append(it.nextElement().getName()).append('\n');
                    }
                    runOnUiThread(()->explain(item.optString("name"),out.toString()));
                }else{
                    String value=drive.request("GET","document?name="+Uri.encode(path),null,null).getString("text");
                    runOnUiThread(()->explain(item.optString("name"),value));
                }return;
            }
            File file=drive.fetch(this,path,false,this::message);
            runOnUiThread(()->display(file,item.optString("name"),category(item),path));
        });
    }
    VideoView video;String playback;
    private android.media.MediaPlayer audio;
    String elapsed(int ms){return String.format(Locale.ROOT,"%02d:%02d",ms/60000,ms/1000%60);}
    void audioPlayer(String source,String path){
        playback="position-"+path;
        columnLimit=620;
        var sc=new ScrollView(this);body.addView(sc,new LinearLayout.LayoutParams(-1,0,1));
        var panel=box(false);panel.setPadding(dp(16),dp(12),dp(16),dp(18));style(panel,surface);space(panel,8);sc.addView(panel);
        if(getResources().getConfiguration().screenHeightDp>=480){
            var badge=new ImageView(this);badge.setImageResource(android.R.drawable.ic_lock_silent_mode_off);badge.setColorFilter(BLUE);badge.setScaleType(ImageView.ScaleType.FIT_CENTER);
            badge.setPadding(dp(32),dp(32),dp(32),dp(32));style(badge,tint);panel.addView(badge,new LinearLayout.LayoutParams(-1,dp(140)));
        }
        var slider=new SeekBar(this);slider.setContentDescription("播放进度");panel.addView(slider);
        var clock=text("准备音频…",14);clock.setGravity(Gravity.CENTER);panel.addView(clock);
        var row=box(true);panel.addView(row);
        var player=new android.media.MediaPlayer();audio=player;
        var toggle=button("播放",true,()->{});add(row,toggle);toggle.setEnabled(false);
        var speed=button("播放速度",false,()->choose("播放速度",new String[]{"0.5×","1×","1.5×","2×"},i->{
            if(audio!=player)return;
            try{boolean running=player.isPlaying();player.setPlaybackParams(player.getPlaybackParams().setSpeed((i+1)*0.5f));if(!running)player.pause();}
            catch(Exception ex){message("不支持此速度");}
        }));add(row,speed);speed.setEnabled(false);
        player.setOnPreparedListener(mp->{
            if(audio!=mp)return;
            slider.setMax(mp.getDuration());mp.seekTo(prefs().getInt(playback,0));mp.start();
            toggle.setText("暂停");toggle.setEnabled(true);speed.setEnabled(true);
            toggle.setOnClickListener(v->{if(mp.isPlaying()){mp.pause();toggle.setText("播放");}else{mp.start();toggle.setText("暂停");}});
            slider.setOnSeekBarChangeListener(new SeekBar.OnSeekBarChangeListener(){
                public void onProgressChanged(SeekBar s,int value,boolean user){if(user&&audio==mp)mp.seekTo(value);}
                public void onStartTrackingTouch(SeekBar s){}
                public void onStopTrackingTouch(SeekBar s){}
            });
            clock.post(new Runnable(){public void run(){
                if(audio!=mp)return;
                int pos=mp.getCurrentPosition();if(!slider.isPressed())slider.setProgress(pos);
                clock.setText(elapsed(pos)+" / "+elapsed(mp.getDuration()));clock.postDelayed(this,400);
            }});
        });
        player.setOnCompletionListener(mp->{mp.seekTo(0);toggle.setText("播放");});
        player.setOnErrorListener((mp,what,extra)->{stopVideo();message("无法播放此音频");return true;});
        try{player.setDataSource(source);player.prepareAsync();}
        catch(Exception e){stopVideo();message("无法播放此音频");}
    }
    void stopVideo(){
        if(audio!=null){
            try{prefs().edit().putInt(playback,audio.getCurrentPosition()).apply();}catch(IllegalStateException ignored){}
            audio.release();audio=null;
        }
        if(video!=null){prefs().edit().putInt(playback,video.getCurrentPosition()).apply();video.stopPlayback();video=null;}}
    void display(File file,String name,int k,String path){display(file,name,k,path,file.getAbsolutePath());}
    void display(File file,String name,int k,String path,String source){
        stopVideo();reset();subpage=true;
        var bar=pageHeader(name,this::home);
        if(k==1){
            var image=new ImageView(this);
            var opts=new BitmapFactory.Options();opts.inJustDecodeBounds=true;BitmapFactory.decodeFile(file.getPath(),opts);
            opts.inJustDecodeBounds=false;opts.inSampleSize=1;
            while(Math.max(opts.outWidth,opts.outHeight)/opts.inSampleSize>2400)opts.inSampleSize*=2;
            var bitmap=BitmapFactory.decodeFile(file.getPath(),opts);
            if(bitmap==null){message("当前设备无法读取此格式");return;}
            image.setImageBitmap(bitmap);image.setScaleType(ImageView.ScaleType.FIT_CENTER);
            var zoom=new ScaleGestureDetector(this,new ScaleGestureDetector.SimpleOnScaleGestureListener(){
                public boolean onScale(ScaleGestureDetector d){float scale=Math.min(5,Math.max(1,image.getScaleX()*d.getScaleFactor()));image.setScaleX(scale);image.setScaleY(scale);return true;}});
            var swipe=new GestureDetector(this,new GestureDetector.SimpleOnGestureListener(){
                public boolean onDown(MotionEvent event){return true;}
                public boolean onDoubleTap(MotionEvent event){image.setScaleX(1);image.setScaleY(1);return true;}
                public boolean onFling(MotionEvent from,MotionEvent to,float vx,float vy){
                    if(from==null||Math.abs(vx)<Math.abs(vy)||image.getScaleX()>1)return false;
                    List<JSONObject> photos=new ArrayList<>();for(var obj:visible)if(category(obj)==1)photos.add(obj);
                    for(int i=0;i<photos.size();i++)if(path.equals(photos.get(i).optString("path"))){
                        int j=i+(vx<0?1:-1);if(j>=0&&j<photos.size())preview(photos.get(j));break;}return true;
                }
            });
            image.setOnTouchListener((v,e)->{zoom.onTouchEvent(e);if(!zoom.isInProgress())swipe.onTouchEvent(e);return true;});
            body.addView(image,new LinearLayout.LayoutParams(-1,0,1));
        }else if(k==3){audioPlayer(source,path);
        }else if(k==2){
            playback="position-"+path;video=new VideoView(this);
            var controller=new MediaController(this);controller.setAnchorView(video);video.setMediaController(controller);
            video.setOnPreparedListener(mp->{mp.seekTo(prefs().getInt(playback,0));mp.start();
                bar.addView(button("播放速度",false,()->choose("播放速度",new String[]{"0.5×","1×","1.5×","2×"},n->{
                    try{mp.setPlaybackParams(mp.getPlaybackParams().setSpeed((n+1)*0.5f));}catch(Exception ex){message("不支持此速度");}
                })));});
            var frame=new FrameLayout(this);frame.setBackgroundColor(Color.BLACK);
            frame.addView(video,new FrameLayout.LayoutParams(-1,-1,Gravity.CENTER));
            body.addView(frame,new LinearLayout.LayoutParams(-1,0,1));video.setVideoPath(source);
        }else if(name.toLowerCase(Locale.ROOT).endsWith(".pdf")){
            var image=new ImageView(this);image.setAdjustViewBounds(true);
            var paper=new ScrollView(this);paper.addView(image,new ScrollView.LayoutParams(-1,-2));
            var nav=box(true);int[] index={0};
            var counter=text("",14);counter.setGravity(Gravity.CENTER);
            var previous=button("上一页",false,()->{});var next=button("下一页",false,()->{});
            Runnable render=()->{try(var desc=android.os.ParcelFileDescriptor.open(file,android.os.ParcelFileDescriptor.MODE_READ_ONLY);var pdf=new android.graphics.pdf.PdfRenderer(desc)){
                index[0]=Math.min(pdf.getPageCount()-1,Math.max(index[0],0));try(var page=pdf.openPage(index[0])){
                    float scale=2000f/Math.max(page.getWidth(),page.getHeight());
                    var b=Bitmap.createBitmap(Math.max(1,(int)(page.getWidth()*scale)),Math.max(1,(int)(page.getHeight()*scale)),Bitmap.Config.ARGB_8888);
                    b.eraseColor(Color.WHITE);page.render(b,null,null,android.graphics.pdf.PdfRenderer.Page.RENDER_MODE_FOR_DISPLAY);
                    image.setImageBitmap(b);paper.scrollTo(0,0);counter.setText((index[0]+1)+" / "+pdf.getPageCount());
                    previous.setEnabled(index[0]>0);next.setEnabled(index[0]+1<pdf.getPageCount());
                    previous.setAlpha(previous.isEnabled()?1f:0.55f);next.setAlpha(next.isEnabled()?1f:0.55f);}
            }catch(Exception ex){message(ex.getMessage());}};
            previous.setOnClickListener(v->{index[0]--;render.run();});next.setOnClickListener(v->{index[0]++;render.run();});
            add(nav,previous);add(nav,counter);add(nav,next);
            body.addView(paper,new LinearLayout.LayoutParams(-1,0,1));body.addView(nav);render.run();
        }else message("请在文件管理器中查看已下载的文件");
    }
    void offline(JSONObject row){
        JSONArray entries=snapshot.optJSONArray("entries");
        work(()->{
            int count=0;
            String prefix=row.getString("path")+"/";
            for(int i=0;i<(row.optBoolean("dir")?entries.length():1);i++){
                var item=row.optBoolean("dir")?entries.getJSONObject(i):row;
                String path=item.getString("path");
                if(item.optBoolean("dir")||item!=row&&!path.startsWith(prefix))continue;
                File src=drive.fetch(this,path,false,this::message);
                drive.verifyCopy(src,path);
                File dst=new File(drive.offline(this),Drive.hash(path).substring(0,8)+"-"+new File(item.getString("name")).getName());
                File temp=File.createTempFile("offline-",".tmp",dst.getParentFile());
                try{
                    java.nio.file.Files.copy(src.toPath(),temp.toPath(),java.nio.file.StandardCopyOption.REPLACE_EXISTING);
                    java.nio.file.Files.move(temp.toPath(),dst.toPath(),java.nio.file.StandardCopyOption.ATOMIC_MOVE,java.nio.file.StandardCopyOption.REPLACE_EXISTING);
                }finally{temp.delete();}
                count++;
            }
            OfflineProvider.changed(this);
            message(row.optBoolean("dir")?"已保存到离线文件 · "+count+" 项":"已保存到离线文件");
        });
    }
    void offlineList(){
        var p=page("离线文件");
        try{
            File[] entries=drive.offline(this).listFiles();if(entries==null||entries.length==0){p.addView(text("暂无离线文件，选择网盘文件后点“保存到离线”",15));return;}
            for(File file:entries){
                String name=file.getName();JSONObject row=new JSONObject().put("name",name);
                String displayName=name.replaceFirst("^[A-Za-z0-9_-]{8}-","");
                p.addView(button(displayName,false,()->display(file,displayName,category(row),name)));
                p.addView(button("移除离线副本",false,()->confirm("仅移除本机副本？",()->{file.delete();OfflineProvider.changed(this);offlineList();})));
            }
        }catch(Exception e){message(e.getMessage());}
    }
    void accounts(){
        if(!Transfers.ids(this,owner).isEmpty()||!prefs().getString("tree","").isEmpty()){message("请先清空待传任务并停止自动备份");return;}
        var cards=getSharedPreferences("cards",0);var session=getSharedPreferences("drive",0);
        try{
            cards.edit().putString(owner,new JSONObject().put("label",drive.server+" · "+(snapshot==null?"设备":snapshot.optString("user")))
                .put("iv",session.getString("iv","")).put("secret",session.getString("secret","")).toString()).commit();
            var options=new LinkedHashMap<String,Runnable>();
            options.put("连接新账号",()->{session.edit().clear().commit();OfflineProvider.changed(this);recreate();});
            for(var pair:cards.getAll().entrySet()){
                var card=new JSONObject((String)pair.getValue());String key=pair.getKey();
                options.put(card.getString("label")+" · "+key.substring(0,5),()->{
                    session.edit().putString("iv",card.optString("iv")).putString("secret",card.optString("secret")).commit();OfflineProvider.changed(this);recreate();
                });
            }
            menu("切换连接",options);
        }catch(Exception e){message(e.getMessage());}
    }
    void unlock(){
        if(!prefs().getBoolean("lock",false)){ready();return;}
        getWindow().addFlags(android.view.WindowManager.LayoutParams.FLAG_SECURE);
        reset();body.addView(button("验证身份",true,this::authenticate));authenticate();
    }
    void authenticate(){
        if(Build.VERSION.SDK_INT>=30){
            var b=new android.hardware.biometrics.BiometricPrompt.Builder(this).setTitle("验证身份以打开轻盘")
                .setAllowedAuthenticators(android.hardware.biometrics.BiometricManager.Authenticators.BIOMETRIC_STRONG|android.hardware.biometrics.BiometricManager.Authenticators.DEVICE_CREDENTIAL).build();
            b.authenticate(new android.os.CancellationSignal(),getMainExecutor(),new android.hardware.biometrics.BiometricPrompt.AuthenticationCallback(){
                public void onAuthenticationSucceeded(android.hardware.biometrics.BiometricPrompt.AuthenticationResult r){ready();}
                public void onAuthenticationError(int n,CharSequence err){message(err.toString());}
            });
        }else{
            Intent prompt=getSystemService(KeyguardManager.class).createConfirmDeviceCredentialIntent("轻盘","验证身份");
            if(prompt!=null)startActivityForResult(prompt,9);
        }
    }
    void backupRules(){
        var p=page("备份规则与目录");
        if(prefs().contains("tree"))for(String uri:prefs().getStringSet("backupRoots",java.util.Collections.singleton(prefs().getString("tree",""))))
            p.addView(text(Uri.decode(Uri.parse(uri).getLastPathSegment()),14));
        p.addView(text("再次选择目录会追加。停止备份可清空目录。",14));
        var from=field("开始小时",false);var to=field("结束小时",false);
        from.setText(""+prefs().getInt("startHour",0));to.setText(""+prefs().getInt("endHour",0));
        p.addView(text("允许开始扫描的时段（0–23，可跨夜，相同为全天）",15));p.addView(from);p.addView(to);
        var size=field("最大 MiB",false);size.setText(""+prefs().getLong("backupMiB",0));
        p.addView(text("单个文件大小上限（MiB，0 不限）",15));p.addView(size);
        var exclude=field("排除扩展名，例如 tmp,zip",false);
        exclude.setText(String.join(",",prefs().getStringSet("excluded",java.util.Collections.emptySet())));
        p.addView(exclude);
        p.addView(button("保存规则",true,()->{
            try{
                int a=Integer.parseInt(from.getText().toString()),b=Integer.parseInt(to.getText().toString()),m=Integer.parseInt(size.getText().toString());
                if(a<0||a>23||b<0||b>23||m<0)throw new NumberFormatException();
                var extensions=new java.util.HashSet<String>();
                for(String ext:exclude.getText().toString().toLowerCase(Locale.ROOT).split("[,，]")){
                    String cleaned=ext.trim().replace(".","");if(!cleaned.isEmpty())extensions.add(cleaned);
                }
                prefs().edit().putInt("startHour",a).putInt("endHour",b).putLong("backupMiB",m).putStringSet("excluded",extensions).apply();
                settings();
            }catch(NumberFormatException e){message("请检查小时和大小上限");}
        }));
    }
    void settings(){
        var p=page("备份与设置");
        p.addView(text("Wi-Fi 增量备份 · "+(prefs().contains("tree")?"已启用":"未启用"),16));
        if(snapshot!=null&&snapshot.optBoolean("write")){
            p.addView(button("选择备份目录",false,()->startActivityForResult(new Intent(Intent.ACTION_OPEN_DOCUMENT_TREE),3)));
            p.addView(button("备份规则与目录",false,this::backupRules));
            CheckBox power=new CheckBox(this);power.setText("仅在充电时备份");power.setChecked(prefs().getBoolean("charging",false));
            power.setOnCheckedChangeListener((v,value)->{prefs().edit().putBoolean("charging",value).apply();if(prefs().contains("tree"))BackupJob.schedule(this,value);});p.addView(power);
            if(prefs().contains("tree")){
                p.addView(button("立即备份",false,()->work(()->{BackupJob.scan(this,drive);load(drive);})));
                p.addView(button("停止自动备份",false,()->{prefs().edit().remove("tree").remove("backupRoots").commit();getSystemService(JobScheduler.class).cancel(8789);settings();}));
            }
        }
        p.addView(button("传输限速 · "+prefs().getInt("limit",0)+" KiB/s",false,()->choose("每任务限速",new String[]{"不限","512 KiB/s","1 MiB/s","2 MiB/s","4 MiB/s"},i->{prefs().edit().putInt("limit",new int[]{0,512,1024,2048,4096}[i]).apply();settings();})));
        p.addView(button("清理缓存",false,()->{
            if(!Transfers.ids(this,owner).isEmpty()){message("请先完成传输");return;}
            pictures.evictAll();File[] files=new File(getCacheDir(),owner).listFiles();if(files!=null)for(File f:files)if(f.isFile())f.delete();message("已清理预览缓存");
        }));
        CheckBox publish=new CheckBox(this);
        publish.setText("在系统文件选择器中显示离线文件（只读）");
        publish.setChecked(prefs().getBoolean("publishOffline",false)&&!prefs().getBoolean("lock",false));
        publish.setEnabled(!prefs().getBoolean("lock",false));
        publish.setOnCheckedChangeListener((v,on)->{
            prefs().edit().putBoolean("publishOffline",on).apply();OfflineProvider.changed(this);
        });
        CheckBox secure=new CheckBox(this);secure.setChecked(prefs().getBoolean("lock",false));secure.setText("启动时验证系统身份");
        secure.setOnCheckedChangeListener((v,on)->{if(on&&!getSystemService(KeyguardManager.class).isDeviceSecure()){message("请先设置系统锁屏密码");secure.setChecked(false);return;}prefs().edit().putBoolean("lock",on).apply();
            if(on)publish.setChecked(false);
            publish.setEnabled(!on);OfflineProvider.changed(this);
            if(on)getWindow().addFlags(android.view.WindowManager.LayoutParams.FLAG_SECURE);
            else getWindow().clearFlags(android.view.WindowManager.LayoutParams.FLAG_SECURE);});p.addView(secure);p.addView(publish);
    }
}

