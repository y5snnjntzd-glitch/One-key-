import SwiftUI
import UIKit
import VisionKit
import Vision
import AVFoundation
import CoreImage
import CoreImage.CIFilterBuiltins
import PhotosUI
import Security
import CoreLocation

@main struct OneKeyApp: App {
    var body: some Scene { WindowGroup { HomeView() } }
}

enum PassKind: String, Codable, CaseIterable, Identifiable {
    case access = "Пропуск", fitness = "Фитнес", transport = "Транспорт", other = "Другое"
    var id: String { rawValue }
    var icon: String {
        switch self { case .access: return "door.left.hand.open"; case .fitness: return "figure.run"; case .transport: return "tram.fill"; case .other: return "qrcode" }
    }
    var color: Color {
        switch self { case .access: return .indigo; case .fitness: return .teal; case .transport: return .blue; case .other: return .purple }
    }
}
struct QRPass: Codable, Identifiable {
    var id = UUID()
    var title: String
    var kind: PassKind
    var payload: String
    var demo = false
    var favorite: Bool? = nil
    var latitude: Double? = nil
    var longitude: Double? = nil
}

// Local-only Keychain storage. No network, no third-party SDKs.
enum Vault {
    static let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "OneKey.local", kSecAttrAccount as String: "passes-v1"]
    static func load() throws -> [QRPass] {
        var q = query
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &result)
        if status == errSecItemNotFound { return [QRPass(title: "Тестовый пропуск", kind: .access, payload: "ONEKEY-DEMO-NOT-A-TICKET", demo: true)] }
        guard status == errSecSuccess, let data = result as? Data else { throw VaultError.failed(status) }
        return try JSONDecoder().decode([QRPass].self, from: data)
    }
    static func save(_ passes: [QRPass]) throws {
        let data = try JSONEncoder().encode(passes)
        let status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var q = query
            q[kSecValueData as String] = data
            q[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            let added = SecItemAdd(q as CFDictionary, nil)
            guard added == errSecSuccess else { throw VaultError.failed(added) }
        } else if status != errSecSuccess { throw VaultError.failed(status) }
    }
    enum VaultError: Error { case failed(OSStatus) }
}

