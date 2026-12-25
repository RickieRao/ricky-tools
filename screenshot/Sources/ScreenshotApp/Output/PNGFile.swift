import Foundation
import Darwin

enum SaveFailure: Error { case changed, unsupported }

/// Record the exact item accepted by the save panel, not just its name.
struct SaveDestination: Sendable, Equatable {
    let url: URL
    fileprivate let original: FileIdentity?

    init(_ url: URL) throws {
        guard url.isFileURL, url.pathExtension.lowercased() == "png" else { throw SaveFailure.unsupported }
        self.url = url
        original = try FileIdentity.read(url)
    }
}

private struct FileIdentity: Equatable, Sendable {
    let volume: dev_t
    let inode: ino_t
    let length: off_t
    let changeSeconds: Int
    let changeNanoseconds: Int

    static func read(_ url: URL) throws -> Self? {
        var attributes = stat()
        let result = url.withUnsafeFileSystemRepresentation { lstat($0!, &attributes) }
        if result != 0 {
            if errno == ENOENT { return nil }
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        guard attributes.st_mode & S_IFMT == S_IFREG else { throw SaveFailure.unsupported }
        return Self(volume: attributes.st_dev, inode: attributes.st_ino, length: attributes.st_size,
                    changeSeconds: attributes.st_ctimespec.tv_sec, changeNanoseconds: attributes.st_ctimespec.tv_nsec)
    }
}

/// Only the final PNG goes into the same-volume replacement directory.
/// Abandoning a staged export (including late callbacks) removes its private directory.
final class StagedPNG: Sendable {
    private let destination: SaveDestination
    private let directory: URL
    private let temporary: URL

    init(_ data: Data, for destination: SaveDestination) throws {
        self.destination = destination
        let directory = try FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                                    appropriateFor: destination.url, create: true)
        self.directory = directory
        temporary = directory.appendingPathComponent("Screenshot.png")
        do {
            try data.write(to: temporary, options: .withoutOverwriting)
        } catch {
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
    }

    deinit { try? FileManager.default.removeItem(at: directory) }

    func commit() throws {
        let end = CaptureTiming.begin("Commit PNG")
        defer { end() }
        let target = destination.url
        guard try FileIdentity.read(target) == destination.original else { throw SaveFailure.changed }
        if destination.original != nil {
            var coordinationError: NSError?
            var replacement: Result<Void, Error>?
            NSFileCoordinator().coordinate(writingItemAt: target, options: .forReplacing, error: &coordinationError) { url in
                replacement = Result {
                    guard url == target, try FileIdentity.read(url) == destination.original else { throw SaveFailure.changed }
                    _ = try FileManager.default.replaceItemAt(url, withItemAt: temporary, options: .usingNewMetadataOnly)
                }
            }
            if let coordinationError { throw coordinationError }
            guard let replacement else { throw SaveFailure.changed }
            try replacement.get()
        } else {
            // Fail even if another process creates the target between our check and rename.
            let result = temporary.withUnsafeFileSystemRepresentation { source in
                target.withUnsafeFileSystemRepresentation { renamex_np(source!, $0!, UInt32(RENAME_EXCL)) }
            }
            guard result == 0 else {
                if errno == EEXIST { throw SaveFailure.changed }
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
        }
    }
}
