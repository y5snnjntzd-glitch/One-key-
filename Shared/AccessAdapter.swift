import Foundation
import Combine
import CryptoKit
import Security

struct DoorCredential {
    let doorID: String
    let readerID: String
    let readerPublicKeyHex: String
    let qrPayload: String?
    init(doorID: String, readerID: String = "door-01", readerPublicKeyHex: String = "", qrPayload: String? = nil) {
        self.doorID = doorID; self.readerID = readerID
        self.readerPublicKeyHex = readerPublicKeyHex; self.qrPayload = qrPayload
    }
}
struct AccessMetrics: Equatable {
    let elapsedMS: Int
    let rssi: Int?
}
enum AccessError: String, Error, Equatable {
    case invalidCredential = "Некорректный пропуск или ключ считывателя"
    case bluetoothUnavailable = "Bluetooth недоступен"
    case timeout = "Время ожидания истекло"
    case transport = "Ошибка BLE-соединения"
    case protocolError = "Несовместимый протокол"
    case readerNotTrusted = "Подпись считывателя не подтверждена"
    case keyUnavailable = "Ключ устройства недоступен"
    case denied = "Доступ отклонён"
    case uncertain = "Результат не подтверждён: проверьте стенд, не повторяйте автоматически"
}
enum AccessState: Equatable {
    case idle, discovering, discovered, authenticating, authenticated, opening
    case presentedQR(String), granted(AccessMetrics), failed(AccessError)
    var label: String {
        switch self {
        case .idle: return "Готово"
        case .discovering: return "Поиск считывателя"
        case .discovered: return "Считыватель найден"
        case .authenticating: return "Проверка считывателя"
        case .authenticated: return "Считыватель подтверждён"
        case .opening: return "Проверка доступа"
        case .presentedQR: return "QR готов к показу; решение принимает внешний сканер"
        case .granted: return "Стенд подтвердил доступ"
        case .failed(let error): return error.rawValue
        }
    }
}
// All operations and state transitions occur on the main queue.
// authenticate prepares a proof; open sends the signed action.
protocol AccessAdapter: AnyObject {
    var state: AccessState { get }
    func discover(_ credential: DoorCredential)
    func authenticate()
    func open()
    func cancel()
}
final class QRAdapter: ObservableObject, AccessAdapter {
    @Published private(set) var state: AccessState = .idle
    private var payload: String?
    func discover(_ credential: DoorCredential) {
        cancel()
        guard let value = credential.qrPayload, !value.isEmpty, value.utf8.count <= 2000 else {
            state = .failed(.invalidCredential); return
        }
        payload = value; state = .discovered
    }
    func authenticate() {
        guard state == .discovered else { return }
        // Local validation only, not authentication by the issuer.
        state = .authenticated
    }
    func open() {
        guard state == .authenticated, let payload else { return }
        state = .presentedQR(payload)
    }
    func cancel() { payload = nil; state = .idle }
}

enum DeviceKey {
    private static let query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "OneKey.lab.v1", kSecAttrAccount as String: "p256"
    ]
    static func load() throws -> P256.Signing.PrivateKey {
        var read = query
        read[kSecReturnData as String] = true
        read[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let rc = SecItemCopyMatching(read as CFDictionary, &result)
        if rc == errSecSuccess, let bytes = result as? Data {
            return try P256.Signing.PrivateKey(rawRepresentation: bytes)
        }
        guard rc == errSecItemNotFound else { throw AccessError.keyUnavailable }
        let key = P256.Signing.PrivateKey()
        var entry = query
        entry[kSecValueData as String] = key.rawRepresentation
        entry[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        let added = SecItemAdd(entry as CFDictionary, nil)
        if added == errSecDuplicateItem { return try load() }
        guard added == errSecSuccess else { throw AccessError.keyUnavailable }
        return key
    }
    static func publicKeyHex() throws -> String { try load().publicKey.x963Representation.hexString }
    static func selfTest() throws -> Bool {
        let key = try load()
        let n = try nonce()
        let signature = try key.signature(for: n)
        var changed = n; changed[0] ^= 1
        return key.publicKey.isValidSignature(signature, for: n) &&
            !key.publicKey.isValidSignature(signature, for: changed)
    }
    static func nonce() throws -> Data {
        var bytes = Data(count: 32)
        let rc = bytes.withUnsafeMutableBytes { p in SecRandomCopyBytes(kSecRandomDefault, 32, p.baseAddress!) }
        guard rc == errSecSuccess else { throw AccessError.keyUnavailable }
        return bytes
    }
}
extension Data {
    var hexString: String { map { String(format: "%02x", $0) }.joined() }
    init?(oneKeyHex text: String) {
        let s = Array(text.trimmingCharacters(in: .whitespacesAndNewlines).utf8)
        guard s.count == 130 else { return nil }
        var bytes = [UInt8]()
        for i in stride(from: 0, to: s.count, by: 2) {
            guard let b = UInt8(String(decoding: s[i...i+1], as: UTF8.self), radix: 16) else { return nil }
            bytes.append(b)
        }
        guard bytes.first == 4 else { return nil }
        self = Data(bytes)
    }
}
enum LabWire {
    static let readerID = "door-01"
    static func message(_ role: String, client: Data, challenge: Data, status: UInt8? = nil) -> Data {
        var d = Data("OneKey/v1/\(role)\0".utf8)
        d.append(Data(readerID.utf8)); d.append(client); d.append(challenge)
        if let status { d.append(status) }
        return d
    }
    static func frames(op: UInt8, bytes: Data) -> [Data] {
        precondition(bytes.count % 16 == 0)
        return stride(from: 0, to: bytes.count, by: 16).map { offset in
            Data([op, UInt8(offset / 16)]) + bytes.subdata(in: offset..<offset+16)
        }
    }
}
