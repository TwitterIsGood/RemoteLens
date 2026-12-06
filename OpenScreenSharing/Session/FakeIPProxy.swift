import Darwin
import Foundation

/// Detects a system-wide proxy or VPN that answers DNS with a fake address.
///
/// Clash-style TUN clients take fake addresses from the RFC 2544 benchmark range
/// (198.18.0.0/15) and route the connection through their own stack. TCP still
/// works that way, but the UDP legs of High Performance cannot be delivered and
/// the session silently falls back to standard pictures without sound.
enum FakeIPProxy {
    static func isActive() -> Bool {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0 else { return false }
        defer { freeifaddrs(head) }
        var current = head
        while let entry = current {
            if let address = entry.pointee.ifa_addr, address.pointee.sa_family == UInt8(AF_INET) {
                let socket = UnsafeRawPointer(address)
                    .assumingMemoryBound(to: sockaddr_in.self)
                    .pointee
                let value = UInt32(bigEndian: socket.sin_addr.s_addr)
                if value & 0xFFFE_0000 == 0xC612_0000 {
                    return true
                }
            }
            current = entry.pointee.ifa_next
        }
        return false
    }
}
