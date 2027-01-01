import SwiftUI
import AppKit
import LocalAuthentication
import ServiceManagement
import Quartz
import UserNotifications
import UniformTypeIdentifiers

@main struct QingPanApp: App {
    @Environment(\.openWindow) private var openWindow
    var body: some Scene {
        Window("轻盘",id:"library") { MacHome().frame(minWidth:760,minHeight:540) }
        WindowGroup("轻盘预览",id:"preview",for:URL.self) { $file in
            if let file { MacPreviewWindow(url:file) }
        }
        MenuBarExtra("轻盘",systemImage:"externaldrive.fill") {
            Button("打开轻盘") { openWindow(id:"library"); NSApp.activate(ignoringOtherApps:true) }
            Button("退出轻盘") { NSApp.terminate(nil) }
        }
    }
}
@MainActor struct MacHome: View {
    @AppStorage("server") private var server = ""
    @State private var token = SessionKey.load()
    @State private var code = ""
    @State private var username = ""
    @State private var password = ""
    @State private var byAccount = false
    @State private var busy = false
    @State private var status = ""
    @State private var revision = 0
    @State private var logout = false
    @StateObject private var discovery = Discovery()
    @State private var paused = false
    @State private var cancelled = false
    @State private var locked = defaults.bool(forKey:"lock")
    @AppStorage("lock") private var lock = false
    @AppStorage("notify") private var notify = false
    @State private var syncPath = ""
    @State private var queueOpen = false
    @State private var queueRows:[[String:String]] = []
    @Environment(\.scenePhase) private var phase
    var body: some View {
        VStack {
            if locked {
                Button("验证身份以打开轻盘") { authenticate() }.task { authenticate() }
            } else if let url = try? serverURL(server), !token.isEmpty {
                LibraryView(base:url,token:token,revision:revision,upload:choose,download:{ file,offline in save(file,offline) },expired:forget)
                    .id(token)
                    .dropDestination(for:URL.self) { urls,_ in enqueue(urls,""); return true }
                    .disabled(busy)
                HStack {
                    Text(url.absoluteString).foregroundStyle(.secondary)
                    Spacer()
                    if busy {
                        Button(paused ? "继续":"暂停") { paused.toggle() }
                        Button("取消传输") { cancelled = true; paused = false }
                    }
                    controls.disabled(busy)
                    Button("断开配对") { logout = true }.disabled(busy)
                }.padding(.horizontal)
                .confirmationDialog("要断开与此服务器的配对吗？",isPresented:$logout) {
                    Button("断开配对",role:.destructive) {
                        run { _ = try await api().send("logout",[:]); forget() }
                    }
                    Button("只清除本机凭据") { forget() }
                }
            } else {
                Spacer()
                VStack(alignment:.leading,spacing:16) {
                    Label("轻盘",systemImage:"externaldrive.connected.to.line.below.fill").font(.largeTitle.bold()).foregroundStyle(.blue)
                    Text("连接局域网内的 Windows 服务器").foregroundStyle(.secondary)
                    TextField("服务器地址，例如 192.168.1.6:8788",text:$server)
                    Toggle("通过 HTTPS 登录账号",isOn:$byAccount)
                    if byAccount {
                        TextField("账号",text:$username)
                        SecureField("密码",text:$password)
                    } else { SecureField("8 位配对码",text:$code) }
                    HStack {
                        Button("连接") { connect() }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                        Button("查找服务器") { discovery.start() }
                    }
                    ForEach(SessionKey.profiles.keys.sorted(),id:\.self) { key in
                        Button((SessionKey.profiles[key] ?? "")+" · "+String(key.prefix(6))) {
                            if let value = SessionKey.restore(key) { server = SessionKey.profiles[key] ?? ""; token = value }
                        }
                    }
                    ForEach(discovery.addresses,id:\.self) { address in
                        Button(address) { server = address }
                    }
                }.frame(width:360).controlSize(.large).disabled(busy)
                Spacer()
            }
            HStack { if busy { ProgressView().controlSize(.small) }; Text(status).textSelection(.enabled) }.padding(12)
        }
        .sheet(isPresented:$queueOpen) {
            VStack(alignment:.leading) {
                Text("传输中心").font(.title2)
                if queueRows.isEmpty { Text("暂无待上传任务") }
                List(queueRows.indices,id:\.self) { index in
                    let job = queueRows[index]
                    HStack {
                        Text((job["file"] ?? "") as String).lineLimit(1).truncationMode(.middle)
                        Text("→ /"+(job["dir"] ?? "")).foregroundStyle(.secondary)
                        Button("移除任务") {
                            if let client = try? api(),queueRows.indices.contains(index) {
                                queueRows.remove(at:index)
                                defaults.set(queueRows,forKey:"pending-"+client.scope)
                            }
                        }
                    }
                }
                HStack {
                    Button("继续上传"){queueOpen = false;resumeQueue()}.disabled(queueRows.isEmpty)
                    Button("关闭"){queueOpen = false}
                }
            }.frame(width:520,height:320).padding()
        }
        .onChange(of:phase) { _,value in if lock && value == .background { queueOpen = false; locked = true } }
        .task(id:token) {
            defaults.removeObject(forKey:"activeProfile")
            guard !token.isEmpty,let client = try? api() else { return }
            defaults.set(client.scope,forKey:"activeProfile")
            syncPath = defaults.string(forKey:"sync-"+client.scope) ?? ""
            while !Task.isCancelled {
                if !busy && !locked && !syncPath.isEmpty { synchronize() }
                do { try await Task.sleep(for:.seconds(300)) } catch { break }
            }
        }
    }
    func forget() {
        if let client = try? api() { SessionKey.removeProfile(client.scope) }
        cancelled = true; syncPath = ""; token = ""; SessionKey.clear(); password = ""; code = ""; status = "" }
    func api() throws -> DriveAPI { DriveAPI(base:try serverURL(server),token:token) }
    func run(_ work:@escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        busy = true; cancelled = false; paused = false; status = ""
        Task {
            defer { busy = false }
            do { try await work() }
            catch is CancellationError { status = "传输已取消" }
            catch URLError.userAuthenticationRequired { forget(); status = "登录失效，请重新配对" }
            catch { status = error.localizedDescription }
        }
    }
    func connect() {
        run {
            let base = try serverURL(server)
            let client = DriveAPI(base:base,token:"")
            var request = try client.request(byAccount ? "login":"pair")
            request.httpMethod = "POST"
            if byAccount {
                guard base.scheme == "https" else { throw URLError(.secureConnectionFailed) }
                request.setValue("application/json",forHTTPHeaderField:"Content-Type")
                request.httpBody = try JSONEncoder().encode(["name":username,"password":password])
            } else { request.setValue(code,forHTTPHeaderField:"X-Code") }
            let data = try await DriveAPI.response(request)
            let auth = try JSONDecoder().decode([String:String].self,from:data)
            guard let key = auth["token"], UUID(uuidString:key) != nil, SessionKey.store(key) else { throw RequestFailure(text:"无法保存设备凭据") }
            discovery.browser.stop(); server = base.absoluteString; token = key; code = ""; password = ""
        }
    }
    func save(_ item: DriveEntry,_ offline:Bool) {
        if offline {
            run {
                let target = try offlineFolder().appending(path:UUID().uuidString.prefix(6).description+"-"+(item.name as NSString).lastPathComponent+(item.dir ? ".zip":""))
                try await fetch(item,target); status = "已离线保存"
            }
            return
        }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = (item.name as NSString).lastPathComponent + (item.dir ? ".zip":"")
        guard panel.runModal() == .OK, let target = panel.url else { return }
        run {
            try await fetch(item,target)
        }
    }
    func fetch(_ item:DriveEntry,_ target:URL) async throws {
            status = "下载中 · " + item.name
            let request = try api().request(item.dir ? "zip":"file",query:[URLQueryItem(name:item.dir ? "path":"name",value:item.path)])
            let temp:URL
            if item.dir {
                let (result,response) = try await DriveAPI.session.download(for:request)
                guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
                temp = result
            } else { temp = try await retry { try await downloadFile(request) } }
            try await checkpoint()
            let fm = FileManager.default
            let staging = target.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
            defer { try? fm.removeItem(at:staging) }
            try fm.copyItem(at:temp,to:staging)
            if fm.fileExists(atPath:target.path) { _ = try fm.replaceItemAt(target,withItemAt:staging) }
            else { try fm.moveItem(at:staging,to:target) }
            try? fm.removeItem(at:temp)
            status = "已保存 " + target.lastPathComponent
    }
    func choose(_ folder:String) {
        let picker = NSOpenPanel()
        picker.allowsMultipleSelection = true
        guard picker.runModal() == .OK else { return }
        enqueue(picker.urls,folder)
    }
    struct ProgressReply: Decodable { let id:String?; let offset:Int64?; let path:String? }
    func upload(_ file:URL,_ folder:String,backup:Bool = false) async throws {
        status = "校验中 · " + file.lastPathComponent
        let hash = try await Task.detached { try digest(file) }.value
        let reader = try FileHandle(forReadingFrom:file)
        defer { try? reader.close() }
        let size = try reader.seekToEnd()
        let client = try api()
        try await checkpoint()
        let begin = try await client.send("begin",["dir":folder,"name":file.lastPathComponent,"size":size,"hash":hash,"backup":backup])
        var step = try JSONDecoder().decode(ProgressReply.self,from:begin)
        let id = step.id
        while step.path == nil {
            try await checkpoint()
            guard let id,let offset = step.offset,offset >= 0,UInt64(offset) <= size else { throw URLError(.badServerResponse) }
            status = "\(file.lastPathComponent) · \(Int(100 * Double(offset)/Double(max(size,1))))%"
            try reader.seek(toOffset:UInt64(offset))
            var req = try client.request("chunk",query:[URLQueryItem(name:"id",value:id),URLQueryItem(name:"offset",value:String(offset))])
            req.httpMethod = "PUT"
            req.httpBody = try reader.read(upToCount:8*1024*1024) ?? Data()
            let started = Date()
            let data = try await DriveAPI.response(req)
            let limit = defaults.integer(forKey:"transferLimit")
            if limit > 0 {
                let duration = Double(req.httpBody?.count ?? 0)/Double(limit*1024)
                while Date().timeIntervalSince(started) < duration {
                    try await checkpoint()
                    try await Task.sleep(for:.milliseconds(200))
                }
            }
            step = try JSONDecoder().decode(ProgressReply.self,from:data)
            guard step.path != nil || (step.offset ?? 0) > offset else { throw URLError(.badServerResponse) }
        }
        if backup, let path = step.path {
            let verified = try await client.send("verify",["path":path,"hash":hash])
            guard try JSONDecoder().decode([String:Bool].self,from:verified)["verified"] == true else { throw URLError(.cannotDecodeContentData) }
        }
    }
}

