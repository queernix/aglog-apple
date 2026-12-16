import Foundation

#if os(macOS)
import Darwin

/// FR-18: finds a free loopback TCP port for the app's private `aglog serve`
/// child (user-directed 2026-12-10: a DYNAMIC port, so the child never
/// collides with — and never reconfigures — the user's configured Base URL).
///
/// Mechanism: bind a socket to 127.0.0.1:0, let the OS assign an ephemeral
/// port, read it back with `getsockname`, then close. The port is returned
/// for the launcher to pass as `aglog serve --port`.
///
/// Close-then-spawn race (documented): the port is free only at the instant
/// the probe socket closes; another process could claim it before the child
/// binds. The launcher tolerates that by treating an early child exit or a
/// readiness timeout as a failed attempt and retrying with a FRESH port
/// (`maxStartAttempts`), so a lost race costs one attempt, not the feature.
enum PortProbe {
    enum ProbeError: Error, Equatable {
        case socket(Int32)
        case bind(Int32)
        case getsockname(Int32)
    }

    static func freeLoopbackPort() throws -> Int {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw ProbeError.socket(errno) }
        defer { close(fd) }

        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = 0 // OS-assigned ephemeral port
        address.sin_addr.s_addr = inet_addr("127.0.0.1")

        let bindResult = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { rebound in
                Darwin.bind(fd, rebound, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindResult == 0 else { throw ProbeError.bind(errno) }

        var bound = sockaddr_in()
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let nameResult = withUnsafeMutablePointer(to: &bound) {
            pointer -> Int32 in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { rebound in
                getsockname(fd, rebound, &length)
            }
        }
        guard nameResult == 0 else { throw ProbeError.getsockname(errno) }
        return Int(UInt16(bigEndian: bound.sin_port))
    }
}
#else
/// Non-macOS universal-target stub: the private-server launcher is macOS-only.
enum PortProbe {
    struct UnsupportedPlatformError: Error {}
    static func freeLoopbackPort() throws -> Int { throw UnsupportedPlatformError() }
}
#endif