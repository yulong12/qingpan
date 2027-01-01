# 轻盘 Windows 原生版

Windows x64 客户端由 WPF 绘制，ASP.NET Core 服务与窗口在同一进程内。关闭窗口会收起到系统托盘，双击托盘图标恢复。使用主管理员的「停止服务」退出进程。系统设置可开启登录 Windows 后自动运行。没有注册 Windows 系统服务。

## 运行和迁移

- 安装文件为 dist/QingPan-Native-Setup.exe。程序和桌面快捷方式名为「轻盘原生版」。安装包内含 .NET 10、Windows Desktop、ASP.NET Core 运行时，使用 Windows 自带的 SQLite。手机文件浏览页由 mobile 目录静态文件提供，Windows 客户端不加载这些网页。
- 本机原生版数据根目录记录在 %LOCALAPPDATA%\QingPanNative\storage.path。本次安装使用 G:\projects\wangpan\storage-native。旧版数据仍在 G:\projects\wangpan\storage。两个目录各自独立，迁移后不会同步。
- 新设备全新安装时默认使用 %LOCALAPPDATA%\QingPanNative\storage。尚未创建目标目录时可在首次启动前运行 QingPan.exe --import "旧版数据目录"。迁移前暂停旧版写入。导入从只读 SQLite 连接获取快照，校验数据库和复制的文件，保留账号、移动端设备和版本等记录，丢弃旧桌面会话，外置卷内容合并到新根目录。定时备份目录需重新设置。导入拒绝覆盖已有目录。
- 如需回退，停止原生版后使用原来的「轻盘」和旧数据目录。先另存原生版新增的文件。请勿让两个服务共用同一写入目录。
- iPhone 连接同一个 Wi-Fi，在「连接手机」中核对地址和配对码。新版默认端口 8788，旧版为 8787。选择正确的服务器。未配置 HTTPS 时使用配对码，传输采用 HTTP，仅适合可信局域网。在启动前同时设置 TLS_CERT 和 TLS_KEY 环境变量可加载 PEM 证书与私钥，手机需信任证书。未找到符合条件的网卡时仅监听回环地址。Windows 防火墙若阻止传入连接，应仅允许指定程序、Wi-Fi 接口及本地子网的 TCP 8788。
- 初次运行如未导入数据，会提示创建主管理员。已导入数据时使用旧账号和密码。如果原本有账号却提示初始化，请退出并检查存储路径。
- 管理员通过「存储管理」设置账号配额或将存储迁往其他本地目录。迁移成功后保留源文件。备份目录应位于被备份的存储区以外，定时任务需原生版进程在运行。

## 构建和检查

Windows x64、.NET 10 SDK 和 Windows .NET Framework 4.x 编译器。首次从源码构建前在项目根目录运行 npm ci 以准备旧 iOS 文件浏览页引用的静态哈希模块。生成的程序不需要 npm、Node.js 和 WebView2。

```powershell
./native/build.ps1
```

脚本先发布到独立暂存目录并执行 --verify，检查通过后才会生成安装包。也可用下列命令验证安装后的程序，退出代码 0 表示自测通过。验证使用临时目录与回环端口 24817，不访问正式数据。

```powershell
$p = Start-Process "$env:LOCALAPPDATA\Programs\QingPanNative\QingPan.exe" -ArgumentList '--verify' -WindowStyle Hidden -PassThru -Wait
$p.ExitCode
```


## 本版功能和测试