struct HomeView: View {
    @StateObject private var watchSync = PhoneWatchSync.shared
    @State private var passes: [QRPass] = []
    @State private var ready = false
    @StateObject private var locator = PassLocator()
    @State private var search = ""
    @State private var editing: QRPass?
    @State private var showAdd = false
    @State private var selected: QRPass?
    @State private var errorMessage: String?
    private var ordered: [QRPass] {
        passes.sorted { a, b in
            if (a.favorite == true) != (b.favorite == true) { return a.favorite == true }
            return a.title.localizedStandardCompare(b.title) == .orderedAscending
        }
    }
    private var visible: [QRPass] {
        search.isEmpty ? ordered : ordered.filter { $0.title.localizedCaseInsensitiveContains(search) || $0.kind.rawValue.localizedCaseInsensitiveContains(search) }
    }
    private var nearby: QRPass? {
        guard let current = locator.location, current.horizontalAccuracy >= 0, current.horizontalAccuracy <= 150 else { return nil }
        let candidates = passes.compactMap { pass -> (QRPass, Double)? in
            guard !pass.demo, let lat = pass.latitude, let lon = pass.longitude else { return nil }
            let distance = current.distance(from: CLLocation(latitude: lat, longitude: lon))
            return distance <= 150 ? (pass, distance) : nil
        }
        return candidates.min { $0.1 < $1.1 }?.0
    }
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text("Всё нужное — под рукой.").font(.subheadline).foregroundStyle(.secondary)
                    if passes.isEmpty { ContentUnavailableView("Нет пропусков", systemImage: "qrcode", description: Text("Добавьте собственный QR-код.")) }
                    if let nearby {
                        Button { selected = nearby } label: {
                            Label("Рядом: " + nearby.title, systemImage: "location.fill").frame(maxWidth: .infinity)
                        }.buttonStyle(.borderedProminent).tint(.teal)
                    }
                    if passes.contains(where: { $0.latitude != nil }) {
                        Button("Найти ближайший пропуск") { locator.request() }.disabled(locator.busy)
                        if !locator.status.isEmpty { Text(locator.status).font(.caption).foregroundStyle(.secondary) }
                    }
                    ForEach(visible) { pass in
                        Button { selected = pass } label: {
                            HStack(spacing: 16) {
                                Image(systemName: pass.kind.icon).font(.title2).frame(width: 50, height: 50).background(.white.opacity(0.18), in: RoundedRectangle(cornerRadius: 14))
                                VStack(alignment: .leading, spacing: 5) {
                                    Text(pass.title).font(.headline)
                                    Text(pass.demo ? "ДЕМО • не билет" : pass.kind.rawValue).font(.caption).opacity(0.85)
                                }
                                Spacer()
                                Image(systemName: pass.favorite == true ? "star.fill" : "qrcode").font(.title2)
                            }.padding(18).foregroundStyle(.white).background(pass.kind.color.gradient, in: RoundedRectangle(cornerRadius: 22))
                        }.buttonStyle(.plain)
                        .contextMenu {
                            Button(pass.favorite == true ? "Убрать из избранного" : "В избранное") {
                                var updated = pass; updated.favorite = pass.favorite != true; replacePass(updated)
                            }
                            Button("Редактировать") { editing = pass }
                            Button("Удалить", role: .destructive) { commit(passes.filter { $0.id != pass.id }) }
                        }
                    }
                    Button { showAdd = true } label: {
                        Label("Добавить QR-пропуск", systemImage: "plus.circle.fill").frame(maxWidth: .infinity).padding(8)
                    }.buttonStyle(.borderedProminent).disabled(!ready)
                    Text(watchSync.status).font(.footnote).foregroundStyle(.secondary)
                    Button { watchSync.publish(ordered) } label: { Label("Синхронизировать часы", systemImage: "applewatch") }.disabled(!ready)
                    NavigationLink { BLEView() } label: { Label("Bluetooth", systemImage: "antenna.radiowaves.left.and.right") }
                    NavigationLink { NFCView() } label: { Label("NFC", systemImage: "wave.3.right.circle") }
                    Text("QR • избранное, редактирование, подсказки по месту, синхронизация часов.").font(.footnote).foregroundStyle(.secondary)
                }.padding()
            }.navigationTitle("OneKey")
            .searchable(text: $search, prompt: "Найти пропуск")
            .sheet(isPresented: $showAdd) { AddPassView { pass in commit(passes + [pass]) } }
            .sheet(item: $editing) { pass in AddPassView(existing: pass) { replacePass($0) } }
            .fullScreenCover(item: $selected) { QRScreen(pass: $0) }
            .task { guard !ready else { return }; do { passes = try Vault.load(); ready = true; watchSync.publish(ordered); if passes.contains(where: { $0.latitude != nil }) { locator.refreshIfAuthorized() } } catch { errorMessage = "Не удалось открыть хранилище. Перезапустите приложение." } }
            .alert("OneKey", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) { Button("OK") { errorMessage = nil } } message: { Text(errorMessage ?? "") }
        }
    }
    private func replacePass(_ pass: QRPass) { commit(passes.map { $0.id == pass.id ? pass : $0 }) }
    private func commit(_ newPasses: [QRPass]) { do { try Vault.save(newPasses); passes = newPasses; watchSync.publish(ordered) } catch { errorMessage = "Не удалось сохранить изменения." } }
}

