import Foundation
import Network
import Darwin

public struct DiscoveredCore: Equatable, Sendable {
    public let host: String
    public let port: Int
    public let displayName: String
    public let coreId: String       // SOOD `unique_id`

    public init(host: String, port: Int, displayName: String, coreId: String) {
        self.host = host; self.port = port
        self.displayName = displayName; self.coreId = coreId
    }

    /// Parses `"host:port"`. Returns nil for empty input or missing/non-numeric port.
    public init?(hostPort raw: String, displayName: String = "Configured", coreId: String = "configured") {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let parts = trimmed.split(separator: ":", maxSplits: 1)
        guard parts.count == 2, let port = Int(parts[1]) else { return nil }
        self.init(host: String(parts[0]), port: port, displayName: displayName, coreId: coreId)
    }
}

public struct SOODResponse: Equatable, Sendable {
    public let uniqueId: String
    public let displayName: String
    public let tcpPort: Int
    public let httpPort: Int
    public let displayVersion: String

    public enum DecodeError: Error, Equatable { case truncated, missingMagic }

    public static func decode(_ data: Data) throws -> SOODResponse {
        // Header: "SOOD" + 0x02 + 0x52 (response opcode)
        guard data.count >= 6 else { throw DecodeError.truncated }
        let magic = String(data: data[data.startIndex..<data.startIndex.advanced(by: 4)], encoding: .utf8)
        guard magic == "SOOD" else { throw DecodeError.missingMagic }
        // Skip the two opcode bytes; we only handle response (0x02 0x52) here

        var fields: [String: String] = [:]
        var cursor = data.startIndex.advanced(by: 6)
        while cursor < data.endIndex {
            guard cursor < data.endIndex else { break }
            let kLen = Int(data[cursor]); cursor = data.index(after: cursor)
            guard data.distance(from: cursor, to: data.endIndex) >= kLen else { throw DecodeError.truncated }
            let key = String(data: data[cursor..<data.index(cursor, offsetBy: kLen)], encoding: .utf8) ?? ""
            cursor = data.index(cursor, offsetBy: kLen)
            guard data.distance(from: cursor, to: data.endIndex) >= 2 else { throw DecodeError.truncated }
            let vLen = (Int(data[cursor]) << 8) | Int(data[data.index(after: cursor)])
            cursor = data.index(cursor, offsetBy: 2)
            guard data.distance(from: cursor, to: data.endIndex) >= vLen else { throw DecodeError.truncated }
            let value = String(data: data[cursor..<data.index(cursor, offsetBy: vLen)], encoding: .utf8) ?? ""
            cursor = data.index(cursor, offsetBy: vLen)
            fields[key] = value
        }

        return SOODResponse(
            uniqueId: fields["unique_id"] ?? "",
            displayName: fields["display_name"] ?? "",
            tcpPort: Int(fields["tcp_port"] ?? "0") ?? 0,
            httpPort: Int(fields["http_port"] ?? "0") ?? 0,
            displayVersion: fields["display_version"] ?? ""
        )
    }
}

public enum SOOD {
    /// Broadcasts a SOOD QUERY to UDP 9003 and collects responses for `timeout` seconds.
    ///
    /// Implementation: POSIX socket (BSD `recvfrom`) instead of `NWConnection`,
    /// because `NWConnection` doesn't expose the per-packet source endpoint
    /// for a broadcast send/receive — the only "remote" it knows about is
    /// the broadcast address itself, so every discovered core would inherit
    /// `255.255.255.255` as its host. `recvfrom` returns the actual sender's
    /// `sockaddr_in`, which is exactly what we need.
    ///
    /// See `rust-roon-api/src/sood.rs` for the reference QUERY packet format.
    public static func discover(timeout: TimeInterval = 3) async -> [DiscoveredCore] {
        // QUERY packet: "SOOD" + 0x02 + 0x51
        var queryBytes = Data("SOOD".utf8)
        queryBytes.append(contentsOf: [0x02, 0x51])

        return await Task.detached(priority: .userInitiated) {
            broadcastDiscover(queryBytes: queryBytes, timeout: timeout)
        }.value
    }

