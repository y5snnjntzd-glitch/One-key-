import Foundation
import SwiftUI
import WatchConnectivity
import UIKit
import CoreNFC

final class PhoneWatchSync: NSObject, ObservableObject, WCSessionDelegate {
    static let shared = PhoneWatchSync()
    @Published private(set) var status = "Подготовка связи с часами"
    private var latest: Data?
    override private init() {
        super.init()
        if WCSession.isSupported() {
            WCSession.default.delegate = self
            WCSession.default.activate()
        } else { status = "WatchConnectivity недоступен" }
    }
    private struct TransferPass: Codable {
        let id: UUID
        let title: String
        let demo: Bool
        let png: Data
    }
    func publish(_ passes: [QRPass]) {
        do {
            let images = try passes.map { pass -> TransferPass in
                guard let png = QRRenderer.make(pass.payload)?.pngData() else {
                    throw CocoaError(.fileWriteUnknown)
                }
                return TransferPass(id: pass.id, title: pass.title, demo: pass.demo, png: png)
            }
            latest = try JSONEncoder().encode(images)
            send()
        } catch { status = "Не удалось подготовить QR для часов" }
    }
    private func send() {
        guard WCSession.isSupported(), let latest else { return }
        let session = WCSession.default
        guard session.activationState == .activated else { status = "Подготовка связи с часами"; return }
        guard session.isPaired, session.isWatchAppInstalled else { status = "Установите OneKey на Apple Watch"; return }
        do {
            try session.updateApplicationContext(["passes": latest])
            status = "QR переданы в очередь синхронизации"
        } catch { status = "Не удалось синхронизировать QR: \(error.localizedDescription)" }
    }
    func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?) {
        DispatchQueue.main.async {
            if activationState == .activated { self.send() }
            else { self.status = "Связь с Apple Watch недоступна" }
        }
    }
    func sessionDidBecomeInactive(_ session: WCSession) {}
    func sessionDidDeactivate(_ session: WCSession) { session.activate() }
    func sessionWatchStateDidChange(_ session: WCSession) { DispatchQueue.main.async { self.send() } }
}

#if ONEKEY_NFC
final class NFCReader: NSObject, ObservableObject, NFCNDEFReaderSessionDelegate {
    @Published private(set) var status = "Готово к чтению NDEF"
    private var session: NFCNDEFReaderSession?
    func start() {
        guard NFCNDEFReaderSession.readingAvailable else { status = "NFC недоступен"; return }
        session = NFCNDEFReaderSession(delegate: self, queue: nil, invalidateAfterFirstRead: true)
        session?.alertMessage = "Поднесите iPhone к своей NFC-метке"
        session?.begin()
    }
    func readerSession(_ session: NFCNDEFReaderSession, didInvalidateWithError error: Error) {
        DispatchQueue.main.async {
            self.session = nil
            if (error as? NFCReaderError)?.code != .readerSessionInvalidationErrorFirstNDEFTagRead {
                self.status = error.localizedDescription
            }
        }
    }
    func readerSession(_ session: NFCNDEFReaderSession, didDetectNDEFs messages: [NFCNDEFMessage]) {
        let count = messages.reduce(0) { $0 + $1.records.count }
        DispatchQueue.main.async { self.status = "Прочитано записей NDEF: \(count)" }
    }
}
#endif
struct NFCView: View {
    #if ONEKEY_NFC
    @StateObject private var reader = NFCReader()
    #endif
    var body: some View {
        List {
            #if ONEKEY_NFC
            Text(reader.status)
            Button("Прочитать NFC-метку") { reader.start() }
            #else
            Text("Чтение NFC подготовлено в исходниках. Для включения нужна подпись с разрешением Core NFC.")
            #endif
            Text("Чтение меток NDEF не означает эмуляцию карты, выпуск ключа или открытие замка.")
                .font(.caption).foregroundStyle(.secondary)
        }.navigationTitle("NFC")
    }
}
