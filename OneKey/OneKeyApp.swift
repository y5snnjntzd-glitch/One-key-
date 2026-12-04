import SwiftUI
import UIKit
import VisionKit
import Vision
import AVFoundation
import CoreImage
import CoreImage.CIFilterBuiltins
import PhotosUI
import Security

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
    @State private var showAdd = false
    @State private var selected: QRPass?
    @State private var errorMessage: String?
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text("Всё нужное — под рукой.").font(.subheadline).foregroundStyle(.secondary)
                    if passes.isEmpty { ContentUnavailableView("Нет пропусков", systemImage: "qrcode", description: Text("Добавьте собственный QR-код.")) }
                    ForEach(passes) { pass in
                        Button { selected = pass } label: {
                            HStack(spacing: 16) {
                                Image(systemName: pass.kind.icon).font(.title2).frame(width: 50, height: 50).background(.white.opacity(0.18), in: RoundedRectangle(cornerRadius: 14))
                                VStack(alignment: .leading, spacing: 5) {
                                    Text(pass.title).font(.headline)
                                    Text(pass.demo ? "ДЕМО • не билет" : pass.kind.rawValue).font(.caption).opacity(0.85)
                                }
                                Spacer()
                                Image(systemName: "qrcode").font(.title2)
                            }.padding(18).foregroundStyle(.white).background(pass.kind.color.gradient, in: RoundedRectangle(cornerRadius: 22))
                        }.buttonStyle(.plain)
                        .contextMenu { Button("Удалить", role: .destructive) { commit(passes.filter { $0.id != pass.id }) } }
                    }
                    Button { showAdd = true } label: {
                        Label("Добавить QR-пропуск", systemImage: "plus.circle.fill").frame(maxWidth: .infinity).padding(8)
                    }.buttonStyle(.borderedProminent).disabled(!ready)
                    Text(watchSync.status).font(.footnote).foregroundStyle(.secondary)
                    Button { watchSync.publish(passes) } label: { Label("Синхронизировать часы", systemImage: "applewatch") }.disabled(!ready)
                    NavigationLink { BLEView() } label: { Label("Bluetooth", systemImage: "antenna.radiowaves.left.and.right") }
                    NavigationLink { DigitalAccessView() } label: { Label("Цифровой доступ", systemImage: "key.horizontal") }
                    NavigationLink { NFCView() } label: { Label("NFC", systemImage: "wave.3.right.circle") }
                    Text("Версия 0.3 • QR, часы, BLE и тестовый цифровой доступ. Реальные замки пока не подключены.").font(.footnote).foregroundStyle(.secondary)
                }.padding()
            }.navigationTitle("OneKey")
            .sheet(isPresented: $showAdd) { AddPassView { pass in commit(passes + [pass]) } }
            .fullScreenCover(item: $selected) { QRScreen(pass: $0) }
            .task { guard !ready else { return }; do { passes = try Vault.load(); ready = true; watchSync.publish(passes) } catch { errorMessage = "Не удалось открыть хранилище. Перезапустите приложение." } }
            .alert("OneKey", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) { Button("OK") { errorMessage = nil } } message: { Text(errorMessage ?? "") }
        }
    }
    private func commit(_ newPasses: [QRPass]) { do { try Vault.save(newPasses); passes = newPasses; watchSync.publish(newPasses) } catch { errorMessage = "Не удалось сохранить изменения." } }
}

struct AddPassView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var kind = PassKind.access
    @State private var payload = ""
    @State private var scanner = false
    @State private var photo: PhotosPickerItem?
    @State private var message: String?
    let onSave: (QRPass) -> Void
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
                Section { Text("Добавляйте только собственные разрешённые статические QR-пропуска. Динамические билеты могут истекать; приложение не выпускает билеты и не проводит оплату.").font(.footnote).foregroundStyle(.secondary) }
            }
            .navigationTitle("Новый пропуск")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Отмена") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Сохранить") { onSave(QRPass(title: title.trimmingCharacters(in: .whitespacesAndNewlines), kind: kind, payload: payload)); dismiss() }.disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || payload.isEmpty || payload.utf8.count > 2000 || QRRenderer.make(payload) == nil) }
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
        let scaled = raw.transformed(by: CGAffineTransform(scaleX: 12, y: 12))
        guard let cg = context.createCGImage(scaled, from: scaled.extent) else { return nil }
        return UIImage(cgImage: cg)
    }
}
struct QRScreen: View {
    @Environment(\.dismiss) private var dismiss
    let pass: QRPass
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
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Готово") { dismiss() } } }
        }
    }
}
