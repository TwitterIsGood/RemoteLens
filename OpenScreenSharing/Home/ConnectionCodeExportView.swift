import CoreImage
import SwiftUI
#if os(macOS)
import AppKit
#elseif os(iOS)
import UIKit
#endif

struct ConnectionCodeExportView: View {
    let computers: [Computer]
    let initialID: Computer.ID?

    @Environment(\.dismiss) private var dismiss
    @State private var selection: Computer.ID?
    @State private var includesPassword = true
    @State private var copied = false

    init(computers: [Computer], initialID: Computer.ID? = nil) {
        self.computers = computers
        self.initialID = initialID
        _selection = State(initialValue: initialID ?? computers.first?.id)
    }

    private var selectedComputer: Computer? {
        computers.first { $0.id == selection }
    }

    private var payload: String? {
        selectedComputer.flatMap { ConnectionCode(computer: $0, includePassword: includesPassword).encodedString }
    }

    var body: some View {
        NavigationStackCompat {
            List {
                Section {
                    ForEach(computers) { computer in
                        Button {
                            selection = computer.id
                            copied = false
                        } label: {
                            HStack(spacing: 12) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(computer.displayName)
                                        .foregroundStyle(.primary)
                                    Text(computer.addressDescription)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                if computer.id == selection {
                                    Image(systemName: "checkmark")
                                        .foregroundStyle(.tint)
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                } header: {
                    Text("Select Connection")
                }

                if let computer = selectedComputer {
                    Section {
                        preview
                        Toggle("Include Password", isOn: $includesPassword)
                            .disabled(!computer.authenticates)
                            .onChangeCompat(of: includesPassword) { _ in copied = false }
                    } header: {
                        Text("QR Code")
                    } footer: {
                        if !computer.authenticates {
                            Text("This connection has no saved password.")
                        } else if includesPassword {
                            Text("The password is stored in the QR code. Anyone who scans it can sign in.")
                        }
                    }
                }
            }
            .navigationTitle("Connection QR Code")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #else
            .formStyle(.grouped)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    CloseButton { dismiss() }
                }
            }
        }
        .phonePresentationDetents([.medium, .large])
    }

    @ViewBuilder
    private var preview: some View {
        if let payload, let image = QRCodeImage.image(for: payload) {
            VStack(spacing: 16) {
                image
                    .interpolation(.none)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: 260, maxHeight: 260)
                    .padding(16)
                    .background(.white)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                    #if os(iOS)
                    .accessibilityLabel(Text("QR Code"))
                    #endif
                Button {
                    copy(payload)
                    copied = true
                } label: {
                    Label(copied ? "Copied" : "Copy Link", systemImage: "doc.on.doc")
                }
                .buttonStyle(.borderless)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
        } else {
            Text("Couldn’t Create QR Code")
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
        }
    }

    private func copy(_ string: String) {
        #if os(iOS)
        UIPasteboard.general.string = string
        #else
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(string, forType: .string)
        #endif
    }
}

private enum QRCodeImage {
    static func image(for string: String) -> Image? {
        guard let filter = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        filter.setValue(Data(string.utf8), forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 12, y: 12)),
            let cgImage = CIContext().createCGImage(output, from: output.extent)
        else { return nil }
        return Image(decorative: cgImage, scale: 1)
    }
}
