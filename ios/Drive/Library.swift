import SwiftUI
import Security
import CryptoKit

let defaults = UserDefaults.standard
func digest(_ url: URL) throws -> String {
    let handle = try FileHandle(forReadingFrom: url)
    defer { try? handle.close() }
    var h = SHA256()
    while let bytes = try handle.read(upToCount: 1048576), !bytes.isEmpty {
        try Task.checkCancellation()
        h.update(data: bytes)
    }
    return h.finalize().map { String(format: "%02x", $0) }.joined()
}

final class NoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
}

func serverURL(_ address: String) throws -> URL {
    let raw = address.trimmingCharacters(in: .whitespacesAndNewlines)
    guard var u = URLComponents(string: raw.contains("://") ? raw : "http://" + raw),
          ["http","https"].contains(u.scheme ?? ""), u.user == nil, u.password == nil,
          let host = u.host else { throw URLError(.badURL) }
    let parts = host.split(separator: ".").compactMap { UInt8($0) }
    guard parts.count == 4, parts.map({ String($0) }).joined(separator: ".") == host,
          parts[0] == 10 || (parts[0] == 192 && parts[1] == 168) ||
          (parts[0] == 172 && (16...31).contains(parts[1])) else { throw URLError(.badURL) }
    u.port = u.port ?? 8788
    guard let port = u.port, (1...65535).contains(port) else { throw URLError(.badURL) }
    u.path = "/"
    u.query = nil
    u.fragment = nil
    guard let result = u.url else { throw URLError(.badURL) }
    return result
}

