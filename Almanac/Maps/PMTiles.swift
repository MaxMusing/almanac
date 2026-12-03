import Foundation
import zlib

/// PMTiles v3: one file holding a whole tile pyramid, addressed by Hilbert tile IDs.
/// https://github.com/protomaps/PMTiles/blob/main/spec/v3/spec.md
enum PMTiles {
    enum Compression: UInt8 { case unknown = 0, none = 1, gzip = 2, brotli = 3, zstd = 4 }

    enum Failure: Error, LocalizedError {
        case notPMTiles, unsupportedCompression, corruptDirectory, corruptTile
        var errorDescription: String? {
            switch self {
            case .notPMTiles: "This isn't a map pack."
            case .unsupportedCompression: "This map pack uses an unsupported compression."
            case .corruptDirectory, .corruptTile: "The map pack is damaged."
            }
        }
    }

    static let headerLength = 127
    /// The header plus root directory must fit in the first 16 KiB.
    static let rootLimit = 16_384

    struct Header: Equatable, Sendable {
        var rootOffset: UInt64 = 0
        var rootLength: UInt64 = 0
        var metadataOffset: UInt64 = 0
        var metadataLength: UInt64 = 0
        var leafOffset: UInt64 = 0
        var leafLength: UInt64 = 0
        var dataOffset: UInt64 = 0
        var dataLength: UInt64 = 0
        var addressedTiles: UInt64 = 0
        var tileEntries: UInt64 = 0
        var tileContents: UInt64 = 0
        var clustered = true
        var internalCompression: Compression = .none
        var tileCompression: Compression = .gzip
        var tileType: UInt8 = 1
        var minZoom: UInt8 = 0
        var maxZoom: UInt8 = 0
        var minLon = -180.0, minLat = -85.0, maxLon = 180.0, maxLat = 85.0
        var centerZoom: UInt8 = 0
        var centerLon = 0.0, centerLat = 0.0

        init() {}

        init(_ data: Data) throws {
            guard data.count >= PMTiles.headerLength else { throw Failure.notPMTiles }
            let b = [UInt8](data.prefix(PMTiles.headerLength))
            guard String(decoding: b[0..<7], as: UTF8.self) == "PMTiles", b[7] == 3 else { throw Failure.notPMTiles }
            func u64(_ at: Int) -> UInt64 { (0..<8).reduce(0) { $0 | UInt64(b[at + $1]) << (8 * UInt64($1)) } }
            func i32(_ at: Int) -> Double {
                let raw = (0..<4).reduce(UInt32(0)) { $0 | UInt32(b[at + $1]) << (8 * UInt32($1)) }
                return Double(Int32(bitPattern: raw)) / 10_000_000
            }
            rootOffset = u64(8)
            rootLength = u64(16)
            metadataOffset = u64(24)
            metadataLength = u64(32)
            leafOffset = u64(40)
            leafLength = u64(48)
            dataOffset = u64(56)
            dataLength = u64(64)
            addressedTiles = u64(72)
            tileEntries = u64(80)
            tileContents = u64(88)
            clustered = b[96] == 1
            internalCompression = Compression(rawValue: b[97]) ?? .unknown
            tileCompression = Compression(rawValue: b[98]) ?? .unknown
            tileType = b[99]
            minZoom = b[100]
            maxZoom = b[101]
            minLon = i32(102)
            minLat = i32(106)
            maxLon = i32(110)
            maxLat = i32(114)
            centerZoom = b[118]
            centerLon = i32(119)
            centerLat = i32(123)
        }

