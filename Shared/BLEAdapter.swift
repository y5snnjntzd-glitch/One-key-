import Foundation
import Combine
import CoreBluetooth
import CryptoKit

final class BLEAdapter: NSObject, ObservableObject, AccessAdapter, CBCentralManagerDelegate, CBPeripheralDelegate {
    @Published private(set) var state: AccessState = .idle
    @Published private(set) var rssi: Int?
    private static let service = CBUUID(string: "F1A10000-0EC0-4E22-A07D-515E8A6C0001")
    private static let commandID = CBUUID(string: "F1A10000-0EC0-4E22-A07D-515E8A6C0002")
    private static let challengeID = CBUUID(string: "F1A10000-0EC0-4E22-A07D-515E8A6C0003")
    private static let resultID = CBUUID(string: "F1A10000-0EC0-4E22-A07D-515E8A6C0004")
    private var central: CBCentralManager?
    private var peer: CBPeripheral?
    private var command: CBCharacteristic?
    private var challengeChar: CBCharacteristic?
    private var resultChar: CBCharacteristic?
    private var trusted: P256.Signing.PublicKey?
    private var deviceKey: P256.Signing.PrivateKey?
    private var clientNonce = Data(), challenge = Data(), proof = Data()
    private var queue: [Data] = []
    private var deadline: DispatchWorkItem?
    private var automatic = false
    private var startTime: TimeInterval = 0
    private var issuedOpen = false

