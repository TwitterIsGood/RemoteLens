#if os(iOS)
import Foundation
import GRDB
import UIKit

enum DiagnosticsExport {
    @MainActor
    static func share(controller: SessionController) {
        let report = report(for: controller)
        let log = logURL
        Task {
            let archive = try? await Task.detached(priority: .userInitiated) {
                try DiagnosticsArchive.write(report: report, logURL: log)
            }.value
            guard let archive else { return }
            present(archive)
        }
    }

    private static var logURL: URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("media-debug.log")
    }

    @MainActor
    private static func report(for controller: SessionController) -> String {
        var lines: [String] = []
        let info = Bundle.main.infoDictionary
        let device = UIDevice.current
        lines.append("RemoteLens Diagnostics")
        lines.append("Generated: \(ISO8601DateFormatter().string(from: Date()))")
        lines.append("App: \(info?["CFBundleShortVersionString"] ?? "?") (\(info?["CFBundleVersion"] ?? "?"))")
        lines.append("Device: \(device.model) / \(device.systemName) \(device.systemVersion)")
        lines.append("")

        let route = controller.route
        lines.append("Session:")
        lines.append("  name: \(route.name)")
        lines.append("  address: \(route.host):\(route.port)")
        lines.append("  protocol: \(String(describing: route.remoteProtocol))")
        lines.append("  route.usesHighPerformance: \(route.usesHighPerformance)")
        lines.append("  phase: \(String(describing: controller.phase))")
        lines.append("  usesHighPerformance: \(controller.usesHighPerformance)")
        lines.append("  highPerformanceBusy: \(controller.highPerformanceBusy)")
        lines.append("  highPerformanceDropped: \(controller.highPerformanceDropped)")
        lines.append("  highPerformanceBlockedByProxy: \(controller.highPerformanceBlockedByProxy)")
        lines.append("  fakeIPProxy: \(FakeIPProxy.isActive())")
        lines.append("  isVideo: \(controller.isVideo)")
        lines.append("  receivesAudio: \(controller.receivesAudio)")
        lines.append("  picture: \(Int(controller.imageSize.width))x\(Int(controller.imageSize.height))")
        lines.append("  capabilities: \(capabilityNames(controller.capabilities).joined(separator: ","))")
        lines.append("")

        lines.append("Database:")
        lines.append("  visible: \(ComputerStore.shared.computers.count)")
        lines.append("  stored: \(storedComputerCount())")
        lines.append("")
        lines.append("Saved computers:")
        for computer in ComputerStore.shared.computers {
            lines.append(
                "  \(computer.name)  \(computer.host):\(computer.port)  \(String(describing: computer.remoteProtocol))"
                    + "  hp=\(computer.usesHighPerformance ? 1 : 0)  user=\(computer.username)")
        }
        lines.append("")
        return lines.joined(separator: "\n")
    }

    private static func storedComputerCount() -> Int {
        (try? AppDatabase.shared.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM computers") ?? 0 }) ?? -1
    }

    private static func capabilityNames(_ capabilities: SessionCapabilities) -> [String] {
        let named: [(SessionCapabilities, String)] = [
            (.control, "control"), (.highPerformance, "highPerformance"), (.clipboard, "clipboard"),
            (.displaySelection, "displaySelection"), (.virtualDisplay, "virtualDisplay"),
            (.fileTransfer, "fileTransfer"), (.keyboardSource, "keyboardSource"), (.gestures, "gestures"),
            (.assistCursor, "assistCursor"), (.missionControl, "missionControl"), (.appWindows, "appWindows"),
            (.showDesktop, "showDesktop"), (.launchpad, "launchpad"), (.keyCodes, "keyCodes"),
            (.dragToRemote, "dragToRemote"), (.dragFromRemote, "dragFromRemote"), (.quality, "quality"),
            (.observe, "observe"), (.audio, "audio"), (.clipboardRequest, "clipboardRequest"),
            (.unicodeText, "unicodeText"), (.touch, "touch"),
        ]
        return named.filter { capabilities.contains($0.0) }.map(\.1)
    }

    @MainActor
    private static func present(_ archive: URL) {
        guard let scene = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .first(where: { $0.activationState == .foregroundActive }),
            var top = scene.keyWindow?.rootViewController
        else {
            try? FileManager.default.removeItem(at: archive.deletingLastPathComponent())
            return
        }
        while let presented = top.presentedViewController {
            top = presented
        }
        let activity = UIActivityViewController(activityItems: [archive], applicationActivities: nil)
        activity.completionWithItemsHandler = { _, _, _, _ in
            try? FileManager.default.removeItem(at: archive.deletingLastPathComponent())
        }
        if let popover = activity.popoverPresentationController {
            popover.sourceView = top.view
            popover.sourceRect = CGRect(x: top.view.bounds.midX, y: top.view.bounds.midY, width: 0, height: 0)
            popover.permittedArrowDirections = []
        }
        top.present(activity, animated: true)
    }
}

