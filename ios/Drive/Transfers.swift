
import Foundation
import Combine
import Security
import UserNotifications
import Photos
import CryptoKit
import BackgroundTasks
import UIKit
import Network

let defaults = UserDefaults.standard
let fm = FileManager.default
let appRoot = URL.applicationSupportDirectory.appending(path: "QingPan")
let groupID = "group." + (Bundle.main.bundleIdentifier ?? "com.localdrive.qingpan")
let taskID = "com.localdrive.qingpan.backup"

func directory(_ url: URL) throws -> URL {
    try fm.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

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

struct Transfer: Codable, Identifiable {
    var id = UUID().uuidString
    let name: String
    let dir: String
    let hash: String
    let size: Int
    let taken: Int64
    let asset: String?
    var account: String
    var live: String?
    var paused = false
    var error: String?
    var offset = 0
    var remoteID: String?
    var folder: URL { appRoot.appending(path: id) }
    var file: URL { folder.appending(path: "original") }
    var chunk: URL { folder.appending(path: "chunk") }
}

struct ProgressReply: Decodable {
    let id: String?
    let offset: Int?
    let path: String?
    let error: String?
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
    u.port = u.port ?? 8787
    u.path = "/"
    u.query = nil
    u.fragment = nil
    guard let result = u.url else { throw URLError(.badURL) }
    return result
}

@MainActor
final class Transfers: NSObject, ObservableObject, URLSessionDataDelegate {
    static let shared = Transfers()
    @Published var jobs: [Transfer] = [] {
        didSet { persist() }
    }
    @Published var message = ""
    @Published var scanning = false
    @Published var revision = 0
    @Published var wifi = false
    @Published var speed = ""
    private var active = Set<String>()
    private var lastStart: [String:Date] = [:]
    private var transient = Set<String>()
    private var responses: [Int:Data] = [:]
    private var reconnecting = true
    private var importing = false
    private let monitor = NWPathMonitor(requiredInterfaceType: .wifi)
    var completion: (() -> Void)?
    var account: String { let token = SessionKey.load(); return token.isEmpty ? "" : identifier(token) }
    var address: String { defaults.string(forKey: "server") ?? "" }
    var offline: URL { appRoot.appending(path: "Offline").appending(path: account) }
    let foreground = URLSession(configuration: .ephemeral, delegate: NoRedirect(), delegateQueue: nil)
    lazy var background: URLSession = {
        let c = URLSessionConfiguration.background(withIdentifier: "com.localdrive.qingpan.upload")
        c.allowsCellularAccess = false
        c.httpShouldSetCookies = false
        c.sessionSendsLaunchEvents = true
        return URLSession(configuration: c, delegate: self, delegateQueue: .main)
    }()
    private override init() {
        super.init()
        if let bytes = try? Data(contentsOf: appRoot.appending(path: "queue.json")),
           let saved = try? JSONDecoder().decode([Transfer].self, from: bytes) {
            jobs = saved.map { old in
                var job = old
                if UUID(uuidString:old.account) != nil {
                    job.account = identifier(old.account)
                    if let asset = old.asset { job = Transfer(id:old.id,name:old.name,dir:old.dir,hash:old.hash,size:old.size,taken:old.taken,asset:identifier(asset),account:job.account) }
                }
                return job
            }
            persist()
        }
        monitor.pathUpdateHandler = { path in
            Task { @MainActor in
                self.wifi = path.status == .satisfied
                if self.wifi {
                    for i in self.jobs.indices where self.transient.contains(self.jobs[i].id) { self.jobs[i].error = nil }
                    self.transient.removeAll()
                    self.pump()
                }
            }
        }
        monitor.start(queue: DispatchQueue(label: "wifi"))
        background.getAllTasks { tasks in
            Task { @MainActor in
                self.active = Set(tasks.filter { $0.state == .running }.compactMap { $0.taskDescription })
                self.reconnecting = false
                self.pump()
            }
        }
    }
    func persist() {
        do {
            let root = try directory(appRoot)
            try JSONEncoder().encode(jobs).write(to: root.appending(path: "queue.json"), options: .atomic)
        } catch { message = error.localizedDescription }
    }
    func request(_ route: String, query: [URLQueryItem] = []) throws -> URLRequest {
        var url = try serverURL(address).appending(path: route)
        if !query.isEmpty {
            var c = URLComponents(url: url, resolvingAgainstBaseURL: false)!
            c.queryItems = query
            c.percentEncodedQuery = c.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
            guard let final = c.url else { throw URLError(.badURL) }
            url = final
        }
        var req = URLRequest(url: url)
        req.httpShouldHandleCookies = false
        req.allowsCellularAccess = false
        let key = SessionKey.load()
        if !key.isEmpty { req.setValue("Bearer " + key, forHTTPHeaderField: "Authorization") }
        return req
    }
    func add(_ source: URL, dir: String, asset: String? = nil, taken: Date? = nil, live: String? = nil) async throws {
        let owner = account
        guard !owner.isEmpty else { throw URLError(.userAuthenticationRequired) }
        let hash = try await Task.detached { try digest(source) }.value
        let values = try source.resourceValues(forKeys: [.fileSizeKey,.contentModificationDateKey])
        guard owner == account, let length = values.fileSize else { throw URLError(.cancelled) }
        let date = taken ?? values.contentModificationDate ?? Date()
        let t = Transfer(name: source.lastPathComponent, dir: dir, hash: hash, size: length,
                         taken: Int64(date.timeIntervalSince1970 * 1000), asset: asset, account: owner, live:live)
        _ = try directory(t.folder)
        try fm.copyItem(at: source, to: t.file)
        jobs.append(t)
        pump()
    }
    func pump() {
        let owner = account
        guard wifi, !reconnecting, active.count < 3, !owner.isEmpty else { return }
        let running = jobs.filter { active.contains($0.id) }
        guard let job = jobs.first(where: { j in
            !j.paused && j.error == nil && j.account == owner && !active.contains(j.id)
              && !running.contains(where: { $0.name == j.name && $0.dir == j.dir })
        }) else { return }
        active.insert(job.id)
        pump()
        Task {
            do {
                var req = try request("begin")
                req.httpMethod = "POST"
                req.setValue("application/json", forHTTPHeaderField: "Content-Type")
                req.httpBody = try JSONSerialization.data(withJSONObject: [
                    "hash":job.hash,"size":job.size,"name":job.name,"dir":job.dir,"taken":job.taken,"backup":job.asset != nil,"live":job.live ?? ""
                ] as [String:Any])
                let (bytes, _) = try await foreground.data(for: req)
                let result = try JSONDecoder().decode(ProgressReply.self, from: bytes)
                try advance(job.id, result)
            } catch { if error is URLError { transient.insert(job.id) }; fail(job.id, error.localizedDescription) }
        }
    }
    func advance(_ id: String, _ result: ProgressReply) throws {
        guard active.contains(id) else { return }
        guard let index = jobs.firstIndex(where: { $0.id == id }),
              jobs[index].account == account, !jobs[index].paused else {
            active.remove(id); pump(); return
        }
        if let error = result.error { fail(id, error); return }
        if let saved = result.path {
            let job = jobs.remove(at: index)
            if let key = job.asset { defaults.set(["hash":job.hash,"path":saved], forKey: key) }
            try? fm.removeItem(at: job.folder)
            message = "已保存 " + saved
            revision += 1
            active.remove(id)
            transient.remove(id)
            notifyComplete()
            speed = ""
            pump()
            return
        }
        if let remote = result.id { jobs[index].remoteID = remote }
        guard let offset = result.offset, offset >= 0, offset <= jobs[index].size,
              let remote = jobs[index].remoteID else { throw URLError(.badServerResponse) }
        jobs[index].offset = offset
        let job = jobs[index]
        let handle = try FileHandle(forReadingFrom: job.file)
        defer { try? handle.close() }
        try handle.seek(toOffset: UInt64(offset))
        let bytes = try handle.read(upToCount: 8*1024*1024) ?? Data()
        try bytes.write(to: job.chunk, options: .atomic)
        var req = try request("chunk", query: [URLQueryItem(name:"id",value:remote),URLQueryItem(name:"offset",value:String(offset))])
        req.httpMethod = "PUT"
        req.setValue(String(bytes.count), forHTTPHeaderField: "Content-Length")
        let task = background.uploadTask(with: req, fromFile: job.chunk)
        task.taskDescription = id
        lastStart[id] = Date()
        task.resume()
    }
    func fail(_ id: String, _ error: String) {
        guard active.contains(id) else { return }
        if let i = jobs.firstIndex(where: { $0.id == id }), !jobs[i].paused { jobs[i].error = error }
        active.remove(id)
        pump()
    }
    func toggle(_ job: Transfer, cancel: Bool = false) {
        guard let index = jobs.firstIndex(where: { $0.id == job.id }) else { return }
        if cancel {
            jobs.remove(at: index)
            try? fm.removeItem(at: job.folder)
            if let remote = job.remoteID, var req = try? request("chunk",query:[URLQueryItem(name:"id",value:remote)]) {
                req.httpMethod = "DELETE"
                Task { _ = try? await foreground.data(for: req) }
            }
        } else {
            jobs[index].paused = job.error == nil && !job.paused
            jobs[index].error = nil
        }
        if active.contains(job.id) && (cancel || jobs.first(where: { $0.id == job.id })?.paused == true) {
            background.getAllTasks { tasks in tasks.filter { $0.taskDescription == job.id }.forEach { $0.cancel() } }
        }
        pump()
    }
    nonisolated func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let id = dataTask.taskIdentifier
        MainActor.assumeIsolated { responses[id, default:Data()].append(data) }
    }
    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let id = task.taskDescription ?? ""
        let number = task.taskIdentifier
        let count = task.countOfBytesSent
        MainActor.assumeIsolated {
            let bytes = responses.removeValue(forKey: number) ?? Data()
            speed = ByteCountFormatter.string(fromByteCount: Int64(Double(count)/max(0.1,Date().timeIntervalSince(lastStart.removeValue(forKey:id) ?? Date()))),countStyle:.file)+"/s"
            do {
                if let error { if (error as? URLError)?.code != .cancelled { transient.insert(id) }; throw error }
                try advance(id, JSONDecoder().decode(ProgressReply.self, from: bytes))
            } catch { fail(id,error.localizedDescription) }
        }
    }
    nonisolated func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        Task { @MainActor in self.completion?(); self.completion = nil }
    }
    func scan() async {
        guard !scanning, wifi, !account.isEmpty, defaults.bool(forKey:"backup") else { return }
        scanning = true
        defer { scanning = false }
        let owner = account
        let permission = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        guard permission == .authorized || permission == .limited else { message = "请在系统设置中允许访问照片"; return }
        let assets = PHAsset.fetchAssets(with: nil as PHFetchOptions?)
        for index in 0..<assets.count {
            if Task.isCancelled || (index % 40 == 0 && owner != account) || !wifi || !defaults.bool(forKey:"backup") { return }
            let asset = assets.object(at: index)
            let resources = PHAssetResource.assetResources(for: asset)
            for resource in resources where [.photo,.video,.pairedVideo,.alternatePhoto].contains(resource.type) {
                for folder in backupFolders(asset) {
                let key = receiptKey(resource,asset,folder,owner)
                if defaults.dictionary(forKey:key) != nil || jobs.contains(where: { $0.asset == key }) { continue }
                if jobs.count >= 12 { return }
                do {
                    let tmp = try directory(fm.temporaryDirectory.appending(path:UUID().uuidString))
                    defer { try? fm.removeItem(at:tmp) }
                    let url = tmp.appending(path:(resource.originalFilename as NSString).lastPathComponent)
                    let options = PHAssetResourceRequestOptions()
                    options.isNetworkAccessAllowed = false
                    try await PHAssetResourceManager.default().writeData(for:resource,toFile:url,options:options)
                    guard owner == account, defaults.bool(forKey:"backup"), !Task.isCancelled else { return }
                    try await add(url,dir:folder,asset:key,taken:asset.creationDate,live:asset.mediaSubtypes.contains(.photoLive) ? identifier(asset.localIdentifier+folder) : nil)
                } catch { message = resource.originalFilename+" · "+error.localizedDescription }
                }
            }
            if index % 40 == 0 { await Task.yield() }
        }
    }
    func importShared() async {
        guard !importing else { return }
        importing = true
        defer { importing = false }
        guard let inbox = fm.containerURL(forSecurityApplicationGroupIdentifier:groupID)?.appending(path:"Inbox"),
              let folders = try? fm.contentsOfDirectory(at:inbox,includingPropertiesForKeys:nil) else { return }
        for folder in folders {
            do {
                for url in try fm.contentsOfDirectory(at:folder,includingPropertiesForKeys:nil) {
                    try await add(url,dir:"")
                    try fm.removeItem(at:url)
                }
                try fm.removeItem(at:folder)
            } catch { message = error.localizedDescription }
        }
    }
}