        func encoded() -> Data {
            var b = [UInt8](repeating: 0, count: PMTiles.headerLength)
            for (i, c) in "PMTiles".utf8.enumerated() { b[i] = c }
            b[7] = 3
            func put(_ v: UInt64, _ at: Int) { for i in 0..<8 { b[at + i] = UInt8((v >> (8 * UInt64(i))) & 0xFF) } }
            func put(_ v: Double, _ at: Int) {
                let raw = UInt32(bitPattern: Int32((v * 10_000_000).rounded()))
                for i in 0..<4 { b[at + i] = UInt8((raw >> (8 * UInt32(i))) & 0xFF) }
            }
            put(rootOffset, 8)
            put(rootLength, 16)
            put(metadataOffset, 24)
            put(metadataLength, 32)
            put(leafOffset, 40)
            put(leafLength, 48)
            put(dataOffset, 56)
            put(dataLength, 64)
            put(addressedTiles, 72)
            put(tileEntries, 80)
            put(tileContents, 88)
            b[96] = clustered ? 1 : 0
            b[97] = internalCompression.rawValue
            b[98] = tileCompression.rawValue
            b[99] = tileType
            b[100] = minZoom
            b[101] = maxZoom
            put(minLon, 102)
            put(minLat, 106)
            put(maxLon, 110)
            put(maxLat, 114)
            b[118] = centerZoom
            put(centerLon, 119)
            put(centerLat, 123)
            return Data(b)
        }
    }

    /// A run of tiles sharing one blob, or (`runLength == 0`) a pointer to a leaf directory.
    struct Entry: Equatable, Sendable {
        var tileID: UInt64
        var offset: UInt64
        var length: UInt32
        var runLength: UInt32
    }

    // MARK: Tile IDs

    /// Position along the Hilbert curve, after all tiles of lower zooms.
    static func tileID(z: Int, x: Int, y: Int) -> UInt64 {
        var acc: UInt64 = 0
        for t in 0..<z { acc += UInt64(1) << (2 * UInt64(t)) }
        let n = 1 << z
        var x = x
        var y = y
        var d: UInt64 = 0
        var s = n / 2
        while s > 0 {
            let rx = (x & s) > 0 ? 1 : 0
            let ry = (y & s) > 0 ? 1 : 0
            d += UInt64(s) * UInt64(s) * UInt64((3 * rx) ^ ry)
            if ry == 0 {
                if rx == 1 {
                    x = n - 1 - x
                    y = n - 1 - y
                }
                swap(&x, &y)
            }
            s /= 2
        }
        return acc + d
    }

    /// The first tile ID of a zoom level; a level's IDs run up to the next level's first.
    static func firstTileID(z: Int) -> UInt64 {
        (0..<max(z, 0)).reduce(UInt64(0)) { $0 + (UInt64(1) << (2 * UInt64($1))) }
    }

    /// The zoom, column and row of a tile ID: the inverse of `tileID(z:x:y:)`.
    static func tile(id: UInt64) -> (z: Int, x: Int, y: Int) {
        var z = 0
        var start: UInt64 = 0
        while z < 31, start + (UInt64(1) << (2 * UInt64(z))) <= id {
            start += UInt64(1) << (2 * UInt64(z))
            z += 1
        }
        let n = 1 << z
        var t = id - start
        var x = 0
        var y = 0
        var s = 1
        while s < n {
            let rx = Int(1 & (t / 2))
            let ry = Int(1 & (t ^ UInt64(rx)))
            if ry == 0 {
                if rx == 1 {
                    x = s - 1 - x
                    y = s - 1 - y
                }
                swap(&x, &y)
            }
            x += s * rx
            y += s * ry
            t /= 4
            s *= 2
        }
        return (z, x, y)
    }

    /// Tile column and row ranges covering a bounding box (west, south, east, north) at a zoom.
    static func tileRange(bbox: [Double], z: Int) -> (x: ClosedRange<Int>, y: ClosedRange<Int>) {
        let n = 1 << z
        func clampTile(_ v: Double) -> Int { min(max(Int(floor(v)), 0), n - 1) }
        func tx(_ lon: Double) -> Double { (lon + 180) / 360 * Double(n) }
        func ty(_ lat: Double) -> Double {
            let l = min(max(lat, -85.0511), 85.0511) * .pi / 180
            return (1 - log(tan(l) + 1 / cos(l)) / .pi) / 2 * Double(n)
        }
        let x0 = clampTile(tx(bbox[0]))
        let x1 = clampTile(tx(bbox[2]) - 1e-9)
        let y0 = clampTile(ty(bbox[3]))
        let y1 = clampTile(ty(bbox[1]) - 1e-9)
        return (x0...max(x0, x1), y0...max(y0, y1))
    }