struct AddPassView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var kind = PassKind.access
    @State private var payload = ""
    @State private var scanner = false
    @State private var photo: PhotosPickerItem?
    @State private var message: String?
    @StateObject private var locator = PassLocator()
    @State private var latitude: Double?
    @State private var longitude: Double?
    let existing: QRPass?
    let onSave: (QRPass) -> Void
    init(existing: QRPass? = nil, onSave: @escaping (QRPass) -> Void) {
        self.existing = existing
        self.onSave = onSave
        _title = State(initialValue: existing?.title ?? "")
        _kind = State(initialValue: existing?.kind ?? .access)
        _payload = State(initialValue: existing?.payload ?? "")
        _latitude = State(initialValue: existing?.latitude)
        _longitude = State(initialValue: existing?.longitude)
    }
    private func save() {
        var pass = existing ?? QRPass(title: title, kind: kind, payload: payload)
        pass.title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        pass.kind = kind; pass.payload = payload; pass.latitude = latitude; pass.longitude = longitude
        onSave(pass); dismiss()
    }
    var body: some View {
        NavigationStack {
            Form {
                Section("Пропуск") {
                    TextField("Название", text: $title)
                    Picker("Тип", selection: $kind) { ForEach(PassKind.allCases) { Text($0.rawValue).tag($0) } }
                }
                Section("QR-код") {
                    Button { requestScanner() } label: { Label("Сканировать камерой", systemImage: "camera") }
                    PhotosPicker(selection: $photo, matching: .images) { Label("Импортировать из фото", systemImage: "photo") }
                    TextField("Содержимое QR (вручную)", text: $payload, axis: .vertical).textInputAutocapitalization(.never).autocorrectionDisabled()
                }
                Section("Местоположение (необязательно)") {
                    if latitude != nil { Label("Место сохранено", systemImage: "location.fill") }
                    Button("Привязать к текущему месту") { locator.request() }.disabled(locator.busy)
                    if latitude != nil { Button("Удалить привязку", role: .destructive) { latitude = nil; longitude = nil } }
                    if !locator.status.isEmpty { Text(locator.status).font(.caption) }
                    Text("OneKey предлагает ближайший QR при открытии приложения или ручном поиске. Координаты хранятся локально.").font(.caption).foregroundStyle(.secondary)
                }
                Section { Text("Добавляйте только собственные разрешённые статические QR-пропуска. Динамические билеты могут истекать; приложение не выпускает билеты и не проводит оплату.").font(.footnote).foregroundStyle(.secondary) }
            }
            .navigationTitle(existing == nil ? "Новый пропуск" : "Редактировать пропуск")
            .onReceive(locator.$location) { place in
                guard let place, place.horizontalAccuracy >= 0, place.horizontalAccuracy <= 150 else { return }
                latitude = place.coordinate.latitude; longitude = place.coordinate.longitude
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Отмена") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Сохранить") { save() }.disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || payload.isEmpty || payload.utf8.count > 2000 || QRRenderer.make(payload) == nil) }
            }
            .sheet(isPresented: $scanner) {
                NavigationStack {
                    ScannerView(onResult: { payload = $0; scanner = false }, onError: { scanner = false; message = $0 })
                        .navigationTitle("Сканировать QR").navigationBarTitleDisplayMode(.inline)
                        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Закрыть") { scanner = false } } }
                }
            }
            .onChange(of: photo) { _, item in
                guard let item else { return }
                Task { @MainActor in
                    do {
                        guard let data = try await item.loadTransferable(type: Data.self) else { message = "Фото недоступно."; return }
                        let request = VNDetectBarcodesRequest()
                        request.symbologies = [.qr]
                        try VNImageRequestHandler(data: data).perform([request])
                        let codes = (request.results ?? []).compactMap(\.payloadStringValue)
                        if codes.count == 1 { payload = codes[0] } else { message = codes.isEmpty ? "QR-код не найден." : "Выберите фото с одним QR-кодом." }
                    } catch { message = "Не удалось прочитать фото." }
                    photo = nil
                }
            }
            .alert("QR-код", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) { Button("OK") { message = nil } } message: { Text(message ?? "") }
        }
    }
    private func requestScanner() {
        guard DataScannerViewController.isSupported else { message = "Камера-сканер недоступна. Используйте фото или ручной ввод."; return }
        Task { @MainActor in
            let allowed: Bool
            switch AVCaptureDevice.authorizationStatus(for: .video) {
            case .authorized: allowed = true
            case .notDetermined: allowed = await AVCaptureDevice.requestAccess(for: .video)
            default: allowed = false
            }
            guard allowed, DataScannerViewController.isAvailable else { message = "Разрешите доступ к камере в настройках iPhone или используйте фото."; return }
            scanner = true
        }
    }
}