func scheduleBackup() {
    guard defaults.bool(forKey:"backup") else { return }
    let req = BGProcessingTaskRequest(identifier:taskID)
    req.requiresNetworkConnectivity = true
    req.earliestBeginDate = Date(timeIntervalSinceNow:900)
    try? BGTaskScheduler.shared.submit(req)
}

final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey:Any]? = nil) -> Bool {
        BGTaskScheduler.shared.register(forTaskWithIdentifier:taskID,using:.main) { task in
            let work = Task { @MainActor in
                scheduleBackup()
                let service = Transfers.shared
                try? await Task.sleep(for:.seconds(2))
                await service.scan()
                task.setTaskCompleted(success: !Task.isCancelled)
            }
            task.expirationHandler = { work.cancel() }
        }
        return true
    }
    func application(_ application: UIApplication, handleEventsForBackgroundURLSession identifier:String, completionHandler:@escaping ()->Void) {
        Transfers.shared.completion = completionHandler
    }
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
    static func clear() {
        SecItemDelete(query as CFDictionary)
        defaults.removeObject(forKey:"credential")
    }
}

func identifier(_ value:String) -> String {
    SHA256.hash(data:Data(value.utf8)).map { String(format:"%02x",$0) }.joined()
}

extension Transfers {
    var deviceFolder:String {
        let name = "backupDevice"
        if let saved = defaults.string(forKey:name) { return saved }
        let value = "iPhone-" + String(UUID().uuidString.prefix(8))
        defaults.set(value,forKey:name)
        return value
    }
    func backupFolders(_ asset:PHAsset) -> [String] {
        let prefix = "相册备份/" + deviceFolder + "/"
        let albums = PHAssetCollection.fetchAssetCollectionsContaining(asset, with:.album, options:nil)
        var names = Set<String>()
        for i in 0..<albums.count {
            let title = albums.object(at:i).localizedTitle ?? "未命名"
            let clean = title.components(separatedBy:CharacterSet(charactersIn:"<>:\"/\\|?*").union(.controlCharacters)).joined(separator:"_")
            names.insert(prefix + "相册-" + String(clean.prefix(36)).trimmingCharacters(in:CharacterSet(charactersIn:" .")))
        }
        return names.isEmpty ? [prefix+"相机胶卷"] : names.sorted()
    }
    func receiptKey(_ resource:PHAssetResource,_ asset:PHAsset,_ folder:String,_ owner:String) -> String {
        "backed-" + identifier([owner,asset.localIdentifier,folder,String(resource.type.rawValue),resource.originalFilename].joined(separator:"|"))
    }
    func notifyComplete() {
        guard defaults.bool(forKey:"notifyTransfers"), jobs.isEmpty else { return }
        let content = UNMutableNotificationContent()
        content.title = "轻盘"
        content.body = "传输队列已完成"
        let request = UNNotificationRequest(identifier:"transfers",content:content,trigger:nil)
        UNUserNotificationCenter.current().add(request,withCompletionHandler:nil)
    }

