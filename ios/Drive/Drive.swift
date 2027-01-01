import SwiftUI
import UniformTypeIdentifiers
import CoreTransferable
import FileProvider
import PhotosUI
import UserNotifications
import Photos
import LocalAuthentication
import BackgroundTasks
struct MediaFile: Transferable {
    let url: URL
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .image) { try copy($0.file) }
        FileRepresentation(importedContentType: .movie) { try copy($0.file) }
    }
    static func copy(_ file: URL) throws -> MediaFile {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let target = dir.appendingPathComponent(file.lastPathComponent)
        try FileManager.default.copyItem(at: file, to: target)
        return MediaFile(url: target)
    }
}

struct ExportFile: Identifiable {
    let url: URL
    var id: URL { url }
}

struct Share: UIViewControllerRepresentable {
    let file: URL
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [file], applicationActivities: nil)
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}



@main struct DriveApp: App {
    init() {
        // Keep previously paired addresses on their original implicit port.
        if !defaults.bool(forKey:"portMigrationV2") {
            if !SessionKey.load().isEmpty, let old = defaults.string(forKey:"server") {
                let raw = old.trimmingCharacters(in:.whitespacesAndNewlines)
                if var parts = URLComponents(string:raw.contains("://") ? raw : "http://" + raw), parts.port == nil {
                    parts.port = 8787
                    if let value = parts.string { defaults.set(value,forKey:"server") }
                }
            }
            defaults.set(true,forKey:"portMigrationV2")
        }
    }
    @UIApplicationDelegateAdaptor(AppDelegate.self) var delegate
    var body: some Scene { WindowGroup { DriveView() } }
}

