import CryptoKit
import Darwin
import Foundation

/// Copies one file and checks it on the way, for both directions of an Almanac drive (to a drive,
/// and from one into this Mac). The file is read in chunks and hashed as it's written to
/// `<destination>.partial` (or a given staging path), which is flushed to disk and renamed into
/// place only once its size and SHA-256 are right. A copy that's cancelled, or stops because a
/// drive was pulled out, leaves the partial file; the next copy proves the part already there
/// matches the source (hashing both) and carries on from it, or starts that file again.
enum VerifiedCopy {
    static let chunkSize = 8 << 20

    enum Failure: Error, Equatable {
        /// The source is a symbolic link; drives never get to point Almanac elsewhere.
        case symbolicLink
        case notAFile
        /// The source isn't the size it was said to be.
        case sizeMismatch
        /// The source changed size while it was being read.
        case sourceChanged
        /// What was copied doesn't hash to what it must. Nothing was renamed into place.
        case damaged
    }

    struct Result: Equatable, Sendable {
        var bytes: Int64
        var sha256: String
        /// How much of a partial file from before was kept.
        var resumedFrom: Int64
    }

    enum Progress: Equatable, Sendable {
        /// Proving a partial file from an earlier copy, as a fraction.
        case checking(Double)
        /// Bytes of this file written so far, including what was resumed.
        case copied(Int64)
    }

    static func partialURL(for destination: URL) -> URL { destination.appendingPathExtension("partial") }

    /// Copies `source` to `destination` through `partial` (default `<destination>.partial`).
    /// With `expectedBytes`, the source must be exactly that size; every hash in `sha256` (hex,
    /// any case) must match what was copied, or the partial file is deleted and nothing replaces
    /// `destination`. Stops when the task is cancelled, keeping the partial file for next time.
    static func copy(
        from source: URL, to destination: URL, partial: URL? = nil, expectedBytes: Int64? = nil, sha256 expected: [String] = [],
        chunkSize: Int = chunkSize, progress: (@Sendable (Progress) -> Void)? = nil
    ) async throws -> Result {
        let partial = partial ?? partialURL(for: destination)
        let work = Task.detached(priority: .utility) {
            try run(
                source: source, destination: destination, partial: partial, expectedBytes: expectedBytes, expected: expected,
                chunkSize: max(1, chunkSize), progress: progress)
        }
        return try await withTaskCancellationHandler {
            try await work.value
        } onCancel: {
            work.cancel()
        }
    }

    private static func run(
        source: URL, destination: URL, partial: URL, expectedBytes: Int64?, expected: [String], chunkSize: Int,
        progress: (@Sendable (Progress) -> Void)?
    ) throws -> Result {
        let fm = FileManager.default
        // Never follows a link at the source: opening one fails instead.
        let fd = open(source.path, O_RDONLY | O_NOFOLLOW)
        guard fd >= 0 else {
            if errno == ELOOP { throw Failure.symbolicLink }
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        let input = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var info = stat()
        guard fstat(fd, &info) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        guard info.st_mode & S_IFMT == S_IFREG else { throw Failure.notAFile }
        let total = Int64(info.st_size)
        if let expectedBytes, expectedBytes != total { throw Failure.sizeMismatch }
        let wanted = try expected.map { hash -> String in
            guard let valid = KiwixChecksum.validSHA256(hash) else { throw Failure.damaged }
            return valid
        }

        try fm.createDirectory(at: partial.deletingLastPathComponent(), withIntermediateDirectories: true)
        var hasher = SHA256()
        var offset: Int64 = 0
        if let kept = try resumable(partial, source: input, total: total, chunkSize: chunkSize, progress: progress) {
            hasher = kept.hasher
            offset = kept.bytes
        } else {
            try? fm.removeItem(at: partial)
        }
        let resumedFrom = offset
        if !fm.fileExists(atPath: partial.path) {
            guard fm.createFile(atPath: partial.path, contents: nil) else { throw CocoaError(.fileWriteUnknown) }
        }
        let output = try FileHandle(forWritingTo: partial)
        defer { try? output.close() }
        try output.truncate(atOffset: UInt64(offset))
        try output.seek(toOffset: UInt64(offset))
        try input.seek(toOffset: UInt64(offset))
        progress?(.copied(offset))
        do {
            while offset < total {
                try Task.checkCancellation()
                let want = Int(min(Int64(chunkSize), total - offset))
                let chunk: Data = try autoreleasepool { try input.read(upToCount: want) } ?? Data()
                guard !chunk.isEmpty else { throw Failure.sourceChanged }
                try output.write(contentsOf: chunk)
                hasher.update(data: chunk)
                offset += Int64(chunk.count)
                progress?(.copied(offset))
            }
            if let extra = try input.read(upToCount: 1), !extra.isEmpty { throw Failure.sourceChanged }
            try output.synchronize()
        } catch {
            // Whatever was written stays, flushed, for the next copy to carry on from.
            try? output.synchronize()
            throw error
        }
        try output.close()
        let hex = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        guard wanted.allSatisfy({ $0 == hex }) else {
            try? fm.removeItem(at: partial)
            throw Failure.damaged
        }
        if (try? DriveFileCheck.fileMode(destination)) != nil {
            try fm.removeItem(at: destination)
        }
        try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.moveItem(at: partial, to: destination)
        return Result(bytes: total, sha256: hex, resumedFrom: resumedFrom)
    }

    /// The hash state and length of a partial file from an earlier copy, when every byte of it
    /// matches the start of the source (both are hashed and compared). Nil when there is none,
    /// it's longer than the source or anything differs: the file is copied again from the start.
    private static func resumable(
        _ partial: URL, source: FileHandle, total: Int64, chunkSize: Int, progress: (@Sendable (Progress) -> Void)?
    ) throws -> (hasher: SHA256, bytes: Int64)? {
        guard (try? DriveFileCheck.fileMode(partial)) == S_IFREG else { return nil }
        let attributes = try? FileManager.default.attributesOfItem(atPath: partial.path)
        let size = (attributes?[.size] as? NSNumber)?.int64Value ?? 0
        guard size > 0, size <= total else { return nil }
        guard let kept = try? FileHandle(forReadingFrom: partial) else { return nil }
        defer { try? kept.close() }
        try source.seek(toOffset: 0)
        var fromSource = SHA256()
        var fromPartial = SHA256()
        var read: Int64 = 0
        progress?(.checking(0))
        while read < size {
            try Task.checkCancellation()
            let want = Int(min(Int64(chunkSize), size - read))
            let a: Data = try autoreleasepool { try source.read(upToCount: want) } ?? Data()
            let b: Data = try autoreleasepool { try kept.read(upToCount: want) } ?? Data()
            guard !a.isEmpty, a.count == b.count else { return nil }
            fromSource.update(data: a)
            fromPartial.update(data: b)
            read += Int64(a.count)
            progress?(.checking(Double(read) / Double(size)))
        }
        // Finalizing works on copies; `fromSource` carries on as the running hash.
        guard fromSource.finalize() == fromPartial.finalize() else { return nil }
        return (fromSource, size)
    }
}

/// Plain words for why copying to or from a drive stopped.
enum DriveError {
    enum Side { case toDrive, fromDrive }

