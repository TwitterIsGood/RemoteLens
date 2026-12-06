import SwiftUI

struct HighPerformanceProxyHelpView: View {
    let onRetry: () -> Void
    let onClose: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text(
                        "A VPN or proxy is taking over the network. High performance picture and sound need a separate UDP media stream, which the VPN is blocking, so the session fell back to standard pictures."
                    )
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                    step(1, "Turn off the VPN or proxy on this device, then retry.")
                    step(
                        2,
                        "If the VPN must stay on, add this computer to a DIRECT rule in the proxy app and allow it to use UDP.")
                    step(
                        3,
                        "Clash-style clients also need this computer in fake-ip-filter so its real address is used.")
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(20)
            }
            Divider()
            footer
        }
        .frame(minWidth: 320, idealWidth: 460, minHeight: 340)
    }

    private var header: some View {
        HStack(spacing: 12) {
            Image(systemName: "network.slash")
                .font(.title2)
                .foregroundStyle(.orange)
            Text("Fix High Performance")
                .font(.headline)
            Spacer(minLength: 0)
            Button(action: onClose) {
                Image(systemName: "xmark.circle.fill")
                    .font(.title2)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("Close"))
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
    }

    private var footer: some View {
        HStack(spacing: 12) {
            Button("Close", action: onClose)
            Spacer(minLength: 0)
            Button("Retry High Performance", action: onRetry)
                .buttonStyle(.borderedProminent)
        }
        .padding(16)
    }

    private func step(_ number: Int, _ text: LocalizedStringKey) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text(verbatim: "\(number)")
                .font(.caption.weight(.bold))
                .foregroundStyle(.white)
                .frame(width: 22, height: 22)
                .background(Circle().fill(Color.accentColor))
            Text(text)
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