nonisolated enum DiagnosticsArchive {
    static func write(report: String, logURL: URL?) throws -> URL {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("RemoteLens-\(formatter.string(from: Date()))", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        var entries: [(String, Data)] = [("diagnostics.txt", Data(report.utf8))]
        if let logURL, let log = try? Data(contentsOf: logURL) {
            entries.append(("media-debug.log", log))
        }
        let archive = folder.appendingPathExtension("zip")
        try ZipWriter.write(entries, to: archive)
        return archive
    }
}

nonisolated enum ZipWriter {
    private struct Record {
        let name: Data
        let data: Data
        let crc: UInt32
        let offset: UInt32
    }

    static func write(_ files: [(String, Data)], to url: URL) throws {
        var out = Data()
        var central = Data()
        var records: [Record] = []

        for (name, data) in files {
            let nameData = Data(name.utf8)
            let crc = crc32(data)
            let record = Record(name: nameData, data: data, crc: crc, offset: UInt32(out.count))
            records.append(record)

            out.appendLE(UInt32(0x04034b50))
            out.appendLE(UInt16(20))
            out.appendLE(UInt16(0x0800))
            out.appendLE(UInt16(0))
            out.appendLE(UInt16(0))
            out.appendLE(UInt16(0))
            out.appendLE(crc)
            out.appendLE(UInt32(data.count))
            out.appendLE(UInt32(data.count))
            out.appendLE(UInt16(nameData.count))
            out.appendLE(UInt16(0))
            out.append(nameData)
            out.append(data)
        }

        for record in records {
            central.appendLE(UInt32(0x02014b50))
            central.appendLE(UInt16(20))
            central.appendLE(UInt16(20))
            central.appendLE(UInt16(0x0800))
            central.appendLE(UInt16(0))
            central.appendLE(UInt16(0))
            central.appendLE(UInt16(0))
            central.appendLE(record.crc)
            central.appendLE(UInt32(record.data.count))
            central.appendLE(UInt32(record.data.count))
            central.appendLE(UInt16(record.name.count))
            central.appendLE(UInt16(0))
            central.appendLE(UInt16(0))
            central.appendLE(UInt16(0))
            central.appendLE(UInt16(0))
            central.appendLE(UInt32(0))
            central.appendLE(record.offset)
            central.append(record.name)
        }

        let directoryOffset = UInt32(out.count)
        out.append(central)
        out.appendLE(UInt32(0x06054b50))
        out.appendLE(UInt16(0))
        out.appendLE(UInt16(0))
        out.appendLE(UInt16(records.count))
        out.appendLE(UInt16(records.count))
        out.appendLE(UInt32(central.count))
        out.appendLE(directoryOffset)
        out.appendLE(UInt16(0))
        try out.write(to: url, options: .atomic)
    }

    private static let table: [UInt32] = (0 ..< 256).map { value in
        var check = UInt32(value)
        for _ in 0 ..< 8 {
            check = (check & 1) != 0 ? 0xEDB88320 ^ (check >> 1) : check >> 1
        }
        return check
    }

    private static func crc32(_ data: Data) -> UInt32 {
        var check: UInt32 = 0xFFFFFFFF
        for byte in data {
            check = table[Int((check ^ UInt32(byte)) & 0xFF)] ^ (check >> 8)
        }
        return check ^ 0xFFFFFFFF
    }
}

private extension Data {
    nonisolated mutating func appendLE<T: FixedWidthInteger>(_ value: T) {
        var little = value.littleEndian
        Swift.withUnsafeBytes(of: &little) { append(contentsOf: $0) }
    }
}
#endif