    /// The north-west corner of a tile, in degrees.
    static func lonLat(z: Int, x: Double, y: Double) -> (lon: Double, lat: Double) {
        let n = Double(1 << z)
        let lon = x / n * 360 - 180
        let lat = atan(sinh(.pi * (1 - 2 * y / n))) * 180 / .pi
        return (lon, lat)
    }

    // MARK: Directories

    static func decodeDirectory(_ data: Data) throws -> [Entry] {
        var reader = VarintReader(data)
        let count = Int(try reader.next())
        guard count >= 0, count < 50_000_000 else { throw Failure.corruptDirectory }
        var entries = [Entry](repeating: Entry(tileID: 0, offset: 0, length: 0, runLength: 0), count: count)
        var last: UInt64 = 0
        for i in 0..<count {
            last += try reader.next()
            entries[i].tileID = last
        }
        for i in 0..<count { entries[i].runLength = UInt32(truncatingIfNeeded: try reader.next()) }
        for i in 0..<count { entries[i].length = UInt32(truncatingIfNeeded: try reader.next()) }
        for i in 0..<count {
            let v = try reader.next()
            if v == 0, i > 0 {
                entries[i].offset = entries[i - 1].offset + UInt64(entries[i - 1].length)
            } else {
                entries[i].offset = v - 1
            }
        }
        return entries
    }

    static func encodeDirectory(_ entries: [Entry]) -> Data {
        var out = [UInt8]()
        out.reserveCapacity(entries.count * 6 + 8)
        func put(_ v: UInt64) {
            var v = v
            while v >= 0x80 {
                out.append(UInt8(v & 0x7F) | 0x80)
                v >>= 7
            }
            out.append(UInt8(v))
        }
        put(UInt64(entries.count))
        var last: UInt64 = 0
        for e in entries {
            put(e.tileID - last)
            last = e.tileID
        }
        for e in entries { put(UInt64(e.runLength)) }
        for e in entries { put(UInt64(e.length)) }
        for (i, e) in entries.enumerated() {
            if i > 0, e.offset == entries[i - 1].offset + UInt64(entries[i - 1].length) {
                put(0)
            } else {
                put(e.offset + 1)
            }
        }
        return Data(out)
    }

    /// Splits entries into a root directory and leaves so the root fits beside the header,
    /// as the reference writer does. Leaf offsets in the root are relative to the leaf section.
    static func buildDirectories(_ entries: [Entry], rootBudget: Int = rootLimit - headerLength)
        -> (root: Data, leaves: Data)
    {
        let whole = encodeDirectory(entries)
        if whole.count <= rootBudget { return (whole, Data()) }
        var leafSize = 4096
        while true {
            var root: [Entry] = []
            var leaves = Data()
            var start = 0
            while start < entries.count {
                let end = min(start + leafSize, entries.count)
                let leaf = encodeDirectory(Array(entries[start..<end]))
                root.append(
                    Entry(tileID: entries[start].tileID, offset: UInt64(leaves.count), length: UInt32(leaf.count), runLength: 0))
                leaves.append(leaf)
                start = end
            }
            let rootData = encodeDirectory(root)
            if rootData.count <= rootBudget { return (rootData, leaves) }
            leafSize *= 2
        }
    }

    /// The entry holding `tileID`: a tile run that contains it, or the leaf to look in next.
    static func find(_ tileID: UInt64, in entries: [Entry]) -> Entry? {
        var lo = 0
        var hi = entries.count - 1
        while lo <= hi {
            let mid = (lo + hi) / 2
            if entries[mid].tileID < tileID {
                lo = mid + 1
            } else if entries[mid].tileID > tileID {
                hi = mid - 1
            } else {
                return entries[mid]
            }
        }
        guard hi >= 0 else { return nil }
        let e = entries[hi]
        if e.runLength == 0 { return e }
        return tileID - e.tileID < UInt64(e.runLength) ? e : nil
    }