@MainActor struct DriveView: View {
    @Environment(\.scenePhase) var phase
    @StateObject private var service = Transfers.shared
    @StateObject private var discovery = Discovery()
    @AppStorage("server") private var address = ""
    @State private var token = SessionKey.load()
    @State private var passwordLogin = false
    @State private var username = ""
    @State private var password = ""
    @AppStorage("showLive") private var showLive = false
    @AppStorage("notifyTransfers") private var notifyTransfers = false
    @State private var removal: [PhotosPickerItem] = []
    @State private var confirmRemoval = false
    @AppStorage("lock") private var lock = false
    @AppStorage("onlyCharging") private var onlyCharging = false
    @AppStorage("scanStart") private var scanStart = 0
    @AppStorage("scanEnd") private var scanEnd = 0
    @AppStorage("scanMiB") private var scanMiB = 0
    @AppStorage("scanExclude") private var scanExclude = ""
    @AppStorage("albumFilter") private var albumFilter = ""
    @AppStorage("backup") private var backup = false
    @State private var code = ""
    @State private var dir = ""
    @State private var locked = defaults.bool(forKey:"lock")
    @State private var choosing = false
    @State private var selectingPhotos = false
    @State private var showUpload = false
    @State private var photos: [PhotosPickerItem] = []
    @State private var export: ExportFile?
    @State private var offline: [URL] = []
    @State private var tab = 0
    @State private var connecting = false
    var body: some View {
        Group {
            if locked {
                Button("验证身份以打开轻盘") { unlock() }.task { unlock() }
            } else if token.isEmpty {
                NavigationStack {
                    Form {
                        Section("同一 Wi-Fi 下的服务器") {
                            TextField("服务器地址，如 192.168.1.6:8788",text:$address)
                                .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                            Toggle("使用账号密码（HTTPS）",isOn:$passwordLogin)
                            if passwordLogin {
                                TextField("账号名称",text:$username).textInputAutocapitalization(.never)
                                SecureField("密码",text:$password)
                            } else { SecureField("8 位配对码",text:$code).keyboardType(.numberPad) }
                            Button("配对并进入") { connect() }.disabled(connecting || (passwordLogin ? username.isEmpty || password.isEmpty : code.count != 8))
                            Button("查找局域网服务器") { discovery.start() }
                            ForEach(discovery.addresses,id:\.self) { address in
                                Button(address) { self.address = address }
                            }
                        }.disabled(connecting)
                        ForEach(SessionKey.profiles.keys.sorted(),id:\.self) { key in
                            Button((SessionKey.profiles[key] ?? "")+" · "+String(key.prefix(6))) {
                                if let value = SessionKey.restore(key) {
                                    address = SessionKey.profiles[key] ?? ""; token = value; reloadOffline()
                                    Task { await resume() }
                                }
                            }.disabled(connecting)
                        }
                        Text("请核对电脑显示的服务器地址后再输入配对码。")
                    }.navigationTitle("轻盘")
                }
            } else {
                TabView(selection:$tab) {
                    Group {
                        if let url = try? serverURL(address) {
                            LibraryView(base:url, token:token, revision:service.revision, upload:{ folder in
                                dir = folder;showUpload = true
                            }, download:{ entry, offline in
                                save(entry, offline:offline)
                            }, expired:disconnect)
                        } else { Text("地址无效，请在设置中断开配对") }
                    }.tabItem { Label("网盘",systemImage:"folder") }.tag(0)
                    transfers.tabItem { Label("传输",systemImage:"arrow.up.arrow.down") }.tag(1)
                    downloads.tabItem { Label("离线",systemImage:"arrow.down.circle") }.tag(2)
                    settings.tabItem { Label("设置",systemImage:"gearshape") }.tag(3)
                }
                .confirmationDialog("上传到 /"+dir,isPresented:$showUpload) {
                    Button("照片和视频") { selectingPhotos = true }
                    Button("从文件选择") { choosing = true }
                }
                .fileImporter(isPresented:$choosing,allowedContentTypes:[.data],allowsMultipleSelection:true) { result in
                    let initial = token, destination = dir
                    Task {
                        do {
                            tab = 1
                            for url in try result.get() {
                                let access = url.startAccessingSecurityScopedResource()
                                defer { if access { url.stopAccessingSecurityScopedResource() } }
                                guard token == initial else {return}
                                try await service.add(url,dir:destination)
                            }
                        } catch { service.message = error.localizedDescription }
                    }
                }
                .photosPicker(isPresented:$selectingPhotos,selection:$photos,matching:.any(of:[.images,.videos]),preferredItemEncoding:.current)
                .onChange(of:photos) { _,items in
                    guard !items.isEmpty else { return }
                    photos = []
                    tab = 1
                    let initial = token, destination = dir
                    Task {
                        for item in items {
                            do {
                                guard let file = try await item.loadTransferable(type:MediaFile.self) else { throw URLError(.cannotDecodeContentData) }
                                defer { try? fm.removeItem(at:file.url.deletingLastPathComponent()) }
                                guard token == initial else {return}
                                try await service.add(file.url,dir:destination)
                            } catch { service.message = error.localizedDescription }
                        }
                    }
                }
                .task { UIDevice.current.isBatteryMonitoringEnabled = true; await resume() }
                .onReceive(NotificationCenter.default.publisher(for:UIDevice.batteryStateDidChangeNotification)) { _ in if onlyCharging { Task { await service.scan() } } }
                .onChange(of:service.wifi) { _,connected in if connected { Task { await resume() } } }
                .onChange(of:service.revision) { _,_ in if service.jobs.isEmpty { Task { await service.scan() } } }
            }
        }
        .safeAreaInset(edge:.bottom) {
            if !service.message.isEmpty && !locked {
                HStack { Text(service.message).font(.caption); Button("关闭") { service.message = "" } }
                    .padding(8).background(.regularMaterial)
            }
        }
        .sheet(item:$export) { item in
            Share(file:item.url).onDisappear {
                if item.url.standardizedFileURL.path.hasPrefix(fm.temporaryDirectory.standardizedFileURL.path + "/") {
                    try? fm.removeItem(at:item.url)
                }
            }
        }
        .onChange(of:phase) { _,p in
            if p == .background && lock { locked = true; export = nil }
            if p == .active && !locked && !token.isEmpty { Task { await resume() } }
        }
    }

