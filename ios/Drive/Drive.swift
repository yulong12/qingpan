import SwiftUI
import UniformTypeIdentifiers
import CoreTransferable
import PhotosUI
import UserNotifications
import Photos
import LocalAuthentication
import WebKit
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



final class Discovery: NSObject, ObservableObject, NetServiceBrowserDelegate, NetServiceDelegate {
    let browser = NetServiceBrowser()
    var services: [NetService] = []
    @Published var addresses: [String] = []
    func start() {
        browser.stop()
        addresses = []
        services = []
        browser.delegate = self
        browser.searchForServices(ofType:"_qingpan._tcp.",inDomain:"local.")
    }
    func netServiceBrowser(_ browser: NetServiceBrowser, didFind service: NetService, moreComing: Bool) {
        services.append(service)
        service.delegate = self
        service.resolve(withTimeout:6)
    }
    func netServiceDidResolveAddress(_ sender: NetService) {
        if let data = sender.txtRecordData(), let bytes = NetService.dictionary(fromTXTRecord:data)["url"],
           let value = String(data:bytes,encoding:.utf8), (try? serverURL(value)) != nil, !addresses.contains(value) {
            addresses.append(value)
        }
    }
}

@MainActor struct DriveBrowser: UIViewRepresentable {
    let url: URL
    let token: String
    let receive: ([String:Any]) -> Void
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIView(context:Context) -> WKWebView {
        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = .nonPersistent()
        cfg.userContentController.add(context.coordinator,name:"drive")
        let view = WKWebView(frame:.zero,configuration:cfg)
        view.navigationDelegate = context.coordinator
        view.uiDelegate = context.coordinator
        if let cookie = HTTPCookie(properties:[.name:"drive",.value:token,.domain:url.host!, .path:"/",.originURL:url]) {
            cfg.websiteDataStore.httpCookieStore.setCookie(cookie) { view.load(URLRequest(url:url)) }
        }
        return view
    }
    func updateUIView(_ view:WKWebView,context:Context) {}
    static func dismantleUIView(_ view:WKWebView,coordinator:Coordinator) {
        view.configuration.userContentController.removeScriptMessageHandler(forName:"drive")
    }
    @MainActor class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler, WKUIDelegate {
        var owner: DriveBrowser
        init(_ owner:DriveBrowser) { self.owner = owner }
        func webView(_ webView:WKWebView, decidePolicyFor action:WKNavigationAction, decisionHandler:@escaping (WKNavigationActionPolicy)->Void) {
            let target = action.request.url
            let embedded = action.targetFrame?.isMainFrame == false && target?.scheme == owner.url.scheme && target?.host == owner.url.host && target?.port == owner.url.port && target?.path == "/file"
            decisionHandler(target == owner.url || embedded ? .allow : .cancel)
        }
        func userContentController(_ controller:WKUserContentController,didReceive message:WKScriptMessage) {
            if message.frameInfo.isMainFrame, message.webView?.url == owner.url, let dict = message.body as? [String:Any] { owner.receive(dict) }
        }
        func webView(_ webView:WKWebView,didFailProvisionalNavigation navigation:WKNavigation!,withError error:Error) {
            Transfers.shared.message = error.localizedDescription
        }
        func webView(_ webView:WKWebView,runJavaScriptConfirmPanelWithMessage message:String,initiatedByFrame frame:WKFrameInfo,completionHandler:@escaping (Bool)->Void) {
            let box = UIAlertController(title:message,message:nil,preferredStyle:.alert)
            box.addAction(UIAlertAction(title:"取消",style:.cancel){ _ in completionHandler(false) })
            box.addAction(UIAlertAction(title:"确定",style:.default){ _ in completionHandler(true) })
            webView.window?.rootViewController?.present(box,animated:true)
        }
        func webView(_ webView:WKWebView,runJavaScriptTextInputPanelWithPrompt prompt:String,defaultText:String?,initiatedByFrame frame:WKFrameInfo,completionHandler:@escaping (String?)->Void) {
            let box = UIAlertController(title:prompt,message:nil,preferredStyle:.alert)
            box.addTextField { $0.text = defaultText }
            box.addAction(UIAlertAction(title:"取消",style:.cancel){ _ in completionHandler(nil) })
            box.addAction(UIAlertAction(title:"确定",style:.default){ [weak box] _ in completionHandler(box?.textFields?.first?.text) })
            webView.window?.rootViewController?.present(box,animated:true)
        }
        func webView(_ webView:WKWebView,runJavaScriptAlertPanelWithMessage message:String,initiatedByFrame frame:WKFrameInfo,completionHandler:@escaping ()->Void) {
            Transfers.shared.message = message
            completionHandler()
        }
    }
}