enum SessionKey {
    static let query: [String:Any] = [
        kSecClass as String:kSecClassGenericPassword,
        kSecAttrService as String:Bundle.main.bundleIdentifier ?? "QingPan",
        kSecAttrAccount as String:"paired-device"
    ]
    static func load() -> String {
        var search = query
        search[kSecReturnData as String] = true
        var item: CFTypeRef?
        if SecItemCopyMatching(search as CFDictionary, &item) == errSecSuccess,
           let data = item as? Data, let value = String(data:data, encoding:.utf8) {
            return value
        }
        if let legacy = defaults.string(forKey:"credential"), !legacy.isEmpty, store(legacy) { return legacy }
        return ""
    }
    static func store(_ value: String) -> Bool {
        var attrs = query
        attrs[kSecValueData as String] = Data(value.utf8)
        attrs[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let result = SecItemAdd(attrs as CFDictionary,nil)
        if result == errSecDuplicateItem {
            let changes = [kSecValueData as String: Data(value.utf8)]
            guard SecItemUpdate(query as CFDictionary,changes as CFDictionary) == errSecSuccess else { return false }
        } else if result != errSecSuccess { return false }
        defaults.removeObject(forKey:"credential")
        return true
    }
    static var profiles:[String:String] { defaults.dictionary(forKey:"savedServers") as? [String:String] ?? [:] }
    static func remember(_ address:String,_ token:String) -> Bool {
        guard !token.isEmpty, let base = try? serverURL(address) else { return false }
        let key = fingerprint(base.absoluteString+"|"+token)
        var record = query
        record[kSecAttrAccount as String] = key
        record[kSecValueData as String] = Data(token.utf8)
        record[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let result = SecItemAdd(record as CFDictionary,nil)
        guard result == errSecSuccess || result == errSecDuplicateItem else { return false }
        var all = profiles; all[key] = base.absoluteString
        defaults.set(all,forKey:"savedServers")
        return true
    }
    static func restore(_ key:String) -> String? {
        var record = query
        record[kSecAttrAccount as String] = key
        record[kSecReturnData as String] = true
        var item:CFTypeRef?
        guard let base = profiles[key], SecItemCopyMatching(record as CFDictionary,&item) == errSecSuccess,
              let data = item as? Data, let value = String(data:data,encoding:.utf8),
              fingerprint(base+"|"+value)==key, store(value) else { return nil }
        return value
    }
    static func removeProfile(_ key:String) {
        var record = query
        record[kSecAttrAccount as String] = key
        SecItemDelete(record as CFDictionary)
        var all = profiles; all.removeValue(forKey:key); defaults.set(all,forKey:"savedServers")
    }
    static func clear() {
        SecItemDelete(query as CFDictionary)
        defaults.removeObject(forKey:"credential")
    }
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


struct DriveEntry: Codable, Identifiable {
    let recent,time,taken:Int64?
    let path, name: String
    let dir: Bool
    let size: Int64
    let star: Bool?
    private let trashID: String?
    enum CodingKeys:String,CodingKey { case recent,time,taken,path,name,dir,size,star,live,trashID = "id" }
    let live:String?
    var id:String { trashID ?? path }
    var key:String { id }
}
struct LibrarySnapshot: Codable {
    let entries, trash: [DriveEntry]
    let write: Bool
    let user: String
    let free: Int64
}
struct RequestFailure: LocalizedError {
    var text: String
    var errorDescription: String? { text }
}
struct DriveAPI {
    let base: URL
    let token: String
    static let session = URLSession(configuration: .ephemeral, delegate: NoRedirect(), delegateQueue: nil)
    func request(_ endpoint: String, query: [URLQueryItem] = []) throws -> URLRequest {
        guard var url = URLComponents(url:base.appending(path:endpoint),resolvingAgainstBaseURL:false) else { throw URLError(.badURL) }
        if !query.isEmpty {
            url.queryItems = query
            url.percentEncodedQuery = url.percentEncodedQuery?.replacingOccurrences(of:"+",with:"%2B")
        }
        guard let final = url.url else { throw URLError(.badURL) }
        var req = URLRequest(url:final)
        req.httpShouldHandleCookies = false
        req.allowsCellularAccess = false
        if !token.isEmpty { req.setValue("Bearer " + token,forHTTPHeaderField:"Authorization") }
        return req
    }
    func send(_ route: String, _ json: [String:Any]? = nil, query: [URLQueryItem] = []) async throws -> Data {
        var req = try request(route,query:query)
        if let json {
            req.httpMethod = "POST"
            req.setValue("application/json",forHTTPHeaderField:"Content-Type")
            req.httpBody = try JSONSerialization.data(withJSONObject:json)
        }
        return try await Self.response(req)
    }
    static func response(_ req: URLRequest) async throws -> Data {
        let (data,reply) = try await session.data(for:req)
        let status = (reply as? HTTPURLResponse)?.statusCode ?? 0
        if status == 401 { throw URLError(.userAuthenticationRequired) }
        guard (200..<300).contains(status) else {
            let message = try? JSONDecoder().decode([String:String].self,from:data)
            throw RequestFailure(text:message?["error"] ?? "服务器返回 \(status)")
        }
        return data
    }
}

private struct CachedLibrary:Codable {
    let revision:String
    let snapshot:LibrarySnapshot
}
private struct LibraryPage:Decodable {
    let revision,next:String
    let reset:Bool
    let removed,removedTrash:[String]
}
extension DriveAPI {
    // The cache is a delta base only. Never show a previous pairing before authorization.
    func library() async throws -> LibrarySnapshot {
        let location = cache.appending(path:"library-v3.json")
        let decoder = JSONDecoder()
        let previous = try? decoder.decode(CachedLibrary.self,from:Data(contentsOf:location))
        struct Header:Decodable { let restart:Bool?;let revision:String? }
        for _ in 0..<2 {
            var args = [URLQueryItem(name:"deep",value:"1"),URLQueryItem(name:"sync",value:"1"),
                        URLQueryItem(name:"limit",value:"256"),URLQueryItem(name:"since",value:previous?.revision ?? "")]
            var entries:[String:DriveEntry] = [:],trash:[String:DriveEntry] = [:]
            var cursors = Set<String>()
            var first:LibraryPage?
            while true {
                try Task.checkCancellation()
                let data = try await send("files",query:args)
                let header = try decoder.decode(Header.self,from:data)
                if header.restart == true {break}
                let page = try decoder.decode(LibrarySnapshot.self,from:data)
                if header.revision == nil && first == nil {return page}
                let info = try decoder.decode(LibraryPage.self,from:data)
                guard !info.revision.isEmpty else {throw URLError(.badServerResponse)}
                if let first {
                    guard first.revision == info.revision && first.reset == info.reset else {throw URLError(.badServerResponse)}
                } else {
                    first = info
                    if !info.reset {
                        guard let previous else {throw URLError(.badServerResponse)}
                        if previous.revision == info.revision && info.next.isEmpty &&
                           page.entries.isEmpty && page.trash.isEmpty && info.removed.isEmpty && info.removedTrash.isEmpty {
                            return LibrarySnapshot(entries:previous.snapshot.entries,trash:previous.snapshot.trash,
                                                   write:page.write,user:page.user,free:page.free)
                        }
                        for item in previous.snapshot.entries {entries[item.path] = item}
                        for item in previous.snapshot.trash {trash[item.key] = item}
                    }
                }
                for key in info.removed {entries.removeValue(forKey:key)}
                for key in info.removedTrash {trash.removeValue(forKey:key)}
                for item in page.entries {entries[item.path] = item}
                for item in page.trash {trash[item.key] = item}
                if info.next.isEmpty {
                    let snapshot = LibrarySnapshot(entries:Array(entries.values),trash:Array(trash.values),
                                                   write:page.write,user:page.user,free:page.free)
                    try Task.checkCancellation()
                    if let bytes = try? JSONEncoder().encode(CachedLibrary(revision:info.revision,snapshot:snapshot)) {
                        try? FileManager.default.createDirectory(at:cache,withIntermediateDirectories:true)
                        try? bytes.write(to:location,options:.atomic)
                    }
                    return snapshot
                }
                guard cursors.insert(info.next).inserted else {throw URLError(.badServerResponse)}
                args = [URLQueryItem(name:"sync",value:"1"),URLQueryItem(name:"cursor",value:info.next)]
            }
        }
        throw RequestFailure(text:"文件列表已过期，请重新刷新")
    }
}

struct LibraryView: View {
    let base: URL
    let token: String
    let revision: Int
    let upload: (String)->Void
    let download: (DriveEntry,Bool)->Void
    let expired: ()->Void
    @Environment(\.scenePhase) private var scenePhase
    @State private var snapshot: LibrarySnapshot?
    @State private var folder = ""
    @State private var section = 0
    @State private var query = ""
    @State private var error = ""
    @State private var editor = ""
    @State private var input = ""
    @State private var selected: DriveEntry?
    @State private var confirm = false
    @State private var serial = 0
    private var api: DriveAPI { DriveAPI(base:base,token:token) }

    @State private var chosen = Set<String>()
    @State private var selecting = false
    @State private var preview: DriveEntry?
    @State private var tool = ""
    @State private var target = ""
    @AppStorage("grid") private var grid = false
    @AppStorage("order") private var order = 0
    @State private var kind = 0
    private var rows: [DriveEntry] {
        guard let snapshot else { return [] }
        let items = (section == 3 ? snapshot.trash : snapshot.entries).filter { item in
            if !query.isEmpty && !item.name.localizedCaseInsensitiveContains(query) { return false }
            if kind != 0 && kind != item.kind { return false }
            switch section {
            case 1: return item.kind == 1 || item.kind == 2
            case 2: return item.star == true
            case 3: return true
            case 4: return (item.recent ?? 0) > 0
            default: return !query.isEmpty || (item.path as NSString).deletingLastPathComponent == folder
            }
        }
        return items.sorted { a,b in
            if section == 1 && order == 0 {
                let lhs = (a.taken ?? 0) > 0 ? a.taken : a.time
                let rhs = (b.taken ?? 0) > 0 ? b.taken : b.time
                if lhs != rhs { return (lhs ?? 0) > (rhs ?? 0) }
            }
            if section == 4 { return (a.recent ?? 0) > (b.recent ?? 0) }
            if a.dir != b.dir { return a.dir }
            if order == 1 { return a.name.localizedStandardCompare(b.name) == .orderedAscending }
            if order == 2 { return a.size > b.size }
            return a.date > b.date
        }
    }
    @MainActor func refresh() async {
        serial += 1
        let ticket = serial
        do {
            let result = try await api.library()
            guard serial == ticket, !Task.isCancelled else { return }
            snapshot = result
            if !result.entries.contains(where:{$0.dir && $0.path == folder}) { folder = "" }
            error = ""
        } catch URLError.userAuthenticationRequired { expired() }
        catch { if !Task.isCancelled { self.error = error.localizedDescription } }
    }
    func perform(_ op:String,_ item:DriveEntry? = nil) {
        let paths = item.map{[$0.key]} ?? Array(chosen)
        let payload: [String:Any] = ["op":op,"paths":paths,"name":input,"target":op == "mkdir" ? folder:target]
        Task {
            do { _ = try await api.send("action",payload); chosen.removeAll(); selecting = false; await refresh() }
            catch URLError.userAuthenticationRequired { expired() }
            catch { self.error = error.localizedDescription }
        }
    }
    func open(_ entry:DriveEntry) {
        if selecting {
            if !chosen.insert(entry.key).inserted { chosen.remove(entry.key) }
        } else if section == 3 { return }
        else if entry.dir { section = 0; folder = entry.path; query = ""; kind = 0 }
        else {
            preview = entry
            Task { _ = try? await api.send("action",["op":"recent","paths":[entry.path]]) }
        }
    }
    func destination(_ name:String,_ item:DriveEntry?) { selected = item; target = folder; tool = name }
    @ViewBuilder func actions(_ entry:DriveEntry) -> some View {
        if section != 3 {
            Button(entry.dir ? "下载 ZIP" : "下载") { download(entry,false) }
            if entry.dir { Button("离线保存目录 ZIP") { download(entry,true) } }
            if !entry.dir {
                Button("保存到离线文件") { download(entry,true) }
                Button("版本与分享") { selected = entry; tool = "版本与分享" }
                if api.base.scheme == "https" && snapshot?.write == true {
                    Button("加密复制到保险箱") { selected = entry; tool = "保险箱" }
                }
            }
            Button(entry.star == true ? "取消收藏":"加入收藏") { perform("star",entry) }
            if snapshot?.write == true {
                Button("重命名") { selected = entry; input = entry.name; editor = "重命名" }
                Button("移动") { destination("移动",entry) }
                Button("复制") { destination("复制",entry) }
            }
        } else if snapshot?.write == true { Button("恢复") { perform("restore",entry) } }
        if snapshot?.write == true {
            Button(section == 3 ? "永久删除":"移入回收站",role:.destructive) { selected = entry; confirm = true }
        }
    }
    func cell(_ item:DriveEntry, tiled:Bool) -> some View {
        HStack {
            Button { open(item) } label: {
                let layout = tiled ? AnyLayout(VStackLayout()) : AnyLayout(HStackLayout())
                layout {
                    if selecting { Image(systemName:chosen.contains(item.key) ? "checkmark.circle.fill":"circle") }
                    Thumbnail(api:api,entry:item,large:tiled && section != 3,trash:section == 3)
                    VStack(alignment:.leading) {
                        Text(item.name).lineLimit(1)
                        Text(item.dir ? "文件夹":ByteCountFormatter.string(fromByteCount:item.size,countStyle:.file)).font(.caption).foregroundStyle(.secondary)
                    }
                    if !tiled { Spacer() }
                }.contentShape(Rectangle())
            }.buttonStyle(.plain)
            if item.star == true { Image(systemName:"star.fill").foregroundStyle(.orange) }
            if !selecting { Menu { actions(item) } label: { Image(systemName:"ellipsis.circle") } }
        }.padding(6).contextMenu { actions(item) }
    }
    @ViewBuilder var files:some View {
        let items = rows
        if items.isEmpty { ContentUnavailableView("暂无文件",systemImage:"folder") }
        else if grid || section == 1 {
            ScrollView {
                LazyVGrid(columns:[GridItem(.adaptive(minimum:165))],spacing:14) {
                    ForEach(items,id:\.key) { cell($0,tiled:true) }
                }.padding(8)
            }.refreshable { await refresh() }
        } else {
            List(items,id:\.key) { cell($0,tiled:false) }.refreshable { await refresh() }
        }
    }
    var commands:some View {
        Menu {
            Button(selecting ? "完成选择":"多选") { selecting.toggle();chosen.removeAll() }
            Toggle("网格视图",isOn:$grid)
            Picker("排序",selection:$order) { Text("日期").tag(0);Text("名称").tag(1);Text("大小").tag(2) }
            Picker("类型",selection:$kind) {
                ForEach(0..<6,id:\.self) { Text(["全部","图片","视频","音频","文档","文件夹"][$0]).tag($0) }
            }
            Divider()
            ForEach(["传输历史","有效分享","保险箱","照片整理","缓存与限速"],id:\.self) { name in
                Button(name) { selected = nil; tool = name }
            }
        } label: { Label("更多",systemImage:"ellipsis.circle") }
    }
    @ViewBuilder var batch:some View {
        if selecting {
            HStack {
                Text("已选 \(chosen.count)")
                if snapshot?.write == true {
                    if section != 3 {
                        Button("移动") { destination("移动",nil) }
                        Button("复制") { destination("复制",nil) }
                    } else { Button("恢复") { perform("restore") } }
                    Button("删除",role:.destructive) { selected = nil; confirm = true }
                }
            }.disabled(chosen.isEmpty)
        }
    }
    var body: some View {
        NavigationStack {
            VStack(spacing:8) {
                Picker("分类",selection:$section) {
                    Text("文件").tag(0); Text("相册").tag(1); Text("收藏").tag(2);Text("最近").tag(4);Text("回收站").tag(3)
                }.pickerStyle(.segmented).padding(.horizontal)
                .onChange(of:section) { _,_ in chosen.removeAll();selecting = false;kind = 0 }
                if section == 0 && !folder.isEmpty {
                    Button { folder = (folder as NSString).deletingLastPathComponent; query = "" } label: {
                        Label(folder,systemImage:"chevron.up").lineLimit(1)
                    }
                }
                if !error.isEmpty { Text(error).foregroundStyle(.red) }
                batch
                files
                if let s = snapshot {
                    DisclosureGroup("文件统计 · \(s.entries.count) 项") {
                        ForEach(1...4,id:\.self) { type in
                            let group = s.entries.filter { !$0.dir && $0.kind == type }
                            let bytes = group.reduce(Int64(0)) { $0 + $1.size }
                            LabeledContent(["图片","视频","音频","其他"][type-1],
                                value:"\(group.count) 项 · " + ByteCountFormatter.string(fromByteCount:bytes,countStyle:.file))
                        }
                    }.font(.caption)
                    Text("\(s.user)    ·    可用空间 " + ByteCountFormatter.string(fromByteCount:s.free,countStyle:.file)).font(.caption).foregroundStyle(.secondary)
                }
            }
            .navigationTitle("轻盘")
            .searchable(text:$query,prompt:"搜索文件")
            .toolbar {
                Button { Task { await refresh() } } label: { Label("刷新",systemImage:"arrow.clockwise") }
                if snapshot?.write == true && section == 0 {
                    Button { selected = nil; input = ""; editor = "新建文件夹" } label: { Label("新建文件夹",systemImage:"folder.badge.plus") }
                    Button { upload(folder) } label: { Label("上传",systemImage:"arrow.up.circle.fill") }
                }
                commands
            }
            .alert(editor,isPresented:Binding(get:{!editor.isEmpty},set:{if !$0 { editor = "" }})) {
                TextField("名称",text:$input)
                Button("保存") { perform(selected == nil ? "mkdir":"rename",selected) }.disabled(input.isEmpty)
                Button("取消",role:.cancel) {}
            }
            .confirmationDialog(section == 3 ? "永久删除后无法恢复":"移入回收站？",isPresented:$confirm,titleVisibility:.visible) {
                Button(section == 3 ? "永久删除":"移入回收站",role:.destructive) { perform(section == 3 ? "purge":"trash",selected) }
            }
            .sheet(item:$preview,onDismiss:{Task { await refresh() }}) { entry in
                NativePreview(api:api,entry:entry,photos:rows.filter{$0.kind == 1 || $0.kind == 2})
            }
            .sheet(isPresented:Binding(get:{!tool.isEmpty},set:{if !$0 {tool = ""}}),onDismiss:{Task { await refresh() }}) {
                if tool == "移动" || tool == "复制" {
                    VStack {
                        Text(tool + "到").font(.headline)
                        Picker("目标目录",selection:$target) {
                            Text("根目录").tag("")
                            ForEach(snapshot?.entries.filter{$0.dir} ?? [],id:\.path) { Text($0.path).tag($0.path) }
                        }
                        Button("确认") { perform(tool == "移动" ? "move":"copy",selected);tool = "" }
                        Button("取消") { tool = "" }
                    }.padding(32)
                } else { LibraryTools(api:api,title:tool,entry:selected,writable:snapshot?.write == true) }
            }
            .task(id:revision) {
                struct Change: Decodable { let stamp:String }
                func stamp() async throws -> String {
                    let data = try await api.send("changes")
                    return try JSONDecoder().decode(Change.self,from:data).stamp
                }
                var last = try? await stamp()
                await refresh()
                while !Task.isCancelled {
                    do { try await Task.sleep(for:.seconds(8)) } catch { return }
                    guard scenePhase == .active, let current = try? await stamp(), current != last else { continue }
                    await refresh()
                    if error.isEmpty { last = current }
                }
            }
        }
    }
}


import AVKit
import QuickLook
import LocalAuthentication
#if os(macOS)
import AppKit
typealias PlatformImage = NSImage
#else
import UIKit
typealias PlatformImage = UIImage
#endif

extension DriveEntry {
    var date:Int64 { (taken ?? 0) > 0 ? (taken ?? 0) : (time ?? 0) }
    var ext:String { (name as NSString).pathExtension.lowercased() }
    var kind:Int {
        if dir { return 5 }
        if ["jpg","jpeg","png","gif","heic","heif","bmp","avif","webp"].contains(ext) {return 1}
        if ["mp4","m4v","mov","avi","mkv","webm"].contains(ext) {return 2}
        if ["wav","aac","flac","mp3","m4a","ogg"].contains(ext) {return 3}
        return 4
    }
    var symbol:String { ["doc","photo","film","music.note","doc.text","folder.fill"][kind] }
}
func fingerprint(_ s:String)->String { SHA256.hash(data:Data(s.utf8)).map{String(format:"%02x",$0)}.joined() }
extension DriveAPI {
    var scope:String { fingerprint(base.absoluteString+"|"+token) }
    var cache:URL { URL.cachesDirectory.appending(path:"QingPan").appending(path:scope) }
    func local(_ e:DriveEntry, thumb:Bool = false) async throws -> URL {
        guard e.name == (e.name as NSString).lastPathComponent,!["",".","..","/"].contains(e.name) else { throw URLError(.badURL) }
        let folder = cache.appending(path:fingerprint(e.path+"|\(e.time ?? 0)|\(e.size)|\(thumb)"))
        let file = folder.appending(path:thumb ? "preview.jpg":e.name)
        if FileManager.default.fileExists(atPath:file.path) { return file }
        var q = [URLQueryItem(name:"name",value:e.path),URLQueryItem(name:"view",value:"1")]
        if thumb { q.append(URLQueryItem(name:"thumb",value:"1")) }
        let (tmp,reply) = try await Self.session.download(for:request("file",query:q))
        guard (reply as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        try Task.checkCancellation()
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        if !FileManager.default.fileExists(atPath:file.path) { try FileManager.default.moveItem(at:tmp,to:file) }
        return file
    }
}
struct Thumbnail:View {
    let api:DriveAPI
    let entry:DriveEntry
    let large,trash:Bool
    @State private var image:PlatformImage?
    var body:some View {
        Group {
            if let image {
                #if os(macOS)
                Image(nsImage:image).resizable().scaledToFill()
                #else
                Image(uiImage:image).resizable().scaledToFill()
                #endif
            } else { Image(systemName:entry.symbol).font(.title2).foregroundStyle(.blue) }
        }.frame(width:large ? 108:38,height:large ? 96:38).clipShape(RoundedRectangle(cornerRadius:8))
        .task(id:entry.path) {
            if !trash && entry.kind == 1,let f = try? await api.local(entry,thumb:true) { image = PlatformImage(contentsOfFile:f.path) }
        }
    }
}
struct NativePreview:View {
    #if os(macOS)
    @Environment(\.openWindow) private var openWindow
    #endif
    let api:DriveAPI
    let entry:DriveEntry
    let photos:[DriveEntry]
    @Environment(\.dismiss) var dismiss
    @State private var current:DriveEntry?
    @State private var local:URL?
    @State private var quick:URL?
    @State private var image:PlatformImage?
    @State private var player:AVPlayer?
    @State private var zoom:CGFloat = 1
    @State private var rate:Float = 1
    @State private var error = ""
    var file:DriveEntry { current ?? entry }
    var positionKey:String { "play-"+api.scope+fingerprint(file.path) }
    func stop() {
        if let player {
            let sec = player.currentTime().seconds
            if sec.isFinite { defaults.set(sec,forKey:positionKey) }
            player.pause()
        }
        player = nil
    }
    func step(_ delta:Int) {
        guard let i = photos.firstIndex(where:{$0.path == file.path}),photos.indices.contains(i+delta) else { return }
        image = nil; local = nil; zoom = 1; current = photos[i+delta]
    }
    var body:some View {
        VStack {
            HStack { Text(file.name).lineLimit(1);Spacer();Button("完成"){dismiss()} }
            Spacer()
            #if os(macOS)
            if let local { Button("在独立窗口打开") { openWindow(id:"preview",value:local) } }
            #endif
            if let displayed = image {
                if let group = file.live,!group.isEmpty,let companion = photos.first(where:{$0.live == group && $0.kind == 2}) {
                    Button("播放动态照片") { image = nil; local = nil; current = companion }
                }
                Group {
                    #if os(macOS)
                    Image(nsImage:displayed).resizable().scaledToFit()
                    #else
                    Image(uiImage:displayed).resizable().scaledToFit()
                    #endif
                }.scaleEffect(zoom).gesture(MagnificationGesture().onChanged{zoom = min(5,max(1,$0))})
                .simultaneousGesture(DragGesture().onEnded{v in if abs(v.translation.width)>60 {step(v.translation.width<0 ? 1:-1)} })
                HStack { Button("上一张"){step(-1)}; Button("原始比例"){zoom = 1}; Button("下一张"){step(1)} }
            } else if let player {
                VideoPlayer(player:player)
                Picker("倍速",selection:$rate) {
                    ForEach([Float(0.5),1,1.25,1.5,2],id:\.self){Text(String($0)+"×").tag($0)}
                }.pickerStyle(.segmented).onChange(of:rate){_,v in player.rate = v}
            } else if let local {
                Button("使用系统快速查看"){quick = local}
            } else if !error.isEmpty { Text(error) }
            else { ProgressView("正在准备预览") }
            Spacer()
        }.padding().frame(minWidth:300,minHeight:360)
        .quickLookPreview($quick)
        .task(id:file.path) {
            error = ""
            do {
                let url: URL
                if (file.kind == 2 || file.kind == 3),
                   let data = try? await api.send("stream", ["path":file.path]),
                   let reply = try? JSONDecoder().decode([String:String].self,from:data),
                   let ticket = reply["ticket"], ticket.count == 64, ticket.allSatisfy({ $0.isHexDigit }) {
                    url = api.base.appendingPathComponent("stream").appendingPathComponent(ticket)
                } else {
                    url = try await api.local(file)
                    try Task.checkCancellation()
                    local = url
                }
                try Task.checkCancellation()
                if file.kind == 1 {image = PlatformImage(contentsOfFile:url.path)}
                if file.kind == 2 || file.kind == 3 {
                    let p = AVPlayer(url:url)
                    player = p
                    p.seek(to:CMTime(seconds:defaults.double(forKey:positionKey),preferredTimescale:600))
                    p.play()
                } else if image == nil {quick = url}
            } catch { if !Task.isCancelled {self.error = error.localizedDescription} }
        }.onDisappear { stop() }
    }
}
struct Record:Decodable {
    var id,name,p,path,event,state,hash:String?
    var time,expires,size,bytes:Int64?
}
struct LibraryTools:View {
    let api:DriveAPI
    let title:String
    let entry:DriveEntry?
    let writable:Bool
    @Environment(\.dismiss) var dismiss
    @State private var records:[Record] = []
    @State private var message = ""
    @State private var pin = ""
    @State private var sharePin = ""
    @State private var maximum = 0
    @State private var hours = 24
    @State private var link = ""
    @State private var quick:URL?
    @State private var secret:URL?
    @State private var pending:String?
    @State private var pendingID = ""
    @AppStorage("transferLimit") private var limit = 0
    var args:[URLQueryItem] { [URLQueryItem(name:"name",value:entry?.path)] }
    func run(_ op:String = "",_ id:String = "") async {
        do {
            message = "正在处理…"
            var data:Data?
            switch title {
            case "传输历史":data = try await api.send("history")
            case "有效分享":
                data = try await api.send("share",["op":op.isEmpty ? "list":op,"id":id])
            case "版本与分享":
                guard let entry else {return}
                if op=="create" {
                    let reply = try await api.send(sharePin.isEmpty && maximum == 0 ? "share":"share/limited",["op":"create","p":entry.path,"hours":hours,"pin":sharePin,"maximum":maximum])
                    link = try JSONDecoder().decode([String:String].self,from:reply)["link"] ?? ""
                } else if op=="extract" {
                    _ = try await api.send("extract",[:],query:args)
                } else if !op.isEmpty {
                    _ = try await api.send("version",["op":op,"id":id],query:args)
                }
                struct Details:Decodable { let versions:[Record];let hash:String }
                let result = try JSONDecoder().decode(Details.self,from:await api.send("details",query:args))
                records = result.versions;message = (op=="extract" ? "解压完成\n":"")+"SHA-256 · "+result.hash;return
            case "保险箱":
                guard api.base.scheme == "https" else {message = "保险箱需要 HTTPS";return}
                guard !op.isEmpty else {message = "请输入独立保险箱密码";return}
                var payload:[String:Any] = ["op":op,"id":id,"password":pin]
                if op=="seal" {payload["p"] = entry?.path}
                let reply = try await api.send("vault",payload)
                if op=="read" {
                    let filename = records.first{$0.id == id}?.name ?? "文件"
                    guard (filename as NSString).lastPathComponent == filename,!["",".","..","/"].contains(filename) else {throw URLError(.badURL)}
                    let folder = URL.temporaryDirectory.appending(path:UUID().uuidString)
                    try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
                    let url = folder.appending(path:filename)
                    try reply.write(to:url,options:.atomic)
                    if let prior = secret {try? FileManager.default.removeItem(at:prior)}
                    secret = url;quick = url
                }
                data = try await api.send("vault",["op":"list","password":pin])
            case "照片整理":
                let raw = try await api.send("photos")
                let obj = try JSONSerialization.jsonObject(with:raw) as? [String:Any]
                var lines:[String] = []
                for (key,name) in [("duplicates","相同照片"),("similar","相似候选")] {
                    for group in obj?[key] as? [[String]] ?? [] {lines.append(name+"\n"+group.joined(separator:"\n"))}
                }
                for group in obj?["places"] as? [[Any]] ?? [] where group.count==2 {
                    lines.append((group[0] as? String ?? "")+"\n"+((group[1] as? [String]) ?? []).joined(separator:"\n"))
                }
                message = lines.isEmpty ? "暂无分组":lines.joined(separator:"\n\n");return
            default:
                if op=="clear",FileManager.default.fileExists(atPath:api.cache.path){try FileManager.default.removeItem(at:api.cache)}
                let items = FileManager.default.enumerator(at:api.cache,includingPropertiesForKeys:[.fileSizeKey])
                var sum:Int64 = 0
                while let url = items?.nextObject() as? URL {sum += Int64((try? url.resourceValues(forKeys:[.fileSizeKey]).fileSize) ?? 0)}
                message = "预览缓存 · "+ByteCountFormatter.string(fromByteCount:sum,countStyle:.file);return
            }
            if let data {records = try JSONDecoder().decode([Record].self,from:data)}
            message = records.isEmpty ? "暂无记录":""
        } catch { message = error.localizedDescription }
    }
    func action(_ label:String,_ op:String,_ id:String = "",danger:Bool = false) -> some View {
        Button(label,role:danger ? .destructive:nil) {
            if danger {pendingID = id;pending = op}
            else {Task {await run(op,id)}}
        }.buttonStyle(.borderless)
    }
    @ViewBuilder var controls:some View {
        if title=="保险箱" && api.base.scheme=="https" {
            SecureField("保险箱独立密码",text:$pin)
            action("解锁","list")
            if writable {action("首次创建","init");if entry != nil {action("加密复制","seal")}}
        } else if title=="版本与分享" && writable {
            Stepper("有效期 \(hours) 小时",value:$hours,in:1...168)
            SecureField("六位数字提取码（可选）",text:$sharePin)
            Stepper(maximum == 0 ? "不限下载次数" : "最多下载 \(maximum) 次",value:$maximum,in:0...100)
            action("生成局域网分享链接","create")
            if !link.isEmpty { Text(link).textSelection(.enabled);ShareLink(item:link) }
            action("保存当前版本","save")
            if entry?.ext=="zip" {action("解压到当前目录","extract")}
        } else if title=="缓存与限速" {
            action("清理预览缓存","clear",danger:true)
            Picker("上传限速（每任务）",selection:$limit){
                Text("不限").tag(0)
                ForEach([512,1024,2048,4096,8192],id:\.self){Text("\($0) KiB/s").tag($0)}
            }
        }
    }
    @ViewBuilder func row(_ r:Record)->some View {
        let id = r.id ?? ""
        VStack(alignment:.leading,spacing:8) {
            Text([r.event,r.name,r.path,r.p,r.state].compactMap{$0}.joined(separator:" · "))
            Text(Date(timeIntervalSince1970:Double(r.expires ?? r.time ?? 0)/1000),format:.dateTime).font(.caption)
            if title=="有效分享" {action("撤销分享","cancel",id,danger:true)}
            if title=="保险箱" {action("解密预览","read",id);if writable {action("删除加密副本","remove",id,danger:true)}}
            if title=="版本与分享" && writable {action("回滚","restore",id,danger:true);action("永久删除版本","delete",id,danger:true)}
        }
    }
    var body:some View {
        NavigationStack {
            List {
                controls
                if !message.isEmpty { Text(message).textSelection(.enabled) }
                ForEach(records.indices,id:\.self){row(records[$0])}
            }.navigationTitle(title).toolbar{Button("完成"){dismiss()}}
        }.frame(minWidth:310,minHeight:400)
        .quickLookPreview($quick)
        .task{await run()}
        .onDisappear{pin = "";sharePin = "";if let secret {try? FileManager.default.removeItem(at:secret)}}
        .confirmationDialog("确认执行此操作？",isPresented:Binding(get:{pending != nil},set:{if !$0 {pending = nil}}),titleVisibility:.visible){
            Button("确认",role:.destructive){if let op = pending {Task{await run(op,pendingID)}}}
        }
    }
}

