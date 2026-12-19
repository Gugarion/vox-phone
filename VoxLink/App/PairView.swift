import AVFoundation
import SwiftUI
import VisionKit

/// Pairing: scan the QR code from `vox-key.ps1 -Name phone-app -Scope device -Qr` on the PC, or paste its link.
/// Scanning here keeps the key out of Safari's history.
struct PairView: View {
    @EnvironmentObject private var store: WaitingStore
    @Environment(\.dismiss) private var dismiss
    @State private var link = ""
    @State private var message: String?
    @State private var checking = false
    @State private var scanning = false
    @AppStorage(WaitingView.sendSpokenNowKey) private var sendSpokenNow = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text("On the PC run vox-key.ps1 -Name phone-app -Scope device -Qr, then scan the code it shows.")
                        .font(.callout)
                    if DataScannerViewController.isSupported {
                        Button {
                            // isAvailable is false when the camera isn't allowed: say so instead of a black sheet.
                            Task {
                                if await AVCaptureDevice.requestAccess(for: .video), DataScannerViewController.isAvailable {
                                    scanning = true
                                } else {
                                    message = "Allow the camera for Vox Link in Settings, or paste the link."
                                }
                            }
                        } label: { Label("Scan the QR code", systemImage: "qrcode.viewfinder") }
                    }
                }
                Section("Or paste the link") {
                    TextField("https://…#k=…", text: $link, axis: .vertical)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Button("Use this link") { Task { await use(link) } }
                        .disabled(link.isEmpty || checking)
                }
                if checking { Section { ProgressView("Checking with the PC…") } }
                if let message { Section { Text(message).foregroundStyle(.red) } }
                Section("Spoken answers") {
                    Picker("When you let go of the microphone", selection: $sendSpokenNow) {
                        Text("Show the text, I tap Send").tag(false)
                        Text("Send it straight away").tag(true)
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                }
                if let p = store.pairing {
                    Section("Paired now") {
                        Text(p.base.host ?? p.base.absoluteString)
                        Text("Device name: \(p.device)").foregroundStyle(.secondary)
                        Button("Forget this PC", role: .destructive) { store.unpair() }
                    }
                }
            }
            .navigationTitle("Settings")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } } }
            .sheet(isPresented: $scanning) {
                QRScanner { code in
                    scanning = false
                    Task { await use(code) }
                }
                .ignoresSafeArea()
            }
        }
    }

    private func use(_ text: String) async {
        message = nil
        switch Pairing.parse(text) {
        case .failure(let e):
            message = e.localizedDescription
        case .success(let p):
            checking = true
            let problem = await WaitingStore.check(p)
            checking = false
            if let problem {
                message = problem
            } else if store.pair(p) {
                link = ""
                await store.refresh()
                dismiss()
            } else {
                message = "Couldn't save the key in the Keychain."
            }
        }
    }
}

/// The camera, looking for one QR code; hands back its text once.
private struct QRScanner: UIViewControllerRepresentable {
    let found: (String) -> Void

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let vc = DataScannerViewController(recognizedDataTypes: [.barcode(symbologies: [.qr])],
                                           qualityLevel: .balanced, isHighlightingEnabled: true)
        vc.delegate = context.coordinator
        // Started once the view is on screen; it throws before that.
        DispatchQueue.main.async { try? vc.startScanning() }
        return vc
    }

    func updateUIViewController(_ vc: DataScannerViewController, context: Context) {}

    static func dismantleUIViewController(_ vc: DataScannerViewController, coordinator: Coordinator) {
        vc.stopScanning()
    }

    func makeCoordinator() -> Coordinator { Coordinator(found: found) }

    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        private let found: (String) -> Void
        private var done = false

        init(found: @escaping (String) -> Void) { self.found = found }

        func dataScanner(_ scanner: DataScannerViewController, didAdd items: [RecognizedItem],
                         allItems: [RecognizedItem]) {
            guard !done else { return }
            for item in items {
                if case .barcode(let code) = item, let text = code.payloadStringValue {
                    done = true
                    scanner.stopScanning()
                    found(text)
                    return
                }
            }
        }
    }
}
