import Foundation
import os

private var log: Logger { RoonKitLog.logger("persistence") }

public actor FileTokenPersistence: PairingPersistence {
    public nonisolated let path: URL

    /// Stores the paired Core id in a single file at `path`. A missing parent
    /// directory is created 0700; the file is always written 0600. Use one
    /// file per extension id — Roon kicks duplicate extensionId registrations.
    public init(path: URL) {
        let dir = path.deletingLastPathComponent()
        do {
            // Only a missing directory is created (0700); existing ones are left alone.
            if !FileManager.default.fileExists(atPath: dir.path) {
                try FileManager.default.createDirectory(
                    at: dir, withIntermediateDirectories: true,
                    attributes: [.posixPermissions: 0o700])
            }
        } catch {
            log.error("createDirectory failed for \(dir.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
        self.path = path
    }

    public func loadCoreId() async -> String? {
        let data: Data
        do {
            data = try Data(contentsOf: path)
        } catch let err as CocoaError where err.code == .fileReadNoSuchFile {
            // No prior pairing — caller treats nil as "needs pairing".
            return nil
        } catch let err as NSError where err.domain == NSCocoaErrorDomain && err.code == NSFileReadNoSuchFileError {
            return nil
        } catch {
            log.error("loadCoreId read failed at \(self.path.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
            return nil
        }
        guard let s = String(data: data, encoding: .utf8) else { return nil }
        let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    public func storeCoreId(_ id: String) async {
        do {
            try Self.writeAtomically0600(Data(id.utf8), to: path)
        } catch {
            log.error("storeCoreId write failed at \(self.path.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
    }

    public func clear() async {
        do {
            try FileManager.default.removeItem(at: path)
        } catch let err as CocoaError where err.code == .fileNoSuchFile {
            // Already gone — desired end state.
        } catch let err as NSError where err.domain == NSCocoaErrorDomain && err.code == NSFileNoSuchFileError {
            // Already gone — desired end state.
        } catch {
            log.error("clear remove failed at \(self.path.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Writes `data` to a sibling temp file created `O_EXCL` with mode 0600
    /// (so it is never readable by others, even briefly), then renames it
    /// over `url`. An existing file of any mode ends up 0600.
    private static func writeAtomically0600(_ data: Data, to url: URL) throws {
        let dir = url.deletingLastPathComponent()
        let tmp = dir.appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString).tmp")
        let fd = open(tmp.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        do {
            // Explicit fchmod: immune to the process umask.
            guard fchmod(fd, 0o600) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            try data.withUnsafeBytes { buf in
                var off = 0
                while off < buf.count {
                    let n = write(fd, buf.baseAddress! + off, buf.count - off)
                    if n < 0 {
                        if errno == EINTR { continue }
                        throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                    }
                    off += n
                }
            }
            guard fsync(fd) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            guard rename(tmp.path, url.path) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            close(fd)
        } catch {
            close(fd)
            unlink(tmp.path)
            throw error
        }
    }
}
