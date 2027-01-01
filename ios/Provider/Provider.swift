import FileProvider
import UniformTypeIdentifiers
import CryptoKit

private let fm = FileManager.default
private func rootURL() throws -> URL {
    let bundle = String((Bundle.main.bundleIdentifier ?? "").dropLast(".provider".count))
    guard let group = fm.containerURL(forSecurityApplicationGroupIdentifier:"group."+bundle) else {throw CocoaError(.fileReadNoPermission)}
    return group.appending(path:"Published")
}
private final class Published:NSObject,NSFileProviderItem {
    let url:URL
    let itemIdentifier:NSFileProviderItemIdentifier
    let parentItemIdentifier:NSFileProviderItemIdentifier = .rootContainer
    var filename:String { itemIdentifier == .rootContainer ? "轻盘共享":url.lastPathComponent }
    var contentType:UTType { itemIdentifier == .rootContainer ? .folder : (UTType(filenameExtension:url.pathExtension) ?? .data) }
    var capabilities:NSFileProviderItemCapabilities { itemIdentifier == .rootContainer ? [.allowsContentEnumerating] : [.allowsReading,.allowsDeleting] }
    var documentSize:NSNumber? { (try? fm.attributesOfItem(atPath:url.path)[.size]) as? NSNumber }
    var itemVersion:NSFileProviderItemVersion {
        let data = Data(itemIdentifier.rawValue.utf8)
        return NSFileProviderItemVersion(contentVersion:data,metadataVersion:data)
    }
    init(_ url:URL,root:Bool = false) {
        self.url = url
        itemIdentifier = root ? .rootContainer:NSFileProviderItemIdentifier(url.lastPathComponent)
    }
    static func find(_ id:NSFileProviderItemIdentifier)throws->Published {
        let root = try rootURL()
        if id == .rootContainer {return Published(root,root:true)}
        let name = id.rawValue
        guard !name.isEmpty,!name.hasPrefix("."),!name.contains("/"),!name.contains("\0") else {throw NSFileProviderError(.noSuchItem)}
        let file = root.appendingPathComponent(name)
        guard let info = try? file.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey]),info.isRegularFile == true,info.isSymbolicLink == false else {throw NSFileProviderError(.noSuchItem)}
        return Published(file)
    }
}
private final class Listing:NSObject,NSFileProviderEnumerator {
    func invalidate(){}
    func snapshot()throws->[Published] {
        let urls = try fm.contentsOfDirectory(at:rootURL(),includingPropertiesForKeys:nil,options:.skipsHiddenFiles)
        return urls.compactMap {try? Published.find(NSFileProviderItemIdentifier($0.lastPathComponent))}.sorted{$0.filename<$1.filename}
    }
    func enumerateItems(for observer:NSFileProviderEnumerationObserver,startingAt page:NSFileProviderPage) {
        do { observer.didEnumerate(try snapshot()); observer.finishEnumerating(upTo:nil) }
        catch { observer.finishEnumeratingWithError(error) }
    }
    func anchor(_ files:[Published])->NSFileProviderSyncAnchor {
        NSFileProviderSyncAnchor(Data(SHA256.hash(data:Data(files.map{$0.filename}.joined(separator:"\0").utf8))))
    }
    func currentSyncAnchor(completionHandler:@escaping (NSFileProviderSyncAnchor?)->Void) {
        completionHandler(try? anchor(snapshot()))
    }
    func enumerateChanges(for observer:NSFileProviderChangeObserver,from old:NSFileProviderSyncAnchor) {
        do {
            let now = try anchor(snapshot())
            guard now == old else {throw NSFileProviderError(.syncAnchorExpired)}
            observer.finishEnumeratingChanges(upTo:now,moreComing:false)
        } catch {observer.finishEnumeratingWithError(error)}
    }
}
final class Provider:NSObject,NSFileProviderReplicatedExtension {
    required init(domain:NSFileProviderDomain){super.init()}
    func invalidate(){}
    func enumerator(for containerItemIdentifier:NSFileProviderItemIdentifier,request:NSFileProviderRequest)throws->NSFileProviderEnumerator {
        guard containerItemIdentifier == .rootContainer || containerItemIdentifier == .workingSet else {throw NSFileProviderError(.noSuchItem)}
        return Listing()
    }
    func item(for identifier:NSFileProviderItemIdentifier,request:NSFileProviderRequest,completionHandler:@escaping (NSFileProviderItem?,Error?)->Void)->Progress {
        do {completionHandler(try Published.find(identifier),nil)} catch {completionHandler(nil,error)}
        return Progress(totalUnitCount:0)
    }
    func fetchContents(for itemIdentifier:NSFileProviderItemIdentifier,version requestedVersion:NSFileProviderItemVersion?,request:NSFileProviderRequest,completionHandler:@escaping (URL?,NSFileProviderItem?,Error?)->Void)->Progress {
        let p = Progress(totalUnitCount:1)
        DispatchQueue.global(qos:.userInitiated).async {
            do {
                guard itemIdentifier != .rootContainer else {throw NSFileProviderError(.noSuchItem)}
                let item = try Published.find(itemIdentifier)
                let target = fm.temporaryDirectory.appending(path:UUID().uuidString)
                try fm.copyItem(at:item.url,to:target)
                if p.isCancelled { try? fm.removeItem(at:target);throw CancellationError() }
                p.completedUnitCount = 1; completionHandler(target,item,nil)
            } catch {completionHandler(nil,nil,error)}
        }
        return p
    }
    func createItem(basedOn itemTemplate:NSFileProviderItem,fields:NSFileProviderItemFields,contents url:URL?,options:NSFileProviderCreateItemOptions,request:NSFileProviderRequest,completionHandler:@escaping (NSFileProviderItem?,NSFileProviderItemFields,Bool,Error?)->Void)->Progress {
        completionHandler(nil,[],false,CocoaError(.fileWriteNoPermission));return Progress(totalUnitCount:0)
    }
    func modifyItem(_ item:NSFileProviderItem,baseVersion version:NSFileProviderItemVersion,changedFields:NSFileProviderItemFields,contents newContents:URL?,options:NSFileProviderModifyItemOptions,request:NSFileProviderRequest,completionHandler:@escaping (NSFileProviderItem?,NSFileProviderItemFields,Bool,Error?)->Void)->Progress {
        completionHandler(nil,[],false,CocoaError(.fileWriteNoPermission));return Progress(totalUnitCount:0)
    }
    func deleteItem(identifier:NSFileProviderItemIdentifier,baseVersion version:NSFileProviderItemVersion,options:NSFileProviderDeleteItemOptions,request:NSFileProviderRequest,completionHandler:@escaping (Error?)->Void)->Progress {
        do {
            guard identifier != .rootContainer else {throw CocoaError(.fileWriteNoPermission)}
            try fm.removeItem(at:Published.find(identifier).url);completionHandler(nil)
        } catch {completionHandler(error)}
        return Progress(totalUnitCount:0)
    }
}