    static func isCancellation(_ error: Error) -> Bool { error is CancellationError }

    static func describe(_ error: Error, side: Side) -> String {
        if let failure = error as? VerifiedCopy.Failure {
            switch failure {
            case .damaged, .sizeMismatch, .sourceChanged:
                return side == .fromDrive
                    ? "A file on the drive is damaged, so it wasn't installed."
                    : "A file on this Mac didn't match its check, so it wasn't copied."
            case .symbolicLink, .notAFile:
                return "A file on the drive isn't a plain file, so it wasn't installed."
            }
        }
        if let problem = error as? DriveTargetProblem { return problem.message }
        if let export = error as? DriveExportError { return export.message }
        if let image = error as? DriveDiskImage.Failure { return image.message }
        if let manifest = error as? DriveManifestError { return manifest.message }
        let ns = error as NSError
        let posix = posixCode(ns)
        let outOfSpace = (ns.domain == NSCocoaErrorDomain && ns.code == NSFileWriteOutOfSpaceError) || posix == ENOSPC
        if outOfSpace {
            return side == .toDrive ? "The drive is full. Choose less to copy, or use a bigger drive." : "This Mac is out of space."
        }
        if posix == EROFS || (ns.domain == NSCocoaErrorDomain && ns.code == NSFileWriteVolumeReadOnlyError) {
            return DriveTargetProblem.readOnly.message
        }
        if posix == EFBIG {
            return "This drive can't hold a file that big. Reformat it as exFAT or APFS in Disk Utility (that erases it)."
        }
        let unplugged: Set<Int32> = [EIO, ENXIO, ENODEV, ENOENT, EBADF, ENOTDIR]
        let cocoaUnplugged: Set<Int> = [NSFileNoSuchFileError, NSFileReadNoSuchFileError, NSFileReadUnknownError, NSFileWriteUnknownError]
        if posix.map(unplugged.contains) == true || (ns.domain == NSCocoaErrorDomain && cocoaUnplugged.contains(ns.code)) {
            return "The drive was disconnected or couldn't be read. Plug it back in and try again: the copy carries on where it stopped."
        }
        return ns.localizedDescription
    }

    /// The POSIX error behind `error`, directly or as its underlying error.
    private static func posixCode(_ error: NSError) -> Int32? {
        if error.domain == NSPOSIXErrorDomain { return Int32(error.code) }
        guard let underlying = error.userInfo[NSUnderlyingErrorKey] as? NSError, underlying.domain == NSPOSIXErrorDomain else { return nil }
        return Int32(underlying.code)
    }
}
