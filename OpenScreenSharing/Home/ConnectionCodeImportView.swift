import SwiftUI
#if os(iOS)
import Vision
import VisionKit
#endif

struct ConnectionCodeImportView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var isScanning = false
    @State private var alert: AlertState?

    private var trimmedText: String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        NavigationStackCompat {
            Form {
                #if os(iOS)
                if #available(iOS 16.0, *) {
                    Section {
                        Button {
                            isScanning = true
                        } label: {
                            Label("Scan with Camera", systemImage: "qrcode.viewfinder")
                        }
                    } header: {
                        Text("Camera")
                    } footer: {
                        Text("Point the camera at a connection QR code.")
                    }
                }
                #endif
                Section {
                    TextField("Connection Link", text: $text, prompt: Text(verbatim: "vnc://user@host:5900"))
                        .autocorrectionDisabled()
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        .keyboardType(.URL)
                        #endif
                        .submitLabel(.done)
                        .onSubmit { importCode(trimmedText) }
                    Button("Import") {
                        importCode(trimmedText)
                    }
                    .disabled(trimmedText.isEmpty)
                } header: {
                    Text("Paste a Link")
                } footer: {
                    Text("You can also paste a vnc:// or rdp:// link.")
                }
            }
            .navigationTitle("Import Connection")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #else
            .formStyle(.grouped)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", role: .cancel) { dismiss() }
                }
            }
            .alert($alert)
        }
        .phonePresentationDetents([.medium, .large])
        #if os(iOS)
        .fullScreenCover(isPresented: $isScanning) {
            if #available(iOS 16.0, *) {
                ConnectionScannerView { code in
                    isScanning = false
                    importCode(code)
                }
            }
        }
        #endif
    }

    private func importCode(_ string: String) {
        guard let code = ConnectionCode(string: string), let connection = code.importedConnection else {
            alert = AlertState(
                String(localized: "Couldn’t Import Connection"),
                errorMessage: String(localized: "“\(string)” isn’t a valid connection code."))
            return
        }
        do {
            let (_, created) = try ComputerStore.shared.importConnection(connection)
            let name = connection.name.isEmpty ? connection.address.description : connection.name
            let title = created ? String(localized: "Added “\(name)”") : String(localized: "Updated “\(name)”")
            alert = AlertState(
                title: title, message: "",
                actions: [AlertState.Action(label: String(localized: "OK"), role: .cancel, isDefault: true) { dismiss() }])
        } catch {
            alert = AlertState(String(localized: "Couldn’t Import Connection"), error: error)
        }
    }
}

#if os(iOS)
@available(iOS 16.0, *)
private struct ConnectionScannerView: View {
    let onCode: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var cameraUnavailable = false

    var body: some View {
        ZStack {
            ConnectionCodeScanner(
                onCode: onCode,
                onFailure: {
                    cameraUnavailable = true
                }
            )
            .ignoresSafeArea()
            VStack {
                HStack {
                    Text("Place the QR code inside the frame.")
                        .font(.callout)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(.ultraThinMaterial, in: Capsule())
                    Spacer()
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.title2)
                            .symbolRenderingMode(.hierarchical)
                            .foregroundStyle(.white)
                    }
                }
                .padding()
                Spacer()
            }
        }
        .alert("Camera Unavailable", isPresented: $cameraUnavailable) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Allow camera access in Settings to scan QR codes.")
        }
    }
}

@available(iOS 16.0, *)
private struct ConnectionCodeScanner: UIViewControllerRepresentable {
    let onCode: (String) -> Void
    let onFailure: () -> Void

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let scanner = DataScannerViewController(
            recognizedDataTypes: [.barcode(symbologies: [.qr])], qualityLevel: .balanced,
            isHighlightingEnabled: true)
        scanner.delegate = context.coordinator
        return scanner
    }

    func updateUIViewController(_ scanner: DataScannerViewController, context: Context) {
        if !scanner.isScanning, !context.coordinator.reportedFailure {
            do {
                try scanner.startScanning()
            } catch {
                context.coordinator.reportFailure()
            }
        }
    }

    static func dismantleUIViewController(_ scanner: DataScannerViewController, coordinator: Coordinator) {
        scanner.stopScanning()
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(onCode: onCode, onFailure: onFailure)
    }

    @MainActor
    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        private let onCode: (String) -> Void
        private let onFailure: () -> Void
        private var handled = false
        private(set) var reportedFailure = false

        init(onCode: @escaping (String) -> Void, onFailure: @escaping () -> Void) {
            self.onCode = onCode
            self.onFailure = onFailure
        }

        func reportFailure() {
            guard !reportedFailure else { return }
            reportedFailure = true
            onFailure()
        }

        func dataScanner(
            _ dataScanner: DataScannerViewController, didAdd addedItems: [RecognizedItem], allItems: [RecognizedItem]
        ) {
            guard !handled else { return }
            for item in addedItems {
                if case .barcode(let barcode) = item, let value = barcode.payloadStringValue {
                    handled = true
                    dataScanner.stopScanning()
                    onCode(value)
                    return
                }
            }
        }
    }
}
#endif
