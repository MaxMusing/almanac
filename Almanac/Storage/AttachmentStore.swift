import Foundation

/// Photos attached to chats: one owner-only (0700) folder per thread inside
/// `AppPaths.attachments`, holding the downscaled JPEGs `ImagePreparer` made. A message records
/// each photo's path relative to that folder, and nothing is read back from anywhere else: paths
/// with `..`, odd names, or symlinks that lead out of the folder are refused.
enum AttachmentStore {
    /// Writes a prepared photo into the thread's folder.
    static func save(_ prepared: ImagePreparer.Prepared, threadID: String, base: URL = AppPaths.attachments) throws -> MessageImage {
        guard let folder = folder(threadID: threadID, base: base, create: true) else { throw CocoaError(.fileWriteInvalidFileName) }
        let id = UUID().uuidString
        let url = folder.appendingPathComponent("\(id).jpg")
        try prepared.data.write(to: url, options: .withoutOverwriting)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        return MessageImage(id: id, path: "\(threadID)/\(id).jpg", width: prepared.width, height: prepared.height)
    }

    /// The photo's file, if it is a file inside `base` (after resolving symlinks) and still there.
    static func url(for image: MessageImage, base: URL = AppPaths.attachments) -> URL? {
        let parts = image.path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 2, isSafeName(parts[0]), isSafeName(parts[1]), parts[1].hasSuffix(".jpg") else { return nil }
        let root = base.resolvingSymlinksInPath().standardizedFileURL
        let url = root.appendingPathComponent(parts[0]).appendingPathComponent(parts[1]).resolvingSymlinksInPath()
            .standardizedFileURL
        guard url.path.hasPrefix(root.path + "/"),
            (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true
        else { return nil }
        return url
    }

    /// The photo, moved into `threadID`'s folder if it was saved for another thread (a photo added
    /// before switching chats). Nil when the file is gone.
    static func move(_ image: MessageImage, toThread threadID: String, base: URL = AppPaths.attachments) -> MessageImage? {
        guard let source = url(for: image, base: base) else { return nil }
        if image.threadID == threadID { return image }
        guard let folder = folder(threadID: threadID, base: base, create: true) else { return nil }
        let name = source.lastPathComponent
        do {
            try FileManager.default.moveItem(at: source, to: folder.appendingPathComponent(name))
        } catch {
            return nil
        }
        var moved = image
        moved.path = "\(threadID)/\(name)"
        return moved
    }

    static func remove(_ image: MessageImage, base: URL = AppPaths.attachments) {
        guard let url = url(for: image, base: base) else { return }
        try? FileManager.default.removeItem(at: url)
    }

    /// Deletes the thread's folder and every photo in it.
    static func removeThread(_ threadID: String, base: URL = AppPaths.attachments) {
        guard let folder = folder(threadID: threadID, base: base, create: false) else { return }
        try? FileManager.default.removeItem(at: folder)
    }

    /// The thread's folder inside `base`, made owner-only. Nil for an id that isn't one plain name,
    /// or a folder that is a symlink.
    static func folder(threadID: String, base: URL, create: Bool) -> URL? {
        guard isSafeName(threadID) else { return nil }
        let fm = FileManager.default
        let root = base.resolvingSymlinksInPath().standardizedFileURL
        // No trailing slash: a symlink standing in for the folder must be seen as one.
        var url = root.appendingPathComponent(threadID)
        // Checked before creating, so a symlink never gets its target's permissions changed.
        if (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink == true { return nil }
        if create {
            try? fm.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            AppPaths.restrictToOwner(url)
            url.removeAllCachedResourceValues()
        }
        let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard values?.isDirectory == true, values?.isSymbolicLink != true else { return nil }
        return url
    }

    /// Thread ids are UUIDs and photo names are "<UUID>.jpg": letters, digits, dashes and one dot.
    static func isSafeName(_ name: String) -> Bool {
        guard !name.isEmpty, name.count <= 64, !name.hasPrefix(".") else { return false }
        return name.unicodeScalars.allSatisfy { scalar in
            scalar.isASCII && (CharacterSet.alphanumerics.contains(scalar) || scalar == "-" || scalar == ".")
        } && !name.contains("..")
    }
}