    // MARK: Compression

    static func decompress(_ data: Data, _ compression: Compression) throws -> Data {
        switch compression {
        case .none: return data
        case .gzip: return try gunzip(data)
        default: throw Failure.unsupportedCompression
        }
    }

    /// Inflates gzip data, checking its CRC and length.
    static func gunzip(_ data: Data) throws -> Data {
        guard !data.isEmpty else { return data }
        var stream = z_stream()
        guard inflateInit2_(&stream, 15 + 16, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else {
            throw Failure.corruptTile
        }
        defer { inflateEnd(&stream) }
        var out = Data(count: max(data.count * 4, 4096))
        var status: Int32 = Z_OK
        try data.withUnsafeBytes { (input: UnsafeRawBufferPointer) in
            stream.next_in = UnsafeMutablePointer(mutating: input.bindMemory(to: Bytef.self).baseAddress)
            stream.avail_in = uInt(input.count)
            repeat {
                if Int(stream.total_out) >= out.count { out.count *= 2 }
                let written = Int(stream.total_out)
                status = out.withUnsafeMutableBytes { (buffer: UnsafeMutableRawBufferPointer) -> Int32 in
                    stream.next_out = buffer.bindMemory(to: Bytef.self).baseAddress! + written
                    stream.avail_out = uInt(buffer.count - written)
                    return inflate(&stream, Z_NO_FLUSH)
                }
                if status != Z_OK && status != Z_STREAM_END && status != Z_BUF_ERROR { throw Failure.corruptTile }
                if status == Z_BUF_ERROR && stream.avail_in == 0 { throw Failure.corruptTile }
            } while status != Z_STREAM_END
        }
        out.count = Int(stream.total_out)
        return out
    }

    struct VarintReader {
        private let bytes: [UInt8]
        private var index = 0
        init(_ data: Data) { bytes = [UInt8](data) }

        mutating func next() throws -> UInt64 {
            var value: UInt64 = 0
            var shift: UInt64 = 0
            while true {
                guard index < bytes.count, shift < 64 else { throw Failure.corruptDirectory }
                let b = bytes[index]
                index += 1
                value |= UInt64(b & 0x7F) << shift
                if b & 0x80 == 0 { return value }
                shift += 7
            }
        }
    }
}

/// Reads tiles from a PMTiles file on disk. Safe from any thread.
final class PMTilesReader: @unchecked Sendable {
    let url: URL
    let header: PMTiles.Header
    let fileSize: UInt64
    private let fd: Int32
    private let root: [PMTiles.Entry]
    private let lock = NSLock()
    private var leaves: [UInt64: [PMTiles.Entry]] = [:]
    private var leafOrder: [UInt64] = []

    init(url: URL) throws {
        self.url = url
        fd = open(url.path, O_RDONLY)
        guard fd >= 0 else { throw CocoaError(.fileReadNoSuchFile) }
        var st = stat()
        fstat(fd, &st)
        fileSize = UInt64(st.st_size)
        let head = Self.pread(fd, offset: 0, length: PMTiles.rootLimit)
        do {
            header = try PMTiles.Header(head)
            let rootData = Self.pread(fd, offset: header.rootOffset, length: Int(header.rootLength))
            root = try PMTiles.decodeDirectory(PMTiles.decompress(rootData, header.internalCompression))
        } catch {
            close(fd)
            throw error
        }
    }

    deinit { close(fd) }

    var metadata: [String: Any] {
        let raw = Self.pread(fd, offset: header.metadataOffset, length: Int(header.metadataLength))
        guard let data = try? PMTiles.decompress(raw, header.internalCompression),
            let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return [:] }
        return obj
    }

