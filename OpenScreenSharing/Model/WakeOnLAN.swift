import Foundation
import Network

nonisolated enum WakeOnLAN {
    static func parseMAC(_ text: String) -> [UInt8]? {
        guard text.allSatisfy({ $0.isHexDigit || ":-. \t".contains($0) }) else { return nil }
        let hex = text.filter(\.isHexDigit)
        guard hex.count == 12 else { return nil }
        var bytes: [UInt8] = []
        var index = hex.startIndex
        while index < hex.endIndex {
            let end = hex.index(index, offsetBy: 2)
            guard let byte = UInt8(hex[index..<end], radix: 16) else { return nil }
            bytes.append(byte)
            index = end
        }
        return bytes
    }

    static func send(mac: [UInt8], host: String) {
        guard mac.count == 6 else { return }
        var payload = [UInt8](repeating: 0xFF, count: 6)
        for _ in 0..<16 { payload += mac }
        for address in destinations(host: host) {
            send(payload, to: address, port: 9)
        }
    }

    private static func destinations(host: String) -> [String] {
        var addresses = ["255.255.255.255"]
        let octets = host.split(separator: ".")
        if octets.count == 4, octets.allSatisfy({ UInt8(String($0)) != nil }) {
            addresses.append("\(octets[0]).\(octets[1]).\(octets[2]).255")
        }
        return addresses
    }

    private static func send(_ packet: [UInt8], to address: String, port: UInt16) {
        let descriptor = socket(AF_INET, SOCK_DGRAM, 0)
        guard descriptor >= 0 else { return }
        defer { close(descriptor) }
        var enabled: Int32 = 1
        setsockopt(descriptor, SOL_SOCKET, SO_BROADCAST, &enabled, socklen_t(MemoryLayout<Int32>.size))
        var target = sockaddr_in()
        target.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        target.sin_family = sa_family_t(AF_INET)
        target.sin_port = port.bigEndian
        guard inet_pton(AF_INET, address, &target.sin_addr) == 1 else { return }
        packet.withUnsafeBytes { buffer in
            withUnsafePointer(to: &target) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddr in
                    _ = sendto(descriptor, buffer.baseAddress, packet.count, 0, sockaddr, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
        }
    }

    static func waitUntilReachable(host: String, port: UInt16, timeout: TimeInterval = 20) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if Task.isCancelled { return false }
            if await isReachable(host: host, port: port) { return true }
            try? await Task.sleep(nanoseconds: 1_000_000_000)
        }
        return false
    }

    private static func isReachable(host: String, port: UInt16) async -> Bool {
        guard let endpointPort = NWEndpoint.Port(rawValue: port) else { return false }
        let connection = NWConnection(host: NWEndpoint.Host(host), port: endpointPort, using: .tcp)
        let once = ResumeOnce()
        return await withCheckedContinuation { continuation in
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready: once.perform { connection.cancel(); continuation.resume(returning: true) }
                case .failed, .cancelled: once.perform { connection.cancel(); continuation.resume(returning: false) }
                default: break
                }
            }
            connection.start(queue: .global(qos: .utility))
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 2) {
                once.perform { connection.cancel(); continuation.resume(returning: false) }
            }
        }
    }

    private final class ResumeOnce: @unchecked Sendable {
        private let lock = NSLock()
        private var finished = false

        func perform(_ body: () -> Void) {
            lock.lock()
            let shouldRun = !finished
            finished = true
            lock.unlock()
            if shouldRun { body() }
        }
    }
}