@main struct DriveApp: App {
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
    @AppStorage("notifyTransfers") private var notifyTransfers = false
    @State private var removal: [PhotosPickerItem] = []
    @State private var confirmRemoval = false
    @AppStorage("lock") private var lock = false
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
                            TextField("服务器地址，如 192.168.1.6:8787",text:$address)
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
                        Text("请核对电脑显示的服务器地址后再输入配对码。")
                    }.navigationTitle("轻盘")
                }
            } else {
                TabView(selection:$tab) {
                    Group {
                        if let url = try? serverURL(address) {
                            DriveBrowser(url:url,token:token,receive:handle).id(service.revision)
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
                    Task {
                        do {
                            tab = 1
                            for url in try result.get() {
                                let access = url.startAccessingSecurityScopedResource()
                                defer { if access { url.stopAccessingSecurityScopedResource() } }
                                try await service.add(url,dir:dir)
                            }
                        } catch { service.message = error.localizedDescription }
                    }
                }
                .photosPicker(isPresented:$selectingPhotos,selection:$photos,matching:.any(of:[.images,.videos]),preferredItemEncoding:.current)
                .onChange(of:photos) { _,items in
                    guard !items.isEmpty else { return }
                    photos = []
                    tab = 1
                    Task {
                        for item in items {
                            do {
                                guard let file = try await item.loadTransferable(type:MediaFile.self) else { throw URLError(.cannotDecodeContentData) }
                                defer { try? fm.removeItem(at:file.url.deletingLastPathComponent()) }
                                try await service.add(file.url,dir:dir)
                            } catch { service.message = error.localizedDescription }
                        }
                    }
                }
                .task { await resume() }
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
                    .swipeActions { Button("删除",role:.destructive) {
                        do { try fm.removeItem(at:url); offline.removeAll { $0 == url } }
                        catch { service.message = error.localizedDescription }
                    }}
            }.navigationTitle("离线文件").onAppear { reloadOffline() }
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
                Button("断开配对",role:.destructive) {
                    if let request = try? service.request("logout") {
                        var req = request
                        req.httpMethod = "POST"
                        Task { _ = try? await service.foreground.data(for:req) }
                    }
                    disconnect()
                }.disabled(!service.jobs.isEmpty || service.scanning)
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
    func disconnect() {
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
                token = key
                service.message = ""
            } catch { service.message = error.localizedDescription }
        }
    }
    func handle(_ message:[String:Any]) {
        guard let action = message["action"] as? String else { return }
        switch action {
        case "expired": disconnect()
        case "upload": dir = message["dir"] as? String ?? ""; showUpload = true
        case "vaultDownload":
            guard let id = message["id"] as? String, let filename = message["name"] as? String,
                  let password = message["password"] as? String,
                  filename == (filename as NSString).lastPathComponent, !["",".","..","/"].contains(filename) else { return }
            let owner = token
            Task {
                do {
                    var req = try service.request("vault")
                    guard req.url?.scheme == "https" else { throw URLError(.secureConnectionFailed) }
                    req.httpMethod = "POST"
                    req.setValue("application/json",forHTTPHeaderField:"Content-Type")
                    req.httpBody = try JSONEncoder().encode(["op":"read","id":id,"password":password])
                    let (temp,response) = try await service.foreground.download(for:req)
                    guard owner == token, (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
                    let folder = try directory(fm.temporaryDirectory.appending(path:UUID().uuidString))
                    let file = folder.appending(path:filename)
                    try fm.moveItem(at:temp,to:file)
                    export = ExportFile(url:file)
                } catch { service.message = error.localizedDescription }
            }
        case "offline","download":
            guard let paths = message["paths"] as? [String], let first = paths.first else { return }
            let zipped = paths.count > 1 || message["zip"] as? Bool == true
            let filename = zipped ? "轻盘.zip" : (first as NSString).lastPathComponent
            guard !["",".","..","/"].contains(filename) else { return }
            let owner = token
            Task {
                do {
                    let req = try service.request(zipped ? "zip":"file",query:paths.map { URLQueryItem(name:zipped ? "path":"name",value:$0) })
                    let temp: URL
                    if zipped {
                        let (file,response) = try await service.foreground.download(for:req)
                        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
                        temp = file
                    } else { temp = try await service.downloadFile(req) }
                    guard owner == token else { throw URLError(.cancelled) }
                    let target = try directory(action == "offline" ? service.offline : fm.temporaryDirectory.appending(path:UUID().uuidString))
                    var dest = target.appending(path:filename)
                    if fm.fileExists(atPath:dest.path) { dest = target.appending(path:String(UUID().uuidString.prefix(5))+"-"+filename) }
                    try fm.moveItem(at:temp,to:dest)
                    if action == "offline" { reloadOffline();tab = 2 }
                    else { export = ExportFile(url:dest) }
                } catch { service.message = error.localizedDescription }
            }
        default: break
        }
    }
}


