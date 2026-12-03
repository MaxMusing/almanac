import CryptoKit
import Darwin
import Foundation

/// Copies a file the user picked or dropped into My files. Almanac keeps its own copy, named by
/// a new id and readable only by this user; it never keeps a link to the original or reads it
/// again. A symlink or Finder alias is followed to the real file, whose contents are copied.
struct MyFileImporter: Sendable {
    /// `AppPaths.myFiles`, or a test folder.
    let directory: URL
    var maxBytes: Int64 = 500_000_000

    struct Copied: Sendable {
        var id: String
        var url: URL
        var kind: MyFileKind
        var bytes: Int64
        var sha256: String
    }

    /// The copy, with its kind, size and SHA-256 worked out while copying.
    func copy(_ source: URL) throws -> Copied {
        let (real, fileExtension) = try resolve(source)
        let fd = open(real.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw MyFileRefusal.unreadable }
        let input = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var info = stat()
        guard fstat(fd, &info) == 0 else { throw MyFileRefusal.unreadable }
        guard info.st_mode & S_IFMT == S_IFREG else { throw MyFileRefusal.unreadable }
        guard info.st_size > 0 else { throw MyFileRefusal.empty }
        guard Int64(info.st_size) <= maxBytes else { throw MyFileRefusal.tooLarge }

        let head = (try? input.read(upToCount: 4096)) ?? Data()
        guard let kind = MyFileKind.detect(fileExtension: fileExtension, head: head) else { throw MyFileRefusal.unsupported }

        let id = UUID().uuidString
        let destination = directory.appendingPathComponent(MyFile.fileName(id: id, kind: kind))
        let partial = destination.appendingPathExtension("partial")
        guard FileManager.default.createFile(atPath: partial.path, contents: nil, attributes: [.posixPermissions: 0o600]),
            let output = try? FileHandle(forWritingTo: partial)
        else { throw MyFileRefusal.unreadable }
        var hasher = SHA256()
        var bytes: Int64 = 0
        do {
            defer { try? output.close() }
            var chunk = head
            while !chunk.isEmpty {
                bytes += Int64(chunk.count)
                guard bytes <= maxBytes else { throw MyFileRefusal.tooLarge }
                hasher.update(data: chunk)
                try output.write(contentsOf: chunk)
                chunk = try autoreleasepool { try input.read(upToCount: 8 << 20) } ?? Data()
            }
            try output.close()
            try FileManager.default.moveItem(at: partial, to: destination)
        } catch {
            try? FileManager.default.removeItem(at: partial)
            throw error as? MyFileRefusal ?? .unreadable
        }
        let sha = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        return Copied(id: id, url: destination, kind: kind, bytes: bytes, sha256: sha)
    }

    /// The regular file to copy and the extension to judge it by. Symlinks and aliases lead to
    /// their target; an `.rtfd` package gives its `TXT.rtf`; other folders are refused.
    func resolve(_ source: URL) throws -> (url: URL, fileExtension: String) {
        var url = source.standardizedFileURL.resolvingSymlinksInPath()
        if (try? url.resourceValues(forKeys: [.isAliasFileKey]))?.isAliasFile == true {
            guard let target = try? URL(resolvingAliasFileAt: url, options: [.withoutUI, .withoutMounting]) else {
                throw MyFileRefusal.unreadable
            }
            url = target.resolvingSymlinksInPath()
        }
        var fileExtension = source.pathExtension.lowercased()
        if fileExtension.isEmpty || MyFileKind.extensions[fileExtension] == nil { fileExtension = url.pathExtension.lowercased() }
        guard MyFileKind.extensions[fileExtension] != nil else {
            if Self.isDirectory(url) { throw MyFileRefusal.folder }
            throw MyFileRefusal.unsupported
        }
        if Self.isDirectory(url) {
            guard fileExtension == "rtfd" else { throw MyFileRefusal.folder }
            let text = url.appendingPathComponent("TXT.rtf").resolvingSymlinksInPath()
            guard text.path.hasPrefix(url.path + "/"), !Self.isDirectory(text) else { throw MyFileRefusal.unreadable }
            return (text, "rtf")
        }
        return (url, fileExtension == "rtfd" ? "rtf" : fileExtension)
    }

    private static func isDirectory(_ url: URL) -> Bool {
        var directory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &directory) && directory.boolValue
    }
}