- 「我的相册」提供照片缩略图和预览。「整理照片」会在本机识别相同文件，并按照视觉指纹筛选相似照片。照片携带可读取的 GPS 信息时，根据经纬度分组。HEIC、WebP 等依赖 Windows 图像解码器。
- 选中文档并点击「打开」可阅读 DOCX、XLSX、PPTX 的文本内容。旧版 DOC、XLS、PPT 使用系统 IFilter。预览不运行宏，也不保留完整的页面排版。文本预览约 20 万字符，文档最大 64 MiB。
- 选中 ZIP 后进入「更多操作」选择「解压到当前目录」。检查路径和 CRC 后生成独立目录。最多 5000 个条目、解压总量 4 GiB。
- 「运行监控」从 Windows 存储接口读取硬盘健康和可靠性计数器。部分设备和权限只提供健康状态，界面会标记不可用的详细指标。
- 保险箱使用整文件认证，本机单文件上限 128 MiB。HTTP 单次请求上限 8 MiB，普通大文件走分块上传。
- 安装包的 --verify 使用独立临时库，涵盖账号、配对、传输、回收站、版本、保险箱、分享、备份、迁移、图片、文档与 ZIP 测试。
- 实际部署后通过本机独立 Linux 容器连接 192.168.1.6:8788，完成 8667121 字节文件的上传、8 MiB 偏移恢复、校验、重复检测、完整下载及区间读取。手机尺寸 Chromium 通过配对、图片上传、相册缩略图及预览。上述测试未覆盖实体 iPhone、外部 Wi-Fi 入站、Bonjour 发现、iOS 后台调度和 HTTPS 信任。
- 若实体手机无法连接且确认 Windows 防火墙阻止入站，可在管理员 PowerShell 中运行本目录下的 allow-wifi.ps1。只适用于本次安装的 WLAN 2、192.168.1.6 和 192.168.1.0/24，且只允许原生程序的 TCP 8788。使用 -Remove 参数撤销该规则。

## 3.0 开发版文件列表协议

客户端首次读取 `GET /files?deep=1&sync=1&limit=256`。后续刷新附加 `since`，值为上次完整合并的 `revision`。旧客户端继续使用原始 /files，新客户端收到没有 revision 的普通列表时按旧版处理。

- 单页默认 256 条，允许 1 到 512 条。entries 和 trash 表示新增或更新，removed 是删除的文件路径，removedTrash 是移除的回收站 ID。
- reset 为真时从空索引开始。next 非空时请求 `/files?sync=1&cursor=...`。分页期间 revision 和 reset 必须一致，直到 next 为空才可提交本次结果。
- 游标绑定账号与配对设备，最长有效五分钟。返回 restart 时放弃本次更新，从上一个完整版本重试。服务进程最多保留八个账号的最近快照和十六个未完成的分页批次。服务重启或版本不匹配时自动全量重建。
- Android 使用按配对隔离的 SQLite 索引和事务回滚。iOS 和 macOS 使用按配对隔离的可重建磁盘缓存。缓存不能替代授权，只有服务端确认登录有效才会展示内容。
- 当前只减少了网络传输和元数据查询次数。每次开始刷新仍要扫描服务端文件目录，客户端也会等全部分页合并完再展示列表。下一步是按目录加载、变更日志和索引查询。

### 回归测试

运行 Windows 原生程序的 `--verify` 模式，在临时目录验证跨设备访问、分页期间的增删、断点失效、回收站同步以及 1,002 项的分页和单文件修改。Android 的索引测试使用独立视觉测试 APK，在项目根目录执行以下命令。

```powershell
& ./android/tests/visual/build.ps1
$adb = "./windows/work/mobile/sdk/platform-tools/adb.exe"
& $adb -s emulator-5580 install --no-incremental -r -t ./windows/work/mobile/visual.apk
& $adb -s emulator-5580 shell am instrument -w -r -e mode index com.qingpan.visual/com.qingpan.client.VisualTest
```

### 3.0 开发接口

- GET /files?sync=1&dir= 返回根目录直属项目，dir 传入相对路径时只取该目录直属项目。各目录与全盘的 revision 独立。
- GET /changes 需要配对，返回协议号和账号变化标记。客户端在前台比较标记，变化后重新请求增量。标记不可用作分页 revision。
- POST /stream 传入 path，返回仅限当前文件的播放票据。GET 或 HEAD /stream/{ticket} 支持 Range。票据最长四小时，设备撤销、账号禁用、文件长度或时间变化后拒绝访问。持有链接即可读取，勿记录或转发。
- POST /share/limited 使用与 /share 相同的创建字段，可附加 pin 和 maximum。提取码为六位数字，最大次数为 1 至 10000 或 0 表示不限。输入错误五次后等待一分钟。下载在授权通过后计数。
- [开发版验收记录](../QINGPAN-3.0.md)