    func start(_ credential: DoorCredential) {
        discover(credential); automatic = true
    }
    func discover(_ credential: DoorCredential) {
        cancel()
        guard credential.readerID == LabWire.readerID,
              let raw = Data(oneKeyHex: credential.readerPublicKeyHex),
              let key = try? P256.Signing.PublicKey(x963Representation: raw) else { fail(.invalidCredential); return }
        do { deviceKey = try DeviceKey.load(); clientNonce = try DeviceKey.nonce() }
        catch { fail(.keyUnavailable); return }
        trusted = key
        startTime = ProcessInfo.processInfo.systemUptime
        state = .discovering
        central = CBCentralManager(delegate: self, queue: .main)
        timeout(after: 20)
    }
    func authenticate() {
        guard state == .discovered, peer != nil, command != nil else { return }
        state = .authenticating
        queue = LabWire.frames(op: 1, bytes: clientNonce)
        timeout(after: 10); sendNext()
    }
    func open() {
        guard state == .authenticated, proof.count == 64 else { return }
        state = .opening
        queue = LabWire.frames(op: 2, bytes: proof)
        timeout(after: 10); sendNext()
    }
    func cancel() {
        let uncertain = issuedOpen
        cleanup(); state = uncertain ? .failed(.uncertain) : .idle; rssi = nil
    }
    private func cleanup() {
        deadline?.cancel(); deadline = nil
        central?.stopScan()
        if let peer { peer.delegate = nil; central?.cancelPeripheralConnection(peer) }
        central?.delegate = nil; central = nil; peer = nil
        command = nil; challengeChar = nil; resultChar = nil
        trusted = nil; deviceKey = nil; queue = []
        clientNonce = Data(); challenge = Data(); proof = Data()
        automatic = false; issuedOpen = false
    }
    private func fail(_ error: AccessError) {
        let final = issuedOpen && error != .denied ? AccessError.uncertain : error
        cleanup(); state = .failed(final)
    }
    private func timeout(after seconds: Double) {
        deadline?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.fail(.timeout) }
        deadline = work; DispatchQueue.main.asyncAfter(deadline: .now()+seconds, execute: work)
    }
    private func sendNext() {
        guard let peer, let command else { fail(.transport); return }
        if !queue.isEmpty {
            let frame = queue.removeFirst()
            guard peer.maximumWriteValueLength(for: .withResponse) >= frame.count else { fail(.protocolError); return }
            if state == .opening && queue.isEmpty { issuedOpen = true }
            peer.writeValue(frame, for: command, type: .withResponse)
        } else if state == .authenticating, let challengeChar { peer.readValue(for: challengeChar) }
        else if state == .opening, let resultChar { peer.readValue(for: resultChar) }
        else { fail(.protocolError) }
    }
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        guard central === self.central else { return }
        switch central.state {
        case .poweredOn: if state == .discovering { central.scanForPeripherals(withServices: [Self.service]) }
        case .poweredOff, .unauthorized, .unsupported: fail(.bluetoothUnavailable)
        default: break
        }
    }
    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral, advertisementData: [String: Any], rssi RSSI: NSNumber) {
        guard central === self.central, state == .discovering, peer == nil else { return }
        // RSSI is measured, not an access-control decision.
        rssi = RSSI.intValue == 127 ? nil : RSSI.intValue
        central.stopScan(); peer = peripheral; peripheral.delegate = self; central.connect(peripheral)
    }
    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard central === self.central, peripheral === peer, state == .discovering else { return }
        peripheral.discoverServices([Self.service])
    }
    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        if central === self.central, peripheral === peer { fail(.transport) }
    }
    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        if central === self.central, peripheral === peer { fail(.transport) }
    }
    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard peripheral === peer, state == .discovering else { return }
        guard error == nil, let service = peripheral.services?.first(where: { $0.uuid == Self.service }) else { fail(.protocolError); return }
        peripheral.discoverCharacteristics([Self.commandID, Self.challengeID, Self.resultID], for: service)
    }
    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard peripheral === peer, state == .discovering else { return }
        guard error == nil,
              let cmd = service.characteristics?.first(where: { $0.uuid == Self.commandID && $0.properties.contains(.write) }),
              let ch = service.characteristics?.first(where: { $0.uuid == Self.challengeID && $0.properties.contains(.read) }),
              let result = service.characteristics?.first(where: { $0.uuid == Self.resultID && $0.properties.contains(.read) }) else { fail(.protocolError); return }
        command = cmd; challengeChar = ch; resultChar = result
        state = .discovered; timeout(after: 10)
        if automatic { authenticate() }
    }
    func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        guard peripheral === peer, characteristic.uuid == Self.commandID, state == .authenticating || state == .opening else { return }
        guard error == nil else { fail(.transport); return }
        sendNext()
    }
    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard peripheral === peer else { return }
        guard error == nil, let bytes = characteristic.value, let trusted else { fail(.transport); return }
        if state == .authenticating, characteristic.uuid == Self.challengeID {
            guard bytes.count == 100, let deviceKey else { fail(.protocolError); return }
            let body = Data(bytes.prefix(36))
            guard let sig = try? P256.Signing.ECDSASignature(rawRepresentation: Data(bytes.suffix(64))),
                  trusted.isValidSignature(sig, for: LabWire.message("reader", client: clientNonce, challenge: body)) else { fail(.readerNotTrusted); return }
            do { proof = try deviceKey.signature(for: LabWire.message("open", client: clientNonce, challenge: body)).rawRepresentation }
            catch { fail(.keyUnavailable); return }
            challenge = body; state = .authenticated; timeout(after: 8)
            if automatic { open() }
        } else if state == .opening, characteristic.uuid == Self.resultID {
            guard bytes.count == 65, let code = bytes.first, code <= 1,
                  let sig = try? P256.Signing.ECDSASignature(rawRepresentation: Data(bytes.suffix(64))),
                  trusted.isValidSignature(sig, for: LabWire.message("result", client: clientNonce, challenge: challenge, status: code)) else { fail(.protocolError); return }
            if code == 0 { fail(.denied); return }
            let metrics = AccessMetrics(elapsedMS: Int((ProcessInfo.processInfo.systemUptime-startTime)*1000), rssi: rssi)
            cleanup(); state = .granted(metrics)
        }
    }
}
