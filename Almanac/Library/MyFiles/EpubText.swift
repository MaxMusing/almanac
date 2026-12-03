import Compression
import Foundation

/// Just enough of a zip reader for EPUB books, and to look inside Word documents before the
/// system opens them: stored and deflated entries, read in memory, never written to disk. Caps
/// on entry count, unpacked size and compression ratio keep a crafted file from unpacking
/// gigabytes, and entry names that climb out of the archive are refused.
struct ZipReader {
    struct Entry: Sendable {
        var name: String
        var method: Int
        var compressedSize: Int
        var size: Int
        var localOffset: Int
        var encrypted: Bool
    }

    enum Failure: Error, Equatable {
        case notZip, tooManyEntries, tooLarge, unsupported, damaged, unsafeName, missing
    }

    static let maxEntries = 10_000
    static let maxEntrySize = 64 << 20
    /// What all entries may unpack to together, as the archive declares them.
    static let maxTotalSize = 1 << 30
    /// Entries over 1 MB may unpack to at most this many times their packed size.
    static let maxRatio = 200

    let data: Data
    let entries: [Entry]

    init(data: Data) throws {
        self.data = data
        entries = try Self.centralDirectory(data)
    }

    /// An entry's contents by its exact name.
    func read(_ name: String) throws -> Data {
        guard Self.isSafe(name) else { throw Failure.unsafeName }
        guard let entry = entries.first(where: { $0.name == name }) else { throw Failure.missing }
        return try read(entry)
    }

    func read(_ entry: Entry) throws -> Data {
        guard !entry.encrypted, entry.method == 0 || entry.method == 8 else { throw Failure.unsupported }
        guard entry.size <= Self.maxEntrySize, entry.size <= 1 << 20 || entry.size <= entry.compressedSize * Self.maxRatio
        else { throw Failure.tooLarge }
        let at = entry.localOffset
        guard Self.u32(data, at) == 0x0403_4B50, let nameLength = Self.u16(data, at + 26), let extra = Self.u16(data, at + 28)
        else { throw Failure.damaged }
        let start = at + 30 + nameLength + extra
        guard start + entry.compressedSize <= data.count else { throw Failure.damaged }
        let raw = data.subdata(in: data.startIndex + start..<data.startIndex + start + entry.compressedSize)
        if entry.method == 0 {
            guard raw.count == entry.size else { throw Failure.damaged }
            return raw
        }
        return try Self.inflate(raw, size: entry.size)
    }

    /// Whether an entry name stays inside the archive: not absolute, no "..", no backslashes or NULs.
    static func isSafe(_ name: String) -> Bool {
        guard !name.isEmpty, !name.hasPrefix("/"), !name.contains("\\"), !name.contains("\0") else { return false }
        return !name.split(separator: "/", omittingEmptySubsequences: false).contains("..")
    }

    /// Raw DEFLATE into a buffer of exactly the declared size, so it can't unpack more.
    private static func inflate(_ raw: Data, size: Int) throws -> Data {
        guard size > 0 else { return Data() }
        guard !raw.isEmpty else { throw Failure.damaged }
        var out = Data(count: size)
        let written = out.withUnsafeMutableBytes { dst in
            raw.withUnsafeBytes { src in
                guard let d = dst.bindMemory(to: UInt8.self).baseAddress, let s = src.bindMemory(to: UInt8.self).baseAddress
                else { return 0 }
                return compression_decode_buffer(d, size, s, raw.count, nil, COMPRESSION_ZLIB)
            }
        }
        guard written == size else { throw Failure.damaged }
        return out
    }

    private static func centralDirectory(_ d: Data) throws -> [Entry] {
        // The end record is the last 22 bytes, before a comment of up to 64 KB.
        var end = -1
        var i = d.count - 22
        while i >= max(0, d.count - 22 - 0xFFFF) {
            if u32(d, i) == 0x0605_4B50 {
                end = i
                break
            }
            i -= 1
        }
        guard end >= 0, let count = u16(d, end + 10), let size = u32(d, end + 12), let offset = u32(d, end + 16)
        else { throw Failure.notZip }
        guard count != 0xFFFF, offset != 0xFFFF_FFFF else { throw Failure.unsupported }
        guard count <= maxEntries else { throw Failure.tooManyEntries }
        guard offset + size <= end else { throw Failure.damaged }
        var entries: [Entry] = []
        var at = offset
        var total = 0
        for _ in 0..<count {
            guard u32(d, at) == 0x0201_4B50, let flags = u16(d, at + 8), let method = u16(d, at + 10),
                let packed = u32(d, at + 20), let unpacked = u32(d, at + 24), let nameLength = u16(d, at + 28),
                let extra = u16(d, at + 30), let comment = u16(d, at + 32), let local = u32(d, at + 42),
                at + 46 + nameLength <= d.count
            else { throw Failure.damaged }
            let name = String(decoding: d.subdata(in: d.startIndex + at + 46..<d.startIndex + at + 46 + nameLength), as: UTF8.self)
            total += unpacked
            guard total <= maxTotalSize else { throw Failure.tooLarge }
            entries.append(
                Entry(
                    name: name, method: method, compressedSize: packed, size: unpacked, localOffset: local,
                    encrypted: flags & 1 != 0))
            at += 46 + nameLength + extra + comment
        }
        return entries
    }

