import Foundation
import UserNotifications

/// Runs for each Vox push before it shows (vox record 0010). The push carries only an item ID; this reads the item
/// from the PC with the shared pairing and shows its real title and text, threaded by session. On anything else (not
/// paired, PC unreachable, an unknown item, time running out) the push's own fallback shows ("Question waiting",
/// "New answer", "Question failed"). It keeps no state and writes nothing.
final class NotificationService: UNNotificationServiceExtension {
    private let lock = NSLock()
    private var handler: ((UNNotificationContent) -> Void)?
    private var original: UNNotificationContent?
    private var task: URLSessionDataTask?

    override func didReceive(_ request: UNNotificationRequest,
                             withContentHandler contentHandler: @escaping (UNNotificationContent) -> Void) {
        lock.lock()
        handler = contentHandler
        original = request.content
        lock.unlock()

        let payload = NotifyPayload(userInfo: request.content.userInfo)
        guard let id = payload.itemID, let pairing = PairingKeychain.load() else {
            finish(nil)
            return
        }
        let read = NotifyAPI(base: pairing.base, key: pairing.key).itemRequest(id)
        let session = URLSession(configuration: .ephemeral)
        let task = session.dataTask(with: read) { [weak self] data, response, _ in
            let status = (response as? HTTPURLResponse)?.statusCode ?? -1
            guard let self, let data, let item = NotifyRules.item(status: status, data: data, asked: id),
                  let content = request.content.mutableCopy() as? UNMutableNotificationContent else {
                self?.finish(nil)
                return
            }
            content.title = item.title
            content.body = item.body
            if !item.thread.isEmpty { content.threadIdentifier = "vox." + item.thread }
            var info = content.userInfo
            info["go"] = item.go.userInfo
            content.userInfo = info
            self.finish(content)
        }
        lock.lock()
        self.task = task
        lock.unlock()
        task.resume()
        session.finishTasksAndInvalidate()
    }

    override func serviceExtensionTimeWillExpire() {
        lock.lock()
        let task = self.task
        lock.unlock()
        task?.cancel()
        finish(nil)
    }

    /// Hands back the read content, or the push as it came. Only the first call counts.
    private func finish(_ content: UNNotificationContent?) {
        lock.lock()
        let handler = self.handler
        let original = self.original
        self.handler = nil
        lock.unlock()
        guard let handler else { return }
        if let content {
            handler(content)
        } else if let original {
            handler(original)
        }
    }
}