    var transfers: some View {
        NavigationStack {
            List {
                Text(service.wifi ? "Wi-Fi · "+service.speed : "等待 Wi-Fi")
                if service.scanning { ProgressView("正在扫描照片图库") }
                if service.jobs.isEmpty { Text("暂无传输任务") }
                ForEach(service.jobs) { job in
                    VStack(alignment:.leading) {
                        Text(job.name)
                        ProgressView(value:Double(job.offset),total:Double(max(job.size,1)))
                        Text(job.error ?? (job.paused ? "已暂停" : "\(job.offset) / \(job.size) 字节")).font(.caption)
                        HStack {
                            Button(job.error != nil ? "重试" : (job.paused ? "继续" : "暂停")) { service.toggle(job) }
                            Spacer()
                            Button("取消",role:.destructive) { service.toggle(job,cancel:true) }
                        }.buttonStyle(.borderless)
                    }
                }
            }.navigationTitle("传输队列")
        }
    }
    var downloads: some View {
        NavigationStack {
            List(offline,id:\.self) { url in
                Button(url.lastPathComponent) { export = ExportFile(url:url) }
                    .contextMenu {
                        Button("发布到“文件”的轻盘共享位置") { providerCopy = true; publish = url }
                        Button("复制到“文件”中的轻盘目录") { providerCopy = false; publish = url }
                    }
                    .swipeActions { Button("删除",role:.destructive) {
                        do { try fm.removeItem(at:url); offline.removeAll { $0 == url } }
                        catch { service.message = error.localizedDescription }
                    }}
            }.navigationTitle("离线文件").onAppear { reloadOffline() }
            .confirmationDialog("复制后可在系统“文件”中访问，切换账号或锁定轻盘后副本仍然可见。",isPresented:Binding(get:{publish != nil},set:{if !$0 {publish = nil}}),titleVisibility:.visible) {
                Button("复制到我的 iPhone 或 iPad") {
                    guard let url = publish else {return}
                    let provider = providerCopy
                    Task {
                        do {
                            try await Task.detached {
                                if provider {
                                    guard let group = fm.containerURL(forSecurityApplicationGroupIdentifier:groupID) else {throw CocoaError(.fileWriteNoPermission)}
                                    let folder = try directory(group.appending(path:"Published"))
                                    let target = folder.appending(path:String(UUID().uuidString.prefix(10))+"-"+url.lastPathComponent)
                                    let staging = group.appending(path:UUID().uuidString)
                                    defer {try? fm.removeItem(at:staging)}
                                    try fm.copyItem(at:url,to:staging)
                                    try fm.moveItem(at:staging,to:target)
                                    return
                                }
                                let root = try directory(URL.documentsDirectory)
                                let target = root.appending(path:url.lastPathComponent)
                                try fm.copyItem(at:url,to:target)
                            }.value
                            if provider {
                                let domain = NSFileProviderDomain(identifier:NSFileProviderDomainIdentifier("published"),displayName:"轻盘共享")
                                let domains = try await NSFileProviderManager.domains()
                                if !domains.contains(where:{$0.identifier == domain.identifier}) {try await NSFileProviderManager.add(domain)}
                                guard let manager = NSFileProviderManager(for:domain) else {throw CocoaError(.fileReadUnknown)}
                                try await manager.signalEnumerator(for:.rootContainer)
                                try await manager.signalEnumerator(for:.workingSet)
                                service.message = "已发布到轻盘共享"
                            } else { service.message = "已复制到“文件”中的轻盘目录" }
                        } catch { service.message = error.localizedDescription }
                    }
                }
            }
        }
    }
    var settings: some View {
        NavigationStack {
            Form {
                Text(address)
                Button("重新加载网盘") { service.revision += 1; tab = 0 }
                Toggle("Face ID 或设备密码解锁",isOn:$lock)
                    .onChange(of:lock) { _,enabled in
                        if enabled {
                            guard LAContext().canEvaluatePolicy(.deviceOwnerAuthentication,error:nil) else {
                                lock = false; service.message = "请先设置系统解锁密码"; return
                            }
                            locked = true
                        }
                    }
                Toggle("锁屏显示上传进度",isOn:$showLive).onChange(of:showLive) { _,_ in service.updateLive() }
                Toggle("后台传输完成提醒",isOn:$notifyTransfers)
                    .onChange(of:notifyTransfers) { _,on in
                        if on { Task { notifyTransfers = (try? await UNUserNotificationCenter.current().requestAuthorization(options:[.alert,.sound])) == true } }
                    }
                Section("相册备份") {
                    Toggle("Wi-Fi 下增量备份原件",isOn:$backup)
                        .onChange(of:backup) { _,enabled in
                            if enabled {
                                Task {
                                    let status = await PHPhotoLibrary.requestAuthorization(for:.readWrite)
                                    guard status == .authorized || status == .limited else { backup = false; return }
                                    scheduleBackup()
                                    await service.scan()
                                }
                            } else { BGTaskScheduler.shared.cancel(taskRequestWithIdentifier:taskID) }
                        }
                    Toggle("仅充电时扫描",isOn:$onlyCharging)
                    TextField("相册名，以逗号分隔，留空为全部",text:$albumFilter)
                    DisclosureGroup("备份规则") {
                        Stepper("开始扫描 · \(scanStart) 时",value:$scanStart,in:0...23)
                        Stepper("结束扫描 · \(scanEnd) 时",value:$scanEnd,in:0...23)
                        Text("起止相同表示全天。仅限制新扫描，后台启动时间由系统决定。").font(.caption)
                        TextField("排除扩展名，例如 mov,heic",text:$scanExclude)
                        HStack {
                            Text("单文件上限 MiB")
                            TextField("0",value:$scanMiB,format:.number).keyboardType(.numberPad).multilineTextAlignment(.trailing)
                        }
                        Text("0 表示不限。资源导出后检查大小。").font(.caption)
                    }
                    Text("归档位置 · 相册备份/" + service.deviceFolder)
                    if backup {
                        Button("立即扫描") { Task { await service.scan() } }
                        PhotosPicker(selection:$removal,maxSelectionCount:20,matching:.any(of:[.images,.videos]),photoLibrary:.shared()) {
                            Label("选择已备份项目以释放空间", systemImage:"trash")
                        }.disabled(service.scanning)
                        .onChange(of:removal) { _,items in if !items.isEmpty { confirmRemoval = true } }
                        .confirmationDialog("核验并删除选中的 \(removal.count) 项？",isPresented:$confirmRemoval,titleVisibility:.visible) {
                            Button("校验所有原件后请求系统删除",role:.destructive) {
                                let ids = removal.compactMap { $0.itemIdentifier }
                                guard ids.count == removal.count else { removal = []; service.message = "无法识别所选原件"; return }
                                removal = []
                                Task { await service.releaseSelected(ids) }
                            }
                            Button("取消",role:.cancel) { removal = [] }
                        } message: { Text("启用 iCloud 照片时，删除会同步到其他设备。请先另存一份独立备份。核验失败将不删除。") }
                    }
                    Text("按设备和相册备份本机原件，动态照片的图片与视频分别保存。后台执行由系统调度。关闭后已排队任务仍会继续。").font(.caption)
                }
                Button("保留登录并切换账号") {
                    if SessionKey.remember(address,token) { disconnect(keep:true) }
                }.disabled(!service.jobs.isEmpty || service.scanning || downloading)
                Button("断开配对",role:.destructive) {
                    if let request = try? service.request("logout") {
                        var req = request
                        req.httpMethod = "POST"
                        Task { _ = try? await service.foreground.data(for:req) }
                    }
                    disconnect()
                }.disabled(!service.jobs.isEmpty || service.scanning || downloading)
            }.navigationTitle("设置")
        }
    }
    func unlock() {
        let context = LAContext()
        context.evaluatePolicy(.deviceOwnerAuthentication,localizedReason:"查看个人网盘") { success,_ in
            DispatchQueue.main.async { if success { locked = false } }
        }
    }
    func resume() async {
        guard !token.isEmpty else { return }
        await service.importShared()
        service.pump()
        await service.scan()
    }
    func reloadOffline() {
        offline = (try? fm.contentsOfDirectory(at:service.offline,includingPropertiesForKeys:nil)) ?? []
    }
    func disconnect() { disconnect(keep:false) }
    func disconnect(keep:Bool) {
        if !keep, let base = try? serverURL(address) { SessionKey.removeProfile(fingerprint(base.absoluteString+"|"+token)) }
        dir = ""; publish = nil; removal = []; photos = []; export = nil
        service.message = ""
        backup = false
        BGTaskScheduler.shared.cancel(taskRequestWithIdentifier:taskID)
        for job in service.jobs { service.toggle(job,cancel:true) }
        offline = []
        SessionKey.clear()
        token = ""
        tab = 0
    }
    func connect() {
        connecting = true
        Task {
            defer { connecting = false }
            do {
                var req = try service.request(passwordLogin ? "login" : "pair")
                req.httpMethod = "POST"
                if passwordLogin {
                    guard req.url?.scheme == "https" else { service.message = "密码登录需要 HTTPS"; return }
                    req.setValue("application/json",forHTTPHeaderField:"Content-Type")
                    req.httpBody = try JSONEncoder().encode(["name":username,"password":password])
                    password = ""
                } else { req.setValue(code,forHTTPHeaderField:"X-Code") }
                let (data,_) = try await service.foreground.data(for:req)
                let reply = try JSONDecoder().decode([String:String].self,from:data)
                guard let key = reply["token"], UUID(uuidString:key) != nil else {
                    service.message = reply["error"] ?? "配对失败"; return
                }
                discovery.browser.stop()
                code = ""
                guard SessionKey.store(key) else { service.message = "无法写入系统钥匙串";return }
                password = ""
                token = key
                service.message = ""
            } catch { service.message = error.localizedDescription }
        }
    }
    @State private var providerCopy = false
    @State private var publish:URL?
    @State private var downloading = false
    func save(_ entry:DriveEntry, offline:Bool) {
            guard !downloading else { return }
            let paths = [entry.path], first = entry.path
            let zipped = entry.dir
            let filename = zipped ? "轻盘.zip" : (first as NSString).lastPathComponent
            guard !["",".","..","/"].contains(filename) else { return }
            let owner = token
            downloading = true
            Task {
                defer { downloading = false }
                do {
                    let req = try service.request(zipped ? "zip":"file",query:paths.map { URLQueryItem(name:zipped ? "path":"name",value:$0) })
                    let temp: URL
                    if zipped {
                        let (file,response) = try await service.foreground.download(for:req)
                        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
                        temp = file
                    } else { temp = try await service.downloadFile(req) }
                    guard owner == token else { throw URLError(.cancelled) }
                    let target = try directory(offline ? service.offline : fm.temporaryDirectory.appending(path:UUID().uuidString))
                    var dest = target.appending(path:filename)
                    if fm.fileExists(atPath:dest.path) { dest = target.appending(path:String(UUID().uuidString.prefix(5))+"-"+filename) }
                    try fm.moveItem(at:temp,to:dest)
                    if offline { reloadOffline();tab = 2 }
                    else { export = ExportFile(url:dest) }
                } catch { service.message = error.localizedDescription }
            }
    }
}