struct ScannerView: UIViewControllerRepresentable {
    var onResult: (String) -> Void
    var onError: (String) -> Void
    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }
    func makeUIViewController(context: Context) -> DataScannerViewController {
        let vc = DataScannerViewController(recognizedDataTypes: [.barcode(symbologies: [.qr])], qualityLevel: .balanced, recognizesMultipleItems: false, isHighFrameRateTrackingEnabled: false, isPinchToZoomEnabled: true, isGuidanceEnabled: true, isHighlightingEnabled: true)
        vc.delegate = context.coordinator
        DispatchQueue.main.async { do { try vc.startScanning() } catch { onError("Не удалось запустить камеру.") } }
        return vc
    }
    func updateUIViewController(_ uiViewController: DataScannerViewController, context: Context) {}
    static func dismantleUIViewController(_ uiViewController: DataScannerViewController, coordinator: Coordinator) { uiViewController.stopScanning() }
    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        let parent: ScannerView
        var finished = false
        init(parent: ScannerView) { self.parent = parent }
        func dataScanner(_ dataScanner: DataScannerViewController, didAdd addedItems: [RecognizedItem], allItems: [RecognizedItem]) {
            guard !finished else { return }
            for item in addedItems {
                if case .barcode(let code) = item, let value = code.payloadStringValue {
                    finished = true; dataScanner.stopScanning(); parent.onResult(value); break
                }
            }
        }
    }
}

enum QRRenderer {
    static let context = CIContext()
    static func make(_ text: String) -> UIImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let raw = filter.outputImage else { return nil }
        let border: CGFloat = 4
        let extent = raw.extent.insetBy(dx: -border, dy: -border)
        let padded = raw.composited(over: CIImage(color: .white).cropped(to: extent))
        let scaled = padded.transformed(by: CGAffineTransform(scaleX: 12, y: 12))
        guard let cg = context.createCGImage(scaled, from: scaled.extent) else { return nil }
        return UIImage(cgImage: cg)
    }
}
struct QRScreen: View {
    @Environment(\.dismiss) private var dismiss
    let pass: QRPass
    @State private var previousBrightness: CGFloat?
    var body: some View {
        NavigationStack {
            VStack(spacing: 24) {
                Text(pass.title).font(.title2.bold())
                if let image = QRRenderer.make(pass.payload) {
                    Image(uiImage: image).interpolation(.none).resizable().scaledToFit().frame(maxWidth: 300, maxHeight: 300).padding(24).background(.white, in: RoundedRectangle(cornerRadius: 16))
                    Text(pass.demo ? "Тестовый код — не даёт права прохода" : "Используйте только там, где принимается этот пропуск.").font(.footnote).multilineTextAlignment(.center).foregroundStyle(.secondary)
                } else { Text("Не удалось построить QR-код.") }
            }.padding().frame(maxWidth: .infinity, maxHeight: .infinity)
                .navigationTitle("QR-пропуск").navigationBarTitleDisplayMode(.inline)
                .onAppear { previousBrightness = UIScreen.main.brightness; UIScreen.main.brightness = 1 }
                .onDisappear { if let previousBrightness { UIScreen.main.brightness = previousBrightness } }
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Готово") { dismiss() } } }
        }
    }
}


final class PassLocator: NSObject, ObservableObject, CLLocationManagerDelegate {
    @Published private(set) var location: CLLocation?
    @Published private(set) var status = ""
    @Published private(set) var busy = false
    private let manager = CLLocationManager()
    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyNearestTenMeters
    }
    func request() {
        location = nil
        busy = true
        status = "Определяю место…"
        switch manager.authorizationStatus {
        case .notDetermined: manager.requestWhenInUseAuthorization()
        case .authorizedWhenInUse, .authorizedAlways: manager.requestLocation()
        default: busy = false; status = "Разрешите геолокацию в настройках iPhone."
        }
    }
    func refreshIfAuthorized() {
        if [.authorizedAlways, .authorizedWhenInUse].contains(manager.authorizationStatus) { request() }
    }
    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        guard busy else { return }
        switch manager.authorizationStatus {
        case .authorizedWhenInUse, .authorizedAlways: manager.requestLocation()
        case .denied, .restricted: busy = false; status = "Нет доступа к геолокации."
        default: break
        }
    }
    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        busy = false
        guard let place = locations.last, place.horizontalAccuracy >= 0, place.horizontalAccuracy <= 150,
              abs(place.timestamp.timeIntervalSinceNow) < 60 else {
            status = "Место определено неточно. Попробуйте снова."; return
        }
        location = place
        status = "Место определено."
    }
    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        busy = false; status = "Не удалось определить место. Попробуйте снова."
    }
}