    private static func u16(_ d: Data, _ at: Int) -> Int? {
        guard at >= 0, at + 2 <= d.count else { return nil }
        let i = d.startIndex + at
        return Int(d[i]) | Int(d[i + 1]) << 8
    }

    private static func u32(_ d: Data, _ at: Int) -> Int? {
        guard at >= 0, at + 4 <= d.count else { return nil }
        let i = d.startIndex + at
        return Int(d[i]) | Int(d[i + 1]) << 8 | Int(d[i + 2]) << 16 | Int(d[i + 3]) << 24
    }
}

/// An EPUB book's text, chapter by chapter in reading order: `container.xml` names the
/// package file, whose spine lists the chapters, each XHTML read as text like a web page.
enum EpubText {
    static let maxChapters = 5000

    static func sections(_ data: Data, limit: Int) throws -> (sections: [MyFileSection], cut: Bool) {
        let zip = try ZipReader(data: data)
        let container = String(decoding: try zip.read("META-INF/container.xml"), as: UTF8.self)
        guard let rootTag = tags("rootfile", in: container).first, let packagePath = attribute("full-path", in: rootTag),
            let package = resolve(packagePath, from: "")
        else { throw ZipReader.Failure.missing }
        let opf = String(decoding: try zip.read(package), as: UTF8.self)
        let base = package.split(separator: "/").dropLast().joined(separator: "/")
        var manifest: [String: (href: String, type: String)] = [:]
        for tag in tags("item", in: opf) {
            guard let id = attribute("id", in: tag), let href = attribute("href", in: tag) else { continue }
            manifest[id] = (href, attribute("media-type", in: tag) ?? "")
        }
        var sections: [MyFileSection] = []
        var used = 0
        for tag in tags("itemref", in: opf).prefix(maxChapters) {
            guard let id = attribute("idref", in: tag), let item = manifest[id], item.type.contains("html"),
                let path = resolve(item.href, from: base), let html = try? zip.read(path)
            else { continue }
            let text = MyFileText.htmlText(String(decoding: html, as: UTF8.self), limit: limit)
            guard !text.isEmpty else { continue }
            let (kept, cut) = MyFileText.capped(text, limit: limit - used)
            sections.append(MyFileSection(text: kept))
            used += kept.count
            if cut || used >= limit { return (sections, true) }
        }
        return (sections, false)
    }

    /// `href` relative to the folder `base`, as an entry name: no fragment, percent-decoded,
    /// "." and ".." resolved. nil for links elsewhere (with a scheme) or above the archive's root.
    static func resolve(_ href: String, from base: String) -> String? {
        let decoded = LibraryService.decodeEntities(href)
        let bare = String(decoded.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first ?? "")
        guard !bare.isEmpty, !bare.contains(":"), let path = bare.removingPercentEncoding, !path.hasPrefix("/") else { return nil }
        var parts = base.split(separator: "/").map(String.init)
        for part in path.split(separator: "/", omittingEmptySubsequences: true) {
            if part == "." { continue }
            if part == ".." {
                guard !parts.isEmpty else { return nil }
                parts.removeLast()
            } else {
                parts.append(String(part))
            }
        }
        let name = parts.joined(separator: "/")
        return ZipReader.isSafe(name) ? name : nil
    }

    /// Every opening `<name …>` tag, with or without a namespace prefix.
    static func tags(_ name: String, in xml: String) -> [String] {
        let pattern = "<(?:[A-Za-z][\\w.-]*:)?\(name)(?=[\\s/>])[^>]*>"
        guard let re = try? NSRegularExpression(pattern: pattern) else { return [] }
        let ns = xml as NSString
        return re.matches(in: xml, range: NSRange(location: 0, length: ns.length)).map { ns.substring(with: $0.range) }
    }

    /// An attribute's value in a tag, quoted either way.
    static func attribute(_ name: String, in tag: String) -> String? {
        let pattern = "(?<![\\w:.-])\(NSRegularExpression.escapedPattern(for: name))\\s*=\\s*(?:\"([^\"]*)\"|'([^']*)')"
        guard let re = try? NSRegularExpression(pattern: pattern),
            let m = re.firstMatch(in: tag, range: NSRange(location: 0, length: (tag as NSString).length))
        else { return nil }
        for group in 1...2 where m.range(at: group).location != NSNotFound {
            return (tag as NSString).substring(with: m.range(at: group))
        }
        return nil
    }
}
