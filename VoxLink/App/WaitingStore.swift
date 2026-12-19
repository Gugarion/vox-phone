import Foundation
import Security
import SwiftUI

/// The key lives in the Keychain (this device only); the address and device name in the app's settings.
enum PairingKeychain {
    private static let service = "voxlink.router"
    private static let account = "device-key"
    private static let baseKey = "pairing.base"
    private static let deviceKey = "pairing.device"

    static func load() -> Pairing? {
        let d = UserDefaults.standard
        guard let baseText = d.string(forKey: baseKey), let base = URL(string: baseText),
              let device = d.string(forKey: deviceKey) else { return nil }
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                    kSecAttrAccount as String: account, kSecReturnData as String: true,
                                    kSecMatchLimit as String: kSecMatchLimitOne]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess, let data = item as? Data,
              let key = String(data: data, encoding: .utf8) else { return nil }
        return Pairing(base: base, key: key, device: device)
    }

    /// Replaces the stored pairing; if the Keychain refuses, the old one stays as it was.
    @discardableResult
    static func save(_ p: Pairing) -> Bool {
        let match: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                    kSecAttrAccount as String: account]
        let change: [String: Any] = [kSecValueData as String: Data(p.key.utf8),
                                     kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        var status = SecItemUpdate(match as CFDictionary, change as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(match.merging(change) { $1 } as CFDictionary, nil)
        }
        guard status == errSecSuccess else { return false }
        UserDefaults.standard.set(p.base.absoluteString, forKey: baseKey)
        UserDefaults.standard.set(p.device, forKey: deviceKey)
        return true
    }

    static func clear() {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                    kSecAttrAccount as String: account]
        SecItemDelete(query as CFDictionary)
        UserDefaults.standard.removeObject(forKey: baseKey)
        UserDefaults.standard.removeObject(forKey: deviceKey)
    }
}

/// The waiting list: read from the router when the app opens and every 5 s while it is on screen.
@MainActor
final class WaitingStore: ObservableObject {
    static let shared = WaitingStore()

    @Published private(set) var pairing: Pairing? = PairingKeychain.load()
    @Published private(set) var waiting: [Card] = []
    @Published private(set) var recent: [Ask] = []
    /// Why the last read failed; the list shown is then the last one that worked.
    @Published private(set) var problem: String?
    @Published private(set) var lastRead: Date?
    /// Card ids with a call under way, so their buttons wait.
    @Published private(set) var busy: Set<String> = []

    private var reads = 0
    /// No disk cache: questions and answers stay off the phone's storage.
    private let session = URLSession(configuration: .ephemeral)

    private var api: AskAPI? { pairing.map { AskAPI(base: $0.base, key: $0.key, device: $0.device) } }

    func pair(_ p: Pairing) -> Bool {
        guard PairingKeychain.save(p) else { return false }
        reads += 1  // a read still under way for the old PC is ignored
        pairing = p
        waiting = []
        recent = []
        problem = nil
        return true
    }

    func unpair() {
        PairingKeychain.clear()
        reads += 1
        pairing = nil
        waiting = []
        recent = []
        problem = nil
    }

    /// Reads the list until the task is cancelled (the screen goes away or the app leaves the foreground).
    func refreshWhileOpen() async {
        while !Task.isCancelled {
            await refresh()
            try? await Task.sleep(for: .seconds(5))
        }
    }

    func refresh() async {
        guard let api else { return }
        // The 5 s loop, pull-to-refresh and the read after each action can overlap: only the newest read counts,
        // so an older list can't bring back a card that was just answered.
        reads += 1
        let mine = reads
        let result = await send(api.cardsRequest(), as: CardsResponse.self)
        guard mine == reads, pairing != nil else { return }
        switch result {
        case .success(let cards):
            waiting = cards.shownWaiting
            recent = cards.recent
            problem = nil
            lastRead = Date()
        case .failure(let e):
            problem = e.localizedDescription
        }
    }

    /// Answers an ask. Returns nil when it went through, otherwise what to tell the user; the list is read again either way.
    func answer(_ ask: Ask, text: String?, option: Int?, spoken: Bool) async -> String? {
        guard let api else { return "Not paired." }
        let label = option.flatMap { $0 < ask.options.count ? ask.options[$0].label : nil }
        let r = await run("ask:" + ask.id, api.answerRequest(askID: ask.id, text: text, option: option, label: label,
                                                             spoken: spoken), as: Ask.self)
        return r
    }

    func drop(_ ask: Ask) async -> String? {
        guard let api else { return "Not paired." }
        return await run("ask:" + ask.id, api.dropRequest(askID: ask.id), as: Ask.self)
    }

    func verdict(_ p: PermissionCard, allow: Bool) async -> String? {
        guard let api else { return "Not paired." }
        return await run("perm:" + p.id, api.verdictRequest(permissionID: p.id, allow: allow), as: VerdictReply.self)
    }

    /// Checks a pairing before it is saved: the address answers and the key is a device key.
    static func check(_ p: Pairing) async -> String? {
        let api = AskAPI(base: p.base, key: p.key, device: p.device)
        switch await WaitingStore.shared.send(api.cardsRequest(), as: CardsResponse.self) {
        case .success: return nil
        case .failure(let e): return e.localizedDescription
        }
    }

    private struct VerdictReply: Decodable { var ok: Bool? }

    private func run<T: Decodable>(_ cardID: String, _ request: URLRequest, as: T.Type) async -> String? {
        busy.insert(cardID)
        defer { busy.remove(cardID) }
        let result = await send(request, as: T.self)
        await refresh()
        if case .failure(let e) = result { return e.localizedDescription }
        return nil
    }

    private func send<T: Decodable>(_ request: URLRequest, as: T.Type) async -> Result<T, AskError> {
        do {
            let (data, response) = try await session.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? -1
            return AskAPI.decode(T.self, status: status, data: data)
        } catch {
            return .failure(.unreachable((error as? URLError)?.localizedDescription ?? "no reply"))
        }
    }
}
