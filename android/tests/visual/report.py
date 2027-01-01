"""Build the local visual report and optionally include the signed client smoke test."""
from pathlib import Path
import re
from zipfile import ZipFile, ZIP_DEFLATED
import json
root=Path(__file__).resolve().parents[3]/'dist'/'android-visual'
profiles={'phone':'标准手机','small':'小屏手机','dark':'深色模式','tablet':'平板','landscape':'横屏','largeText':'大字体'}
labels='登录 账号登录 文件 分类 搜索无结果 更多 备份与设置 传输中心 离线空页面 新建目录 重命名 文件菜单 目录菜单 目标目录 限时分享 传输历史 我的分享 历史版本 照片整理 保险箱解锁 保险箱内容 账号切换 离线文件 回收站菜单 待传任务 排序 筛选 网格 多选 断开确认 限速 删除确认 已开启备份 子目录 系统文件选择 系统媒体选择 系统目录选择 加密保存 播放倍速 PDF翻页 下载位置 接收分享 应用锁'.split()
media=['图片','文档','PDF','ZIP','视频','音频']
def name(p):
 if p.stem.startswith('preview'):return media[int(p.stem[7:])-1]+'预览'
 if p.stem.startswith('04-'):return p.stem[3:]
 return labels[int(p.stem[:2])-1]
items=[]
notes={}
if (root/'client'/'test.log').is_file():profiles['client']='安装包实测'
for profile,title in profiles.items():
 folder=root/profile
 if not folder.exists():continue
 log=(folder/'test.log').read_text(encoding='utf-8-sig')
 result=re.search(r'result=PASS (\d+)',log)
 assert result,profile
 shots=[p for p in folder.glob('*.png') if p.stem!='failed']
 assert len(shots)==int(result[1]),(profile,len(shots),result[1])
 warnings=folder/'layout.txt'
 notes[title]=warnings.read_text(encoding='utf-8') if warnings.exists() else ''
 for p in sorted(folder.glob('*.png')):
  if p.stem=='failed':continue
  prior=root/'before'/profile/p.name
  items.append([title,name(p),p.relative_to(root).as_posix(),prior.relative_to(root).as_posix() if prior.exists() else ''])
html="""<!doctype html><html lang=zh-CN><meta charset=utf-8><title>轻盘 · Android 截图验收</title>
<style>body{font:16px system-ui;background:#f1f5fa;color:#142846;margin:3vw}h1{font-size:28px}p{color:#526582}button,select{background:white;border:1px solid #bac8df;padding:9px 16px;border-radius:9px;font:inherit}main{display:grid;grid-template-columns:repeat(auto-fill,minmax(260px,1fr));gap:20px;margin-top:20px}article{background:white;border-radius:16px;padding:14px}img{width:100%;display:block;border-radius:8px;margin:12px 0}a{color:#2659d8}nav{position:sticky;top:0;background:#f1f5fa;padding:10px 0}small{color:#546989}</style>
<h1>轻盘 · Android 视觉测试</h1><p>Android 15 官方模拟器 · 独立测试数据 · 点击截图查看原图</p><p>本次检查覆盖登录、文件管理、预览、备份和系统选择器。主流程使用模拟接口，安装包实测使用本机临时服务。</p>
<nav><select id=profile></select> <span id=count></span> <label><input type=checkbox id=compare>显示修改前的截图</label></nav><pre id=notes></pre><main></main>
<script>const data=DATA,notes=NOTES;
const compare=document.querySelector('#compare');
const pick=document.querySelector('select');
for(const s of new Set(data.map(x=>x[0])))pick.add(new Option(s,s));
function render(){const rows=data.filter(x=>x[0]==pick.value&&(!compare.checked||x[3]));document.querySelector('#notes').textContent=notes[pick.value]||'';document.querySelector('#count').textContent=rows.length+' 个画面';document.querySelector('main').innerHTML=rows.map(([title,label,file,before])=>'<article><b>'+label+'</b><a target="_blank" href="'+(compare.checked?before:file)+'"><img loading="lazy" src="'+(compare.checked?before:file)+'"></a>'+(before&&!compare.checked?'<a target="_blank" href="'+before+'">查看修改前</a>':'')+'</article>').join('')}
pick.onchange=()=>{compare.checked=false;render()};compare.onchange=render;render()</script></html>""".replace('DATA',json.dumps(items,ensure_ascii=False)).replace('NOTES',json.dumps(notes,ensure_ascii=False))
(root/'index.html').write_text(html,encoding='utf-8')
with ZipFile(root.parent/'QingPan-Visual.zip','w',ZIP_DEFLATED) as z:
 for p in root.rglob('*'):
  if p.is_file() and p.suffix in ['.png','.txt','.html','.log'] and p.name!='failed.png':z.write(p,p.relative_to(root))
print('Gallery:',len(items))

