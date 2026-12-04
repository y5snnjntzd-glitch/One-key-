import SwiftUI
import CoreBluetooth

final class BLEScanner: NSObject, ObservableObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    struct Device: Identifiable {
        let id: UUID
        var name: String
        var rssi: Int
        var peripheral: CBPeripheral
    }
    @Published private(set) var devices: [Device] = []
    @Published private(set) var status = "Готово к поиску"
    @Published private(set) var scanning = false
    private var manager: CBCentralManager?
    private var requested = false
    private var connected: CBPeripheral?
    private var timeout: DispatchWorkItem?
    func start() {
        requested = true
        devices = []
        if manager == nil { manager = CBCentralManager(delegate: self, queue: .main) }
        if manager?.state == .poweredOn { begin() }
        else if let manager { centralManagerDidUpdateState(manager) }
    }
    private func begin() {
        guard !scanning, let manager else { return }
        manager.scanForPeripherals(withServices: nil)
        scanning = true
        status = "Поиск BLE..."
        let work = DispatchWorkItem { [weak self] in self?.stopScan() }
        timeout = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 12, execute: work)
    }
    func stopScan() {
        requested = false
        timeout?.cancel()
        manager?.stopScan()
        scanning = false
        if connected == nil { status = "Поиск завершён" }
    }
    func connect(_ device: Device) {
        stopScan()
        if let connected { manager?.cancelPeripheralConnection(connected) }
        guard manager?.state == .poweredOn else { status = "Bluetooth недоступен"; return }
        connected = device.peripheral
        status = "Подключение..."
        manager?.connect(device.peripheral)
    }
    func close() {
        stopScan()
        if let connected { manager?.cancelPeripheralConnection(connected) }
        connected = nil
    }
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        switch central.state {
        case .poweredOn: if requested { begin() } else { status = "Bluetooth включён" }
        case .poweredOff: stopScan(); status = "Bluetooth выключен"
        case .unauthorized: stopScan(); status = "Нет разрешения Bluetooth"
        case .unsupported: stopScan(); status = "BLE не поддерживается"
        default: status = "Подготовка Bluetooth..."
        }
    }
    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral, advertisementData: [String: Any], rssi RSSI: NSNumber) {
        let name = (advertisementData[CBAdvertisementDataLocalNameKey] as? String) ?? peripheral.name ?? "BLE-устройство"
        let device = Device(id: peripheral.identifier, name: name, rssi: RSSI.intValue, peripheral: peripheral)
        if let i = devices.firstIndex(where: { $0.id == device.id }) { devices[i] = device }
        else { devices.append(device) }
    }
    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard peripheral.identifier == connected?.identifier else { central.cancelPeripheralConnection(peripheral); return }
        status = "Подключено. Чтение списка сервисов..."
        peripheral.delegate = self
        peripheral.discoverServices(nil)
    }
    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        guard peripheral.identifier == connected?.identifier else { return }
        connected = nil; status = "Не удалось подключиться"
    }
    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        guard peripheral.identifier == connected?.identifier else { return }
        connected = nil; status = "Отключено"
    }
    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard peripheral.identifier == connected?.identifier else { return }
        status = error == nil ? "Сервисов: \(peripheral.services?.count ?? 0). Ключи не настроены." : "Сервисы недоступны"
    }
}
struct BLEView: View {
    @StateObject private var scanner = BLEScanner()
    @State private var selected: BLEScanner.Device?
    var body: some View {
        List {
            Text(scanner.status).font(.caption)
            Button(scanner.scanning ? "Остановить" : "Найти BLE") {
                if scanner.scanning { scanner.stopScan() } else { scanner.start() }
            }
            ForEach(scanner.devices) { device in
                Button { selected = device } label: {
                    VStack(alignment: .leading) {
                        Text(device.name)
                        Text("\(device.rssi) dBm").font(.caption2).foregroundStyle(.secondary)
                    }
                }
            }
            Text("Подключайтесь только к своим или разрешённым устройствам. Открытие замков пока не реализовано.").font(.caption2)
        }
        .navigationTitle("Bluetooth")
        .confirmationDialog("Подключить разрешённое устройство?", isPresented: Binding(get: { selected != nil }, set: { if !$0 { selected = nil } })) {
            Button("Подключить") { if let selected { scanner.connect(selected) }; selected = nil }
            Button("Отмена", role: .cancel) { selected = nil }
        }
        .onDisappear { scanner.close() }
    }
}
