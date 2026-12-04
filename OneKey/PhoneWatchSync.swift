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


// OneKey-owned demonstration protocol. Not a Sigur integration.
import CryptoKit
import CoreBluetooth
import Security

private enum DemoAccessProtocol {
    static let service = CBUUID(string: "1E2FAE50-585B-4FBD-AC77-E9D46C35F001")
    static let challenge = CBUUID(string: "1E2FAE50-585B-4FBD-AC77-E9D46C35F002")
    static let proof = CBUUID(string: "1E2FAE50-585B-4FBD-AC77-E9D46C35F003")
    static func message(_ nonce: Data) -> Data {
        Data("OneKey/demo-access/v1".utf8) + nonce
    }
    static func loadKey() throws -> P256.Signing.PrivateKey {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "OneKey.demo-access",
            kSecAttrAccount as String: "p256-v1"
        ]
        var read = query
        read[kSecReturnData as String] = true
        read[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let code = SecItemCopyMatching(read as CFDictionary, &result)
        if code == errSecSuccess, let data = result as? Data {
            return try P256.Signing.PrivateKey(rawRepresentation: data)
        }
        guard code == errSecItemNotFound else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(code)) }
        let key = P256.Signing.PrivateKey()
        var write = query
        write[kSecValueData as String] = key.rawRepresentation
        write[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        let status = SecItemAdd(write as CFDictionary, nil)
        guard status == errSecSuccess else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
        return key
    }
}

final class DemoDigitalAccess: NSObject, ObservableObject, CBCentralManagerDelegate, CBPeripheralDelegate, CBPeripheralManagerDelegate {
    @Published private(set) var status = "Готов к тесту"
    @Published private(set) var publicKey = ""
    @Published private(set) var busy = false
    private var key: P256.Signing.PrivateKey?
    private var allowed: P256.Signing.PublicKey?
    private var central: CBCentralManager?
    private var reader: CBPeripheralManager?
    private var peer: CBPeripheral?
    private var proof: CBCharacteristic?
    private var challenges: [UUID: (Data, Date)] = [:]
    private var timeout: DispatchWorkItem?
    private var mode = 0