extension MacHome {
    var controls:some View {
        Menu("设置与传输") {
            Button("打开离线目录") { run { NSWorkspace.shared.open(try offlineFolder()) } }
            Button("传输中心") {
                if let client = try? api() {
                    queueRows = defaults.array(forKey:"pending-"+client.scope) as? [[String:String]] ?? []
                    queueOpen = true
                }
            }
            Divider()
            if syncPath.isEmpty {
                Button("选择文件夹开启双向增量同步…") {
                    let panel = NSOpenPanel()
                    panel.canChooseFiles = false; panel.canChooseDirectories = true
                    panel.allowsMultipleSelection = true
                    panel.message = "每五分钟同步文件和最多八层子目录至相册备份/Mac同步。不同内容保留两份，不同步删除。"
                    panel.prompt = "开启同步"
                    if panel.runModal() == .OK,let path = panel.url?.resolvingSymlinksInPath().path,let client = try? api() {
                        let paths = panel.urls.map { $0.resolvingSymlinksInPath().standardizedFileURL.path }
                        guard !paths.contains(where:{ a in a == "/" || paths.contains(where:{ b in a != b && b.hasPrefix(a+"/") }) }) else {
                            status = "请选择互不包含的子目录"; return
                        }
                        defaults.set(paths.filter { $0 != path },forKey:"extraSync-"+client.scope)
                        syncPath = path; defaults.set(path,forKey:"sync-"+client.scope); synchronize()
                    }
                }
            } else {
                Button("立即同步 · "+syncPath) { synchronize() }
                Button("停止自动同步") {
                    if let client = try? api(){
                        defaults.removeObject(forKey:"sync-"+client.scope)
                        defaults.removeObject(forKey:"extraSync-"+client.scope)
                    }
                    syncPath = ""
                }
            }
            Divider()
            Toggle("使用系统验证解锁",isOn:$lock).onChange(of:lock) { _,enabled in
                if enabled && !LAContext().canEvaluatePolicy(.deviceOwnerAuthentication,error:nil) { lock = false; status = "请先设置系统密码" }
            }
            Toggle("传输通知",isOn:$notify).onChange(of:notify) { _,on in
                if on { Task { notify = (try? await UNUserNotificationCenter.current().requestAuthorization(options:[.alert,.sound])) == true } }
            }
            Button(SMAppService.mainApp.status == .enabled ? "关闭登录时启动":"登录时启动") {
                run {
                    if SMAppService.mainApp.status == .enabled { try await SMAppService.mainApp.unregister() }
                    else { try SMAppService.mainApp.register() }
                }
            }
            Button("保留登录并切换账号") {
                if SessionKey.remember(server,token) {
                    SessionKey.clear(); token = ""; syncPath = ""; status = ""
                }
            }
        }
    }
    func authenticate() {
        Task { if (try? await LAContext().evaluatePolicy(.deviceOwnerAuthentication,localizedReason:"打开轻盘")) == true { locked = false } }
    }
    func offlineFolder() throws -> URL {
        let url = try URL.applicationSupportDirectory.appending(path:"QingPan/Offline").appending(path:api().scope)
        try FileManager.default.createDirectory(at:url,withIntermediateDirectories:true)
        return url
    }
    func checkpoint() async throws {
        while paused && !cancelled { try await Task.sleep(for:.milliseconds(250)) }
        if cancelled || token.isEmpty { throw CancellationError() }
        try Task.checkCancellation()
    }
    func retry<T>(_ action:() async throws -> T) async throws -> T {
        for count in 0..<3 {
            try await checkpoint()
            do { return try await action() }
            catch let error as URLError where [.timedOut,.cannotConnectToHost,.networkConnectionLost,.notConnectedToInternet].contains(error.code) {
                status = "连接中断，准备重试"; try await Task.sleep(for:.seconds(2 << count))
            }
        }
        try await checkpoint()
        return try await action()
    }
    func complete(_ text:String) {
        status = text; revision += 1
        if notify {
            let content = UNMutableNotificationContent(); content.title = "轻盘"; content.body = text
            UNUserNotificationCenter.current().add(UNNotificationRequest(identifier:UUID().uuidString,content:content,trigger:nil),withCompletionHandler:nil)
        }
    }
    func enqueue(_ urls:[URL],_ folder:String) {
        guard !busy,let client = try? api() else { return }
        let key = "pending-"+client.scope
        var list = defaults.array(forKey:key) as? [[String:String]] ?? []
        for file in urls where file.isFileURL && file.resolvingSymlinksInPath().standardizedFileURL == file.standardizedFileURL {
            if (try? file.resourceValues(forKeys:[.isRegularFileKey]).isRegularFile) == true {
                list.append(["file":file.path,"dir":folder])
            }
        }
        defaults.set(list,forKey:key); resumeQueue()
    }
    func resumeQueue() {
        run {
            let key = try "pending-"+api().scope
            var list = defaults.array(forKey:key) as? [[String:String]] ?? []
            let count = list.count
            defer { revision += 1 }
            while let job = list.first, let path = job["file"],let folder = job["dir"] {
                let file = URL(fileURLWithPath:path)
                guard file.resolvingSymlinksInPath().path == file.standardizedFileURL.path else { throw URLError(.noPermissionsToReadFile) }
                try await retry { try await upload(file,folder) }
                list.removeFirst(); defaults.set(list,forKey:key)
            }
            complete("上传完成 · \(count) 个文件")
        }
    }
    func synchronize() {
        run {
            let client = try api()
            let paths = [syncPath] + (defaults.stringArray(forKey:"extraSync-"+client.scope) ?? [])
            let snapshot = try await client.library()
            let entries = Dictionary(grouping:snapshot.entries,by:{($0.path as NSString).deletingLastPathComponent})
            var added = 0
            for (index,path) in paths.enumerated() {
                try await checkpoint()
                let local = URL(fileURLWithPath:path,isDirectory:true)
                guard !path.isEmpty,local.resolvingSymlinksInPath().path == local.standardizedFileURL.path else {throw URLError(.noPermissionsToReadFile)}
                let remote = index == 0 ? "相册备份/Mac同步" : "相册备份/Mac同步-"+String(fingerprint(path).prefix(12))
                added += try await syncFolder(local,remote,entries,client,0)
            }
            complete("同步完成 · 本地新增 \(added) 个文件")
        }
    }
    func syncFolder(_ local:URL,_ remote:String,_ entries:[String:[DriveEntry]],_ client:DriveAPI,_ depth:Int) async throws -> Int {
            let fm = FileManager.default
            try await checkpoint()
            let keys:Set<URLResourceKey> = [.isRegularFileKey,.isSymbolicLinkKey,.isDirectoryKey,.isPackageKey]
            guard try local.resourceValues(forKeys:keys).isSymbolicLink == false else {throw URLError(.noPermissionsToReadFile)}
            let files = try fm.contentsOfDirectory(at:local,includingPropertiesForKeys:Array(keys),options:.skipsHiddenFiles)
            var children = Set<String>()
            var hashes = Set<String>()
            for file in files {
                try await checkpoint()
                let flags = try file.resourceValues(forKeys:keys)
                if flags.isDirectory == true && flags.isSymbolicLink == false && flags.isPackage != true {
                    children.insert(file.lastPathComponent)
                }
                guard flags.isRegularFile == true,flags.isSymbolicLink == false else { continue }
                let hash = try await Task.detached { try digest(file) }.value
                hashes.insert(hash.lowercased())
                let key = "syncHash-"+client.scope+fingerprint(remote+"|"+file.path)
                if defaults.string(forKey:key) != hash {
                    try await retry { try await upload(file,remote,backup:true) }
                    defaults.set(hash,forKey:key)
                }
            }
            struct DigestInfo:Decodable { let hash:String }
            var added = 0
            for entry in entries[remote] ?? [] where entry.path == remote+"/"+entry.name {
                try await checkpoint()
                guard !entry.name.isEmpty,!entry.name.hasPrefix("."),!entry.name.contains("/") else { continue }
                if entry.dir { children.insert(entry.name);continue }
                let details = try await client.send("details",query:[URLQueryItem(name:"name",value:entry.path)])
                let hash = try JSONDecoder().decode(DigestInfo.self,from:details).hash.lowercased()
                if hashes.contains(hash) { continue }
                let request = try client.request("file",query:[URLQueryItem(name:"name",value:entry.path)])
                let temp = try await retry { try await downloadFile(request) }
                defer { try? fm.removeItem(at:temp) }
                let check = try await Task.detached { try digest(temp) }.value
                guard check.lowercased() == hash else { throw URLError(.cannotDecodeContentData) }
                var dest = local.appending(path:entry.name)
                if fm.fileExists(atPath:dest.path) { dest = local.appending(path:String(hash.prefix(10))+"-"+entry.name) }
                try fm.copyItem(at:temp,to:dest)
                defaults.set(check,forKey:"syncHash-"+client.scope+fingerprint(remote+"|"+dest.path))
                hashes.insert(hash); added += 1
            }
            if depth < 8 {
                for name in children.sorted() {
                    let child = local.appendingPathComponent(name,isDirectory:true)
                    if !fm.fileExists(atPath:child.path) {try fm.createDirectory(at:child,withIntermediateDirectories:false)}
                    let flags = try child.resourceValues(forKeys:keys)
                    guard flags.isDirectory == true,flags.isSymbolicLink == false,flags.isPackage != true else {continue}
                    added += try await syncFolder(child,remote+"/"+name,entries,client,depth+1)
                }
            }
            return added
    }
}
extension MacHome {
    func downloadFile(_ req:URLRequest) async throws -> URL {
        var head = req
        head.httpMethod = "HEAD"
        let (_,response) = try await DriveAPI.session.data(for:head)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200, let etag = http.value(forHTTPHeaderField:"ETag"), response.expectedContentLength >= 0 else { throw URLError(.badServerResponse) }
        let fm = FileManager.default, folder = try api().cache.appending(path:"Downloads")
        try fm.createDirectory(at:folder,withIntermediateDirectories:true)
        let file = folder.appending(path:fingerprint(token + (req.url?.absoluteString ?? "") + etag))
        if !fm.fileExists(atPath:file.path) { try Data().write(to:file) }
        let handle = try FileHandle(forWritingTo:file)
        defer { try? handle.close() }
        var offset = Int64(try handle.seekToEnd())
        let size = response.expectedContentLength
        guard offset <= size else { throw URLError(.cannotDecodeContentData) }
        while offset < size {
            try await checkpoint()
            let end = min(size-1,offset+4194303)
            var part = req
            part.setValue("bytes=\(offset)-\(end)",forHTTPHeaderField:"Range")
            part.setValue(etag,forHTTPHeaderField:"If-Match")
            let (bytes,reply) = try await DriveAPI.session.data(for:part)
            guard (reply as? HTTPURLResponse)?.statusCode == 206, Int64(bytes.count) == end-offset+1 else { throw URLError(.badServerResponse) }
            try handle.write(contentsOf:bytes)
            offset = end+1
            status = "下载 \(offset*100/size)%"
        }
        status = ""
        return file
    }
}



struct MacPreviewWindow:View {
    let url:URL
    @Environment(\.scenePhase) var phase
    @AppStorage("server") var server = ""
    @AppStorage("lock") var lock = false
    @AppStorage("activeProfile") var activeProfile = ""
    var body:some View {
        Group {
            if let base = try? serverURL(server), !activeProfile.isEmpty,
               DriveAPI(base:base,token:SessionKey.load()).scope == activeProfile,
               url.isFileURL, url.resolvingSymlinksInPath().path.hasPrefix(URL.cachesDirectory.appending(path:"QingPan").appending(path:activeProfile).resolvingSymlinksInPath().path+"/"),
               !lock {
                MacQuickLook(url:url)
            } else {Text("预览已锁定")}
        }.frame(minWidth:480,minHeight:320)
    }
}
struct MacQuickLook:NSViewRepresentable {
    let url:URL
    func makeNSView(context:Context)->QLPreviewView { QLPreviewView(frame:.zero,style:.normal)! }
    func updateNSView(_ view:QLPreviewView,context:Context) {view.previewItem = url as NSURL}
}