    // Only user-selected, unedited local originals with a fresh matching server digest qualify.
    func releaseSelected(_ ids:[String]) async {
        guard !ids.isEmpty, wifi, !account.isEmpty, !scanning else { message="请连接 Wi-Fi 并等待扫描结束"; return }
        let owner = account
        do {
            let assets = PHAsset.fetchAssets(withLocalIdentifiers:ids,options:nil)
            guard assets.count == ids.count else { throw URLError(.noPermissionsToReadFile) }
            var selected:[PHAsset] = []
            for i in 0..<assets.count {
                let asset = assets.object(at:i)
                let resources = PHAssetResource.assetResources(for:asset)
                guard !resources.isEmpty, !asset.isHidden, asset.burstIdentifier == nil,
                      asset.sourceType == .typeUserLibrary,
                      resources.allSatisfy({ [.photo,.alternatePhoto,.pairedVideo,.video].contains($0.type) }) else { throw URLError(.cannotDecodeContentData) }
                for resource in resources {
                    let tmp = fm.temporaryDirectory.appending(path:UUID().uuidString)
                    defer { try? fm.removeItem(at:tmp) }
                    let options = PHAssetResourceRequestOptions()
                    options.isNetworkAccessAllowed = false
                    try await PHAssetResourceManager.default().writeData(for:resource,toFile:tmp,options:options)
                    let hash = try await Task.detached { try digest(tmp) }.value
                    for folder in backupFolders(asset) {
                        guard owner == account, let record = defaults.dictionary(forKey:receiptKey(resource,asset,folder,owner)),
                              let path = record["path"] as? String, record["hash"] as? String == hash else { throw URLError(.fileDoesNotExist) }
                        var req = try request("verify")
                        req.httpMethod = "POST"
                        req.setValue("application/json",forHTTPHeaderField:"Content-Type")
                        req.httpBody = try JSONEncoder().encode(["path":path,"hash":hash])
                        let (bytes,response) = try await foreground.data(for:req)
                        guard (response as? HTTPURLResponse)?.statusCode == 200,
                              try JSONDecoder().decode([String:Bool].self,from:bytes)["verified"] == true else { throw URLError(.badServerResponse) }
                    }
                }
                selected.append(asset)
            }
            guard owner == account, !Task.isCancelled, UIApplication.shared.applicationState == .active else { return }
            let finalSelection = selected
            try await PHPhotoLibrary.shared().performChanges {
                PHAssetChangeRequest.deleteAssets(finalSelection as NSArray)
            }
            message = "已移至系统最近删除"
        } catch { message = "未完成删除。请确认原件已完整备份、未编辑且服务器可用。" }
    }

