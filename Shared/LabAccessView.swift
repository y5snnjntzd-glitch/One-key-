import SwiftUI
#if os(iOS)
import UIKit
#elseif os(watchOS)
import WatchKit
#endif

// Compiled into BOTH targets. No WatchConnectivity call in BLEAdapter.
struct LabAccessView: View {
    @StateObject private var adapter = BLEAdapter()
    @AppStorage("onekey.lab.readerPublicKey") private var readerKey = ""
    @State private var ownKey = ""
    @State private var keyError = false
    @State private var selfTestResult = ""
    private var active: Bool {
        switch adapter.state {
        case .discovering, .discovered, .authenticating, .authenticated, .opening: return true
        default: return false
        }
    }
    var body: some View {
        List {
            Section("Ключ устройства") {
                Button("Показать публичный ключ") {
                    do { ownKey = try DeviceKey.publicKeyHex(); keyError = false }
                    catch { keyError = true }
                }
                Button("Самопроверка ключа (без ESP32)") {
                    do { selfTestResult = try DeviceKey.selfTest() ? "Подпись и проверка работают" : "Самопроверка не пройдена" }
                    catch { selfTestResult = "Ошибка Keychain или подписи" }
                }
                if !selfTestResult.isEmpty { Text(selfTestResult) }
                if keyError { Text("Ключ недоступен. Разблокируйте устройство.") }
                if !ownKey.isEmpty {
                    Text(ownKey).font(.system(.caption2, design: .monospaced))
                    #if os(iOS)
                    Button("Скопировать") { UIPasteboard.general.string = ownKey }
                    #endif
                }
            }
            Section("Стенд ESP32 · door-01") {
                TextField("Публичный ключ ESP32 (hex)", text: $readerKey)
                    .autocorrectionDisabled().disabled(active)
                Button("Проверить доступ") {
                    adapter.start(DoorCredential(doorID: "Стенд", readerPublicKeyHex: readerKey))
                }.disabled(active || Data(oneKeyHex: readerKey) == nil)
                Text(adapter.state.label)
                if case .granted(let metrics) = adapter.state {
                    Text("\(metrics.elapsedMS) мс")
                    if let rssi = metrics.rssi { Text("RSSI: \(rssi) dBm") }
                }
                if active { Button("Отмена", role: .destructive) { adapter.cancel() } }
            }
            Section { Text("Только лабораторный стенд. Не используйте для охраны объектов.").font(.caption2) }
        }.navigationTitle("BLE-стенд").onDisappear { adapter.cancel() }
    }
}
