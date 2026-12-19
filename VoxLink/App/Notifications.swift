import SwiftUI
import UIKit
import UserNotifications

/// The app's tabs, so a notification tap can pick one.
enum AppTab: Hashable { case talk, waiting, settings }

/// Gets the APNs device token and makes `Notifications` the notification delegate before any tap is handed over.
final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = Notifications.shared
        return true
    }

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        Notifications.shared.registered(deviceToken)
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        Notifications.shared.registrationFailed(error)
    }
}

/// Notifications (vox record 0010): registering with the PC, how they show while the app is in front, where a tap
/// goes, telling the PC what the app already shows ("seen"), and removing notifications that no longer wait.
/// The token and any text stay out of the log.
@MainActor
final class Notifications: NSObject, ObservableObject {
    static let shared = Notifications()

    @Published var tab: AppTab = .talk
    @Published private(set) var status: PushStatus = .unknown
    /// A card the Waiting tab scrolls to (a `Card.id`), set by a tap; cleared once shown or found closed.
    @Published var openCard: String?
    private(set) var openCardAt = Date.distantPast

    /// The token last stored on the PC, so coming to the front doesn't post it again.
    private var postedToken: Data?
    private var pendingSeen: [String] = []
    private var seenFlush: Task<Void, Never>?
    private let http = URLSession(configuration: .ephemeral)

    /// Release builds (every TestFlight build) use Apple's production service; Debug the sandbox.
    private static var env: String {
        Bundle.main.object(forInfoDictionaryKey: "VoxPushEnv") as? String == "sandbox" ? "sandbox" : "production"
    }

    private override init() {
        super.init()
        PhoneStore.shared.onArrival.append { [weak self] arrival, _ in self?.arrived(arrival) }
    }

    private var pairing: Pairing? { WaitingStore.shared.pairing }
    private func log(_ s: String) { PhoneStore.shared.log(s) }

    // MARK: Registering

    /// Each time the app comes to the front while paired, and right after pairing: asks for permission the first
    /// time, then registers with Apple; the token goes to the PC in `registered`.
    func start() {
        guard pairing != nil else { return }
        Task {
            let center = UNUserNotificationCenter.current()
            var settings = await center.notificationSettings()
            if settings.authorizationStatus == .notDetermined {
                _ = try? await center.requestAuthorization(options: [.alert, .sound])
                settings = await center.notificationSettings()
            }
            switch settings.authorizationStatus {
            case .authorized, .provisional, .ephemeral:
                UIApplication.shared.registerForRemoteNotifications()
            default:
                // Turned off in iOS Settings: the PC stops sending.
                if status != .offInSettings, let p = pairing {
                    _ = await call(NotifyAPI(base: p.base, key: p.key).unregisterRequest())
                    log("notifications off in iOS Settings")
                }
                postedToken = nil
                status = .offInSettings
            }
        }
    }

    func paired() {
        postedToken = nil
        status = .unknown
        start()
    }

    /// Before the pairing is forgotten: the PC drops this phone's token.
    func unpairing(_ old: Pairing) {
        postedToken = nil
        status = .unknown
        let request = NotifyAPI(base: old.base, key: old.key).unregisterRequest()
        Task { _ = await call(request) }
    }

    func registered(_ token: Data) {
        guard let p = pairing, !(token == postedToken && status == .on) else { return }
        Task {
            let (code, data) = await call(NotifyAPI(base: p.base, key: p.key)
                .registerRequest(token: token, env: Self.env, device: p.device))
            guard pairing == p else { return }
            status = NotifyRules.status(registerStatus: code, data: data)
            postedToken = status == .on ? token : nil
            log("notifications: \(status.line) (\(code))")
        }
    }

    func registrationFailed(_ error: Error) {
        log("notifications: Apple registration failed (\((error as NSError).code))")
    }

    // MARK: Seen and tidy

