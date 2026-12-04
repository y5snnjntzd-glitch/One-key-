import SwiftUI
import WatchConnectivity
import WatchKit
import Security
import UIKit

struct WatchPass: Codable, Identifiable {
    let id: UUID
    let title: String
    let demo: Bool
    let png: Data
}
final class WatchInbox: NSObject, ObservableObject, WCSessionDelegate {
    @Published private(set) var passes: [WatchPass] = []
    @Published private(set) var status = "Откройте OneKey на iPhone"
    private let key: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "OneKey.watch", kSecAttrAccount as String: "passes"]
    override init() {
        super.init()
        var query = key
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var object: CFTypeRef?
        if SecItemCopyMatching(query as CFDictionary, &object) == errSecSuccess, let data = object as? Data, let stored = try? JSONDecoder().decode([WatchPass].self, from: data) {
            passes = stored
        }
        if WCSession.isSupported() { WCSession.default.delegate = self; WCSession.default.activate() }
    }
    func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?) {
        if activationState == .activated { accept(session.receivedApplicationContext) }
        else { DispatchQueue.main.async { self.status = "Связь с iPhone недоступна" } }
    }
    func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) { accept(applicationContext) }
    private func accept(_ context: [String: Any]) {
        guard let data = context["passes"] as? Data, let newPasses = try? JSONDecoder().decode([WatchPass].self, from: data) else { return }
        DispatchQueue.main.async {
            let result = SecItemUpdate(self.key as CFDictionary, [kSecValueData as String: data] as CFDictionary)
            var saved = result == errSecSuccess
            if result == errSecItemNotFound {
                var entry = self.key
                entry[kSecValueData as String] = data
                entry[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
                saved = SecItemAdd(entry as CFDictionary, nil) == errSecSuccess
            }
            self.passes = newPasses
            self.status = saved ? "Синхронизировано" : "Коды получены, но не сохранены"
        }
    }
}
@main struct OneKeyWatchApp: App {
    @StateObject private var inbox = WatchInbox()
    var body: some Scene {
        WindowGroup {
            NavigationStack {
                List {
                    Text(inbox.status).font(.caption2).foregroundStyle(.secondary)
                    ForEach(inbox.passes) { pass in
                        NavigationLink {
                            ScrollView {
                                VStack {
                                    Text(pass.title).font(.headline)
                                    if let image = UIImage(data: pass.png) {
                                        Image(uiImage: image).interpolation(.none).resizable().scaledToFit().padding(8).background(.white)
                                    } else { Text("QR недоступен") }
                                    if pass.demo { Text("ДЕМО — не пропуск").font(.caption2) }
                                }
                            }
                        } label: { Label(pass.title, systemImage: "qrcode") }
                    }
                    NavigationLink { BLEView() } label: { Label("Bluetooth", systemImage: "antenna.radiowaves.left.and.right") }
                    Text("NFC: только через поддерживаемые решения Apple").font(.caption2).foregroundStyle(.secondary)
                }.navigationTitle("OneKey")
            }
        }
    }
}