    /// The tile's bytes as stored (gzip for Protomaps builds), or nil when the pack has no such tile.
    func storedTile(z: Int, x: Int, y: Int) -> Data? {
        guard z >= Int(header.minZoom), z <= Int(header.maxZoom), x >= 0, y >= 0, x < 1 << z, y < 1 << z else {
            return nil
        }
        let id = PMTiles.tileID(z: z, x: x, y: y)
        var dir = root
        for _ in 0..<4 {
            guard let entry = PMTiles.find(id, in: dir) else { return nil }
            if entry.runLength > 0 {
                return Self.pread(fd, offset: header.dataOffset + entry.offset, length: Int(entry.length))
            }
            guard let leaf = leaf(at: entry.offset, length: Int(entry.length)) else { return nil }
            dir = leaf
        }
        return nil
    }

    /// The tile, decompressed.
    func tile(z: Int, x: Int, y: Int) -> Data? {
        guard let stored = storedTile(z: z, x: x, y: y) else { return nil }
        return try? PMTiles.decompress(stored, header.tileCompression)
    }

    /// The tile runs whose IDs fall in `ids`, in order, at most `limit` of them: only tiles the
    /// pack has, read from its directories (leaves as needed), so walking a sparse pack costs
    /// what it holds rather than its bounding box. A run that starts before `ids` but reaches
    /// into it is included.
    func entries(in ids: Range<UInt64>, limit: Int) -> [PMTiles.Entry] {
        var out: [PMTiles.Entry] = []
        collect(root, ids: ids, limit: limit, into: &out, depth: 0)
        return out
    }

    private func collect(_ dir: [PMTiles.Entry], ids: Range<UInt64>, limit: Int, into out: inout [PMTiles.Entry], depth: Int) {
        guard depth < 4, !dir.isEmpty else { return }
        // The last entry starting at or before the range may reach into it.
        var lo = 0
        var hi = dir.count - 1
        var i = 0
        while lo <= hi {
            let mid = (lo + hi) / 2
            if dir[mid].tileID <= ids.lowerBound {
                i = mid
                lo = mid + 1
            } else {
                hi = mid - 1
            }
        }
        while i < dir.count, out.count < limit {
            let e = dir[i]
            if e.tileID >= ids.upperBound { break }
            if e.runLength == 0 {
                if let leaf = leaf(at: e.offset, length: Int(e.length)) {
                    collect(leaf, ids: ids, limit: limit, into: &out, depth: depth + 1)
                }
            } else if e.tileID + UInt64(e.runLength) > ids.lowerBound {
                out.append(e)
            }
            i += 1
        }
    }

    /// A tile's bytes by its directory entry, decompressed.
    func tile(at entry: PMTiles.Entry) -> Data? {
        guard entry.runLength > 0, entry.length > 0, entry.offset < header.dataLength else { return nil }
        let stored = Self.pread(fd, offset: header.dataOffset + entry.offset, length: Int(entry.length))
        return try? PMTiles.decompress(stored, header.tileCompression)
    }

    private func leaf(at offset: UInt64, length: Int) -> [PMTiles.Entry]? {
        lock.lock()
        if let cached = leaves[offset] {
            lock.unlock()
            return cached
        }
        lock.unlock()
        let raw = Self.pread(fd, offset: header.leafOffset + offset, length: length)
        guard let entries = try? PMTiles.decodeDirectory(PMTiles.decompress(raw, header.internalCompression)) else {
            return nil
        }
        lock.lock()
        leaves[offset] = entries
        leafOrder.append(offset)
        if leafOrder.count > 64 { leaves[leafOrder.removeFirst()] = nil }
        lock.unlock()
        return entries
    }

    private static func pread(_ fd: Int32, offset: UInt64, length: Int) -> Data {
        guard length > 0 else { return Data() }
        var data = Data(count: length)
        let read = data.withUnsafeMutableBytes { Darwin.pread(fd, $0.baseAddress, length, off_t(offset)) }
        data.count = max(read, 0)
        return data
    }
}