    /// An answer or failure the app shows now (on screen, or spoken in a voice turn): the PC doesn't push it, and a
    /// notification already shown goes.
    private func arrived(_ arrival: Arrival) {
        let speaking = VoiceSession.shared.phase != .idle
        guard pairing != nil, UIApplication.shared.applicationState == .active || speaking else { return }
        let id = NotifyIDs.of(arrival)
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [id])
        pendingSeen.append(id)
        // One read can bring several: they go up together.
        // Only a flush still waiting is replaced; one already sending goes on unhindered.
        guard seenFlush == nil else { return }
        seenFlush = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard let self else { return }
            let items = self.pendingSeen
            self.pendingSeen = []
            self.seenFlush = nil
            guard let p = self.pairing else { return }
            for r in NotifyAPI(base: p.base, key: p.key).seenRequests(items) { _ = await self.call(r) }
        }
    }

    /// An ask answered or dropped in the app.
    func tidy(askID: String) {
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [NotifyIDs.ask(askID)])
    }

    /// A permission request answered in the app. Its item ID is random, so the card ID the extension stored is used.
    func tidy(permissionCard card: String) {
        Task {
            let center = UNUserNotificationCenter.current()
            let ids = await center.deliveredNotifications().compactMap { n -> String? in
                let p = NotifyPayload(userInfo: n.request.content.userInfo)
                return p.kind == .permission && p.go?.card == card ? n.request.identifier : nil
            }
            if !ids.isEmpty { center.removeDeliveredNotifications(withIdentifiers: ids) }
        }
    }

    // MARK: In front and taps

    fileprivate func inFront(_ p: NotifyPayload) -> NotifyRules.Show {
        let onTalk = tab == .talk && UIApplication.shared.applicationState == .active
        return NotifyRules.inFront(p, talkOnScreen: onTalk, selectedSession: PhoneStore.shared.selectedID)
    }

    /// A tap: the Waiting tab at the card, or the conversation at the message. When the extension couldn't read the
    /// item, the app tries once; failing that, the tab the kind belongs to.
    fileprivate func open(_ p: NotifyPayload) async {
        guard let id = p.itemID else { return }
        var go = p.go
        var kind = p.kind
        if go == nil, let pairing {
            let (code, data) = await call(NotifyAPI(base: pairing.base, key: pairing.key).itemRequest(id))
            if let item = NotifyRules.item(status: code, data: data, asked: id) {
                go = item.go
                kind = item.kind
            }
        }
        let target = go ?? NotifyGo(tab: NotifyRules.fallbackTab(kind))
        if target.isTalk {
            tab = .talk
            if let session = target.session {
                await PhoneStore.shared.open(sessionID: session, messageID: target.message)
            }
        } else {
            tab = .waiting
            if let card = target.card {
                openCardAt = Date()
                openCard = NotifyRules.cardID(kind: kind, card: card)
            }
        }
    }

    // MARK: Calls

    /// Status and body; -1 when the PC couldn't be reached.
    private func call(_ request: URLRequest) async -> (Int, Data) {
        do {
            let (data, response) = try await http.data(for: request)
            return ((response as? HTTPURLResponse)?.statusCode ?? -1, data)
        } catch {
            return (-1, Data())
        }
    }
}

extension Notifications: UNUserNotificationCenterDelegate {
    // The completion-handler forms, called on the main actor: the async forms can hand back on another thread.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification,
                                            withCompletionHandler done: @escaping (UNNotificationPresentationOptions) -> Void) {
        let payload = NotifyPayload(userInfo: notification.request.content.userInfo)
        Task { @MainActor in
            switch self.inFront(payload) {
            case .none: done([])
            case .banner: done([.banner, .list])
            case .bannerWithSound: done([.banner, .list, .sound])
            }
        }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            didReceive response: UNNotificationResponse,
                                            withCompletionHandler done: @escaping () -> Void) {
        let payload = NotifyPayload(userInfo: response.notification.request.content.userInfo)
        // Hands back at once; opening may wait on a read from the PC.
        Task { @MainActor in
            done()
            await self.open(payload)
        }
    }
}
