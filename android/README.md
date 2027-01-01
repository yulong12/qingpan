# 轻盘 Android

Android 8.0 及以上，原生 Java Activity。用 Android Studio 打开 android 目录，选择 JDK 17、Gradle 8.9、Android SDK 35。也可以在此目录执行 gradle :app:assembleDebug。调试包位于 app/build/outputs/apk/debug。发布前需使用自己的长期签名密钥。

打开轻盘，手动输入 Windows 原生版「连接手机」显示的地址，或使用「查找局域网服务器」。默认端口 8788。核对后输入 8 位配对码。HTTPS 服务器也可以用账号密码登录。凭据通过 Android Keystore 保护，断开配对时清除。

文件、相册、收藏、回收站和最近使用支持列表与网格。更多菜单提供多选、移动、复制、排序、筛选、传输中心、历史、离线文件、分享、保险箱、账号切换和设置。保险箱需要可信 HTTPS。文件可从系统文件选择器或其他应用的分享菜单导入。

前台服务逐项上传和下载，支持暂停、取消和失败重试。上传前暂存单个文件，需预留空间。单文件下载按 ETag 恢复，ZIP 下载不续传。来自其他应用的临时 URI 授权失效后需重新选择文件。

在备份与设置中授权一个目录后，系统定期在非计费 Wi-Fi 扫描，支持仅充电，最多八层子目录，备份到相册备份/Android。调度时间由系统决定。切换账号前要先停止自动备份并清空待传任务。停止备份不会删除文件。

tests/Smoke.java 是独立的 JVM 联调程序。编译时需 Drive.java、Android 35 android.jar 和 org.json，运行时将 org.json 放到 android.jar 前面。首个参数是测试服务器地址，从标准输入读取专用测试账号的配对码。它上传随机文件、校验重复和续传，清理自己的文件并退出配对。服务端会保留正常操作记录。

测试包使用本机测试签名，不能作为商店发行包。其他机器重新生成的调试签名可能不兼容。

## Windows 视觉回归测试

当前电脑的项目目录已安装官方 Android Emulator、ADB、Android 15 x86_64 系统镜像和 QingPan 虚拟设备。环境在 windows/work/mobile 下，未加入 Git。运行环境使用项目自带的 JDK 17、Android 35 编译工具链、Python 3、Pillow、ReportLab 和 imageio-ffmpeg。

从项目根目录用 PowerShell 运行以下命令。

```powershell
# 打开带窗口的模拟器，供手动操作
& ./android/tests/visual/start.ps1

# 自动测试可单独运行，会按需启动无窗口模拟器
& ./android/tests/visual/suite.ps1

# 若模拟器已经启动，只测试某种配置
& ./android/tests/visual/run.ps1 -Profile largeText -Full
```

运行全套后打开 dist/android-visual/index.html。原图和日志保存在同目录下，dist/QingPan-Visual.zip 供离线查看，先解压。单独快速运行会把少量截图放入 dist/android-visual-quick。标准手机默认运行完整流程。

| 配置 | 分辨率 | 屏幕密度 | 字体倍率 |
| --- | --- | --- | --- |
| phone | 1080 × 2400 | 420 | 1.0 |
| small | 720 × 1600 | 360 | 1.0 |
| tablet | 1600 × 2560 | 320 | 1.0 |
| landscape | 1600 × 720 | 360 | 1.0 |
| dark | 1080 × 2400 | 420 | 1.0 |
| largeText | 1080 × 2400 | 420 | 1.35 |

测试使用 5580 端口上的 QingPan 专用模拟器，调整显示和动画设置。每次清理 com.qingpan.visual 的数据。这个独立的测试包使用正式页面源码、系统 Instrumentation、测试资源与进程内模拟接口。它不读取正式登录凭据。正常客户端包名为 com.qingpan.client。测试包不能作为实际网盘使用。

每个配置的 test.log 记录页面流程执行情况，layout.txt 列出可疑的裁切、短按钮省略和文件视口过小问题。截图需结合人工复核。系统选择器外观由 Android 决定。视觉用例不证明真机生物识别、外部应用授权、断网重试、长时间备份或加密逻辑正确。


可直接双击项目中的 android/open-emulator.cmd 打开模拟器。需要自动回归时，双击 android/visual-test.cmd。全套流程会在专用模拟器中依次调整六种显示配置，并在结束时恢复默认屏幕尺寸、密度、字体和动画。测试期间不要在同一模拟器上操作其他应用。

本机工具链位置为 windows/work/mobile/sdk，虚拟设备目录为 windows/work/mobile/avd，独立测试应用为 windows/work/mobile/visual.apk。模拟器和 SDK 属于本机依赖，不随源码压缩包分发。