    /// Synchronous body of `discover`. Runs on a detached task so the blocking
    /// `recvfrom` loop doesn't tie up a structured-concurrency executor thread.
    private static func broadcastDiscover(queryBytes: Data, timeout: TimeInterval) -> [DiscoveredCore] {
        // 1. Open the UDP socket.
        let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { return [] }
        defer { close(fd) }

        // 2. Enable broadcast + address reuse.
        var yes: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_BROADCAST, &yes, socklen_t(MemoryLayout<Int32>.size))
        _ = setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))

        // 3. Bind to 0.0.0.0:0 (kernel picks ephemeral port) so we have a
        //    socket address responses can target.
        var bindAddr = sockaddr_in()
        bindAddr.sin_family = sa_family_t(AF_INET)
        bindAddr.sin_addr.s_addr = INADDR_ANY.bigEndian
        bindAddr.sin_port = 0
        let bindResult = withUnsafePointer(to: &bindAddr) { ptr -> Int32 in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                bind(fd, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindResult == 0 else { return [] }

        // 4. Send the broadcast QUERY to 255.255.255.255:9003.
        var dest = sockaddr_in()
        dest.sin_family = sa_family_t(AF_INET)
        dest.sin_port = UInt16(9003).bigEndian
        dest.sin_addr.s_addr = UInt32(0xFFFF_FFFF)  // 255.255.255.255 in network byte order
        let sent = queryBytes.withUnsafeBytes { (buf: UnsafeRawBufferPointer) -> ssize_t in
            withUnsafePointer(to: &dest) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                    sendto(fd, buf.baseAddress, buf.count, 0, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
        }
        guard sent == queryBytes.count else { return [] }

        // 5. Receive responses until the deadline.
        let deadline = Date().addingTimeInterval(timeout)
        var collected: [String: DiscoveredCore] = [:]
        var rcvBuf = [UInt8](repeating: 0, count: 2048)
        var srcAddr = sockaddr_in()
        var srcLen = socklen_t(MemoryLayout<sockaddr_in>.size)

        while Date() < deadline {
            // Set a per-recv timeout so we can re-check the deadline
            // periodically without blocking forever on a quiet network.
            let remaining = max(0, deadline.timeIntervalSinceNow)
            var tv = timeval(
                tv_sec: time_t(remaining),
                tv_usec: __darwin_suseconds_t((remaining - floor(remaining)) * 1_000_000)
            )
            _ = setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

            let n = rcvBuf.withUnsafeMutableBufferPointer { (buf: inout UnsafeMutableBufferPointer<UInt8>) -> ssize_t in
                withUnsafeMutablePointer(to: &srcAddr) { ptr in
                    ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                        recvfrom(fd, buf.baseAddress, buf.count, 0, sa, &srcLen)
                    }
                }
            }
            guard n > 0 else { continue }  // timeout / error: re-evaluate deadline

            let payload = Data(bytes: rcvBuf, count: n)
            guard let sood = try? SOODResponse.decode(payload) else { continue }
            let hostString = ipv4String(srcAddr.sin_addr)
            let core = DiscoveredCore(
                host: hostString,
                port: sood.tcpPort,
                displayName: sood.displayName,
                coreId: sood.uniqueId
            )
            collected[sood.uniqueId] = core
        }

        return Array(collected.values)
    }

    /// Format an `in_addr` as dotted-decimal "a.b.c.d" without going through
    /// `inet_ntoa` (which uses a static buffer that's not reentrant-safe).
    private static func ipv4String(_ addr: in_addr) -> String {
        let raw = addr.s_addr
        // s_addr is in network byte order; bytes are already in big-endian
        // sequence on little-endian hosts, so just split into the four octets.
        let bytes = withUnsafeBytes(of: raw) { Array($0) }
        return "\(bytes[0]).\(bytes[1]).\(bytes[2]).\(bytes[3])"
    }
}

