# 轻盘 3.0 开发版验收记录

本轮保留 Windows 安装目录和现有存储。开发包需要配套服务端才能使用变化检测、在线播放和受限分享。APK 使用测试签名，Windows 安装包未做发行签名。两者均未覆盖正在运行的客户端和服务器。

| 阶段 | 本轮实现或验证 | 仍需完成或验收 |
| --- | --- | --- |
| 1 文件索引 | Windows 分页、目录查询、增量合并、文件变化标记。Android SQLite 和 Apple 快照缓存，前台约每 8 秒检查变化 | 首次全盘扫描仍持有服务锁，三端仍会在内存中构造完整列表。尚未做终端十万项内存、全文索引和推送验证 |
| 2 传输 | Android 两次读取源 URI，无需等大上传临时副本，支持不能快进的输入流。置顶、通知暂停、下载及备份校验 | 源文件需要能重新打开。未测 20 GB 真机、长时间断网、并发调度 |
| 3 预览 | 受限媒体票据、HTTP Range、三端播放器接入，旧服务可回退下载 | 设备解码、字幕、画中画、后台连续播放、转码及更多压缩格式未完成全链路验证 |
| 4 备份 | Android 追加多个目录、时段、扩展名、大小和校验。iOS 多相册和筛选。Mac 同步上传校验 | 备份时段按设备本地时间限制扫描开始。iOS 导出原件后才能检查大小。后台长期可靠性、定期重新核验旧回执待测 |
| 5 界面 | Android 空间与连接、备份规则和分享页面，Apple 文件分类统计 | Apple 编译和视觉测试、全平台首页改版未完成 |
| 6 照片 | 相册优先按拍摄时间排序，缺失时用文件日期，保留重复和相似照片功能 | 批量补全 EXIF、人物聚类、相册时间线仍需开发 |
| 7 离线同步 | Android 目录批量离线、临时文件校验后替换。Apple 目录离线 ZIP。Mac 支持一次选取多个互不包含的目录 | Android 是逐文件保存，Apple 是 ZIP 快照。持续离线镜像和跨设备冲突处理界面待完善 |
| 8 权限分享 | 六位可选提取码、错误重试限制、下载次数上限、应用锁限制离线导出。旧服务不能静默创建无保护的受限链接 | 下载计数在授权成功时扣除，中断也计数。HTTP 局域网传输仍为明文。设备管理和审计增强待完成 |
| 9 系统集成 | Android 启动器快捷入口、通知暂停、可选只读 DocumentsProvider | Android 小组件及更多系统版本、Siri、Finder 扩展仍待开发或验证 |
| 10 发布 | 开发包、哈希、Windows 构建检查加入现有客户端工作流 | 工作流未远程执行。正式签名、可信自动更新、Apple 归档、公证、真机矩阵未完成 |

## 复测记录

- Windows 原生程序通过普通与压力模式的 --verify。隔离目录中实际生成 100000 个文件，加原文件和目录共 100002 项，256 项一页共 391 页。核对唯一性、修改一项的增量、账号隔离、回收站、变化检测、流媒体越界参数与撤销、分享错误提取码和下载次数。
- JVM 执行 android/tests/Smoke.java，连接使用临时存储的原生服务。测试 4915201 字节随机文件、续传、SHA-256、去重、暂停后按范围下载和损坏缓存拒绝。测试结束移除样本和授权。
- Android API 35 独立模拟器安装开发 APK，冷启动成功。视觉测试 APK 使用本地模拟响应。手机 55 个场景，另五种配置各 15 个场景，合计 130 次。索引回滚及过期测试另计。离线提供程序测试检查默认隐藏、读取、禁止写入、非法标识和锁定后拒绝。未完成开发 APK 经真实界面配对传输。
- npm test 首轮旧管理界面等待输入框超时，单项复测及整套重跑 8/8 通过。Apple 仅做 Swift 语法树和 plist 解析，未运行 Xcode。
- 输出目录 dist/android-3 含各配置的 test.log、layout.txt 和截图，另有 regression.log 和 transport.txt。

## 本地构建

Windows 项目根目录执行以下 PowerShell 命令。压力模式仅供隔离测试，运行普通打包前先清除压力模式变量。

```powershell
& ./native/build.ps1 -Development
$env:QINGPAN_STRESS='1'
try {
    $app = Start-Process ./native/bin/Release/net10.0-windows/QingPan.exe -ArgumentList '--verify' -PassThru -Wait -WindowStyle Hidden
    if ($app.ExitCode) { throw '原生压力测试失败' }
} finally {
    Remove-Item Env:QINGPAN_STRESS
}
```

Android 测试脚本的 -Isolated 参数仅操作端口 5582 的 QingPan3 虚拟设备。先启动该独立设备并准备 Android SDK 及视觉测试资源。

```powershell
& ./android/tests/visual/build.ps1
foreach ($profile in 'phone','small','tablet','dark','landscape','largeText') {
    & ./android/tests/visual/run.ps1 -Profile $profile -SkipBuild -Isolated
}
```
