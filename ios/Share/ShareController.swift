
import UIKit
import UniformTypeIdentifiers

final class ShareController: UIViewController {
    private var started = false
    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard !started else { return }
        started = true
        let prompt = UIAlertController(title:"保存到轻盘",message:"下次打开轻盘时，将上传至当前账号根目录。",preferredStyle:.alert)
        prompt.addAction(UIAlertAction(title:"取消",style:.cancel) { _ in self.extensionContext?.completeRequest(returningItems:nil,completionHandler:nil) })
        prompt.addAction(UIAlertAction(title:"加入队列",style:.default) { _ in self.save() })
        present(prompt,animated:true)
    }
    private func save() {
        let fm = FileManager.default
        let group = "group." + String((Bundle.main.bundleIdentifier ?? "").dropLast(".share".count))
        guard let root = fm.containerURL(forSecurityApplicationGroupIdentifier:group),
              let items = extensionContext?.inputItems as? [NSExtensionItem] else {
            extensionContext?.cancelRequest(withError:URLError(.cannotCreateFile)); return
        }
        let providers = items.flatMap { $0.attachments ?? [] }
        Task {
            do {
                for provider in providers {
                    guard let type = provider.registeredTypeIdentifiers.first(where: { UTType($0)?.conforms(to:.data) == true }) else { throw URLError(.unsupportedURL) }
                    try await withCheckedThrowingContinuation { (cont:CheckedContinuation<Void,Error>) in
                        provider.loadFileRepresentation(forTypeIdentifier:type) { file,error in
                            do {
                                if let error { throw error }
                                guard let file else { throw URLError(.fileDoesNotExist) }
                                let key = UUID().uuidString
                                let stage = root.appending(path:key)
                                let inbox = root.appending(path:"Inbox")
                                try fm.createDirectory(at:stage,withIntermediateDirectories:true)
                                try fm.createDirectory(at:inbox,withIntermediateDirectories:true)
                                try fm.copyItem(at:file,to:stage.appending(path:file.lastPathComponent))
                                try fm.moveItem(at:stage,to:inbox.appending(path:key))
                                cont.resume()
                            } catch { cont.resume(throwing:error) }
                        }
                    }
                }
                extensionContext?.completeRequest(returningItems:nil,completionHandler:nil)
            } catch { extensionContext?.cancelRequest(withError:error) }
        }
    }
}