    func prepareKey() {
        do {
            key = try DemoAccessProtocol.loadKey()
            publicKey = key?.publicKey.x963Representation.base64EncodedString() ?? ""
            status = "Тестовый ключ готов"
        } catch { status = "Не удалось получить ключ: \(error.localizedDescription)" }
    }
    func startClient() {
        stop()
        if key == nil { prepareKey() }
        guard key != nil else { return }
        mode = 1
        busy = true
        status = "Поиск тестового считывателя OneKey"
        central = CBCentralManager(delegate: self, queue: .main)
        let timer = DispatchWorkItem { [weak self] in
            guard let self, self.mode == 1 else { return }
            self.finish("Тайм-аут теста")
        }
        timeout = timer
        DispatchQueue.main.asyncAfter(deadline: .now() + 20, execute: timer)
    }
    func startReader(_ encoded: String) {
        stop()
        guard let bytes = Data(base64Encoded: encoded.trimmingCharacters(in: .whitespacesAndNewlines)),
              let pk = try? P256.Signing.PublicKey(x963Representation: bytes) else {
            status = "Вставьте публичный ключ с другого iPhone"; return
        }
        allowed = pk
        mode = 2
        busy = true
        status = "Подготовка тестового считывателя"
        reader = CBPeripheralManager(delegate: self, queue: .main)
    }
    func stop() {
        mode = 0
        timeout?.cancel(); timeout = nil
        central?.stopScan()
        if let peer { central?.cancelPeripheralConnection(peer) }
        peer = nil; proof = nil; central = nil
        reader?.stopAdvertising(); reader?.removeAllServices(); reader = nil
        challenges.removeAll(); allowed = nil
        busy = false
    }
    private func finish(_ text: String) { stop(); status = text }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        guard mode == 1 else { return }
        if central.state == .poweredOn {
            central.scanForPeripherals(withServices: [DemoAccessProtocol.service])
        } else if [.poweredOff, .unauthorized, .unsupported].contains(central.state) {
            finish("Bluetooth недоступен")
        }
    }
    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral, advertisementData: [String: Any], rssi RSSI: NSNumber) {
        guard mode == 1, peer == nil else { return }
        central.stopScan(); peer = peripheral
        peripheral.delegate = self
        central.connect(peripheral)
        status = "Подключение к тестовому считывателю"
    }
    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard mode == 1, peripheral.identifier == peer?.identifier else { return }
        peripheral.discoverServices([DemoAccessProtocol.service])
    }
    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        if mode == 1 { finish("Не удалось подключиться") }
    }
    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        if mode == 1 { finish("Считыватель отключился") }
    }
    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard mode == 1, let service = peripheral.services?.first(where: { $0.uuid == DemoAccessProtocol.service }), error == nil else {
            if mode == 1 { finish("Тестовый сервис не найден") }; return
        }
        peripheral.discoverCharacteristics([DemoAccessProtocol.challenge, DemoAccessProtocol.proof], for: service)
    }
    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard mode == 1, error == nil,
              let challenge = service.characteristics?.first(where: { $0.uuid == DemoAccessProtocol.challenge }),
              let proof = service.characteristics?.first(where: { $0.uuid == DemoAccessProtocol.proof }) else {
            if mode == 1 { finish("Тестовый протокол недоступен") }; return
        }
        self.proof = proof
        peripheral.readValue(for: challenge)
    }
    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard mode == 1, characteristic.uuid == DemoAccessProtocol.challenge else { return }
        guard error == nil, let nonce = characteristic.value, nonce.count == 32, let key, let proof else {
            finish("Некорректный запрос"); return
        }
        do {
            let signature = try key.signature(for: DemoAccessProtocol.message(nonce)).rawRepresentation
            guard peripheral.maximumWriteValueLength(for: .withResponse) >= signature.count else {
                finish("Размер BLE-пакета недостаточен"); return
            }
            peripheral.writeValue(signature, for: proof, type: .withResponse)
        } catch { finish("Ошибка подписи") }
    }
    func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        guard mode == 1, characteristic.uuid == DemoAccessProtocol.proof else { return }
        finish(error == nil ? "Тестовый считыватель принял подпись" : "Тестовый считыватель отклонил подпись")
    }

    func peripheralManagerDidUpdateState(_ peripheral: CBPeripheralManager) {
        guard mode == 2 else { return }
        if peripheral.state == .poweredOn {
            let challenge = CBMutableCharacteristic(type: DemoAccessProtocol.challenge, properties: [.read], value: nil, permissions: [.readable])
            let proof = CBMutableCharacteristic(type: DemoAccessProtocol.proof, properties: [.write], value: nil, permissions: [.writeable])
            let service = CBMutableService(type: DemoAccessProtocol.service, primary: true)
            service.characteristics = [challenge, proof]
            peripheral.add(service)
        } else if [.poweredOff, .unauthorized, .unsupported].contains(peripheral.state) {
            finish("Bluetooth недоступен")
        }
    }
    func peripheralManager(_ peripheral: CBPeripheralManager, didAdd service: CBService, error: Error?) {
        guard mode == 2 else { return }
        guard error == nil else { finish("Не удалось создать тестовый сервис"); return }
        peripheral.startAdvertising([CBAdvertisementDataServiceUUIDsKey: [DemoAccessProtocol.service]])
    }
    func peripheralManagerDidStartAdvertising(_ peripheral: CBPeripheralManager, error: Error?) {
        guard mode == 2 else { return }
        if error == nil { status = "Считыватель готов. Запустите тест на другом iPhone." }
        else { finish("Не удалось запустить считыватель") }
    }
    func peripheralManager(_ peripheral: CBPeripheralManager, didReceiveRead request: CBATTRequest) {
        guard mode == 2, request.characteristic.uuid == DemoAccessProtocol.challenge else {
            peripheral.respond(to: request, withResult: .requestNotSupported); return
        }
        let id = request.central.identifier
        if request.offset == 0 {
            challenges = challenges.filter { Date().timeIntervalSince($0.value.1) < 15 }
            guard challenges.count < 32 || challenges[id] != nil else {
                peripheral.respond(to: request, withResult: .insufficientResources); return
            }
            var nonce = Data(count: 32)
            let result = nonce.withUnsafeMutableBytes { ptr in SecRandomCopyBytes(kSecRandomDefault, 32, ptr.baseAddress!) }
            guard result == errSecSuccess else { peripheral.respond(to: request, withResult: .unlikelyError); return }
            challenges[id] = (nonce, Date())
        }
        guard let (nonce, issued) = challenges[id], Date().timeIntervalSince(issued) < 15, request.offset <= nonce.count else {
            peripheral.respond(to: request, withResult: .invalidOffset); return
        }
        request.value = nonce.subdata(in: request.offset..<nonce.count)
        peripheral.respond(to: request, withResult: .success)
    }
    func peripheralManager(_ peripheral: CBPeripheralManager, didReceiveWrite requests: [CBATTRequest]) {
        guard let request = requests.first else { return }
        let entry = challenges.removeValue(forKey: request.central.identifier)
        guard mode == 2, requests.count == 1, request.characteristic.uuid == DemoAccessProtocol.proof,
              request.offset == 0, let bytes = request.value, let allowed,
              let (nonce, issued) = entry, Date().timeIntervalSince(issued) < 15,
              let signature = try? P256.Signing.ECDSASignature(rawRepresentation: bytes),
              allowed.isValidSignature(signature, for: DemoAccessProtocol.message(nonce)) else {
            peripheral.respond(to: request, withResult: .insufficientAuthorization)
            status = "Доступ отклонён: тестовая подпись не подтверждена"; return
        }
        peripheral.respond(to: request, withResult: .success)
        status = "Доступ подтверждён (демо, без управления дверью)"
    }
}

struct DigitalAccessView: View {
    @StateObject private var access = DemoDigitalAccess()
    @State private var trustedKey = ""
    var body: some View {
        Form {
            Section("Статус") { Text(access.status) }
            Section("Мой цифровой ключ") {
                Button("Создать или загрузить ключ") { access.prepareKey() }.disabled(access.busy)
                if !access.publicKey.isEmpty {
                    Button("Скопировать публичный ключ") { UIPasteboard.general.string = access.publicKey }
                    Text(access.publicKey).font(.caption2).textSelection(.enabled)
                }
                Button("Проверить доступ по Bluetooth") { access.startClient() }.disabled(access.busy)
            }
            Section("Тестовый считыватель на втором iPhone") {
                TextField("Разрешённый публичный ключ", text: $trustedKey, axis: .vertical)
                    .autocorrectionDisabled().textInputAutocapitalization(.never)
                    .disabled(access.busy)
                Button("Запустить тестовый считыватель") { access.startReader(trustedKey) }.disabled(access.busy)
            }
            if access.busy { Button("Остановить") { access.stop() } }
            Section {
                Text("Собственный демонстрационный протокол OneKey. Нужны два iPhone с открытым приложением. Публичный ключ передаётся владельцу тестового считывателя вручную. Реальные замки, Sigur, NFC и фоновый доступ здесь не реализованы. Не использовать для защиты объектов: нет взаимной аутентификации и защиты от ретрансляции.")
                    .font(.caption)
            }
        }.navigationTitle("Цифровой доступ")
            .onDisappear { access.stop() }
    }
}