    func downloadFile(_ req:URLRequest) async throws -> URL {
        var head = req
        head.httpMethod = "HEAD"
        let (_,response) = try await foreground.data(for:head)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200, let etag = http.value(forHTTPHeaderField:"ETag"), response.expectedContentLength >= 0 else { throw URLError(.badServerResponse) }
        let folder = try directory(appRoot.appending(path:"Downloads"))
        let file = folder.appending(path:identifier(account + (req.url?.absoluteString ?? "") + etag))
        if !fm.fileExists(atPath:file.path) { try Data().write(to:file) }
        let handle = try FileHandle(forWritingTo:file)
        defer { try? handle.close() }
        var offset = Int64(try handle.seekToEnd())
        let size = response.expectedContentLength
        guard offset <= size else { throw URLError(.cannotDecodeContentData) }
        while offset < size {
            try Task.checkCancellation()
            let end = min(size-1,offset+4194303)
            var part = req
            part.setValue("bytes=\(offset)-\(end)",forHTTPHeaderField:"Range")
            part.setValue(etag,forHTTPHeaderField:"If-Match")
            let (bytes,reply) = try await foreground.data(for:part)
            guard (reply as? HTTPURLResponse)?.statusCode == 206, Int64(bytes.count) == end-offset+1 else { throw URLError(.badServerResponse) }
            try handle.write(contentsOf:bytes)
            offset = end+1
            message = "下载 \(offset*100/size)%"
        }
        message = ""
        return file
    }
}

