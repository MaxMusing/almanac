import CryptoKit
import Foundation

/// The part of a remote PMTiles build that a map pack holds.
struct MapExtract: Codable, Hashable, Sendable {
    /// West, south, east, north in degrees.
    var bbox: [Double]
    var maxzoom: Int
    var minzoom: Int?
}

/// Builds a map pack from a pinned remote PMTiles build with HTTP range requests: only the
/// directories and tiles inside the pack's area and zooms are downloaded. The output is
/// deterministic for a given build and extract, so the catalog can pin its size and checksums.
struct PMTilesExtractor: Sendable {
    let source: URL
    let extract: MapExtract
    /// The build's size and ETag from the catalog; a different build is refused.
    var sourceBytes: Int64?
    var etag: String?
    var session: URLSession = .shared
    var concurrency = 6

    enum Failure: Error, LocalizedError {
        case sourceChanged
        case badResponse(Int)
        case shortRead
        var errorDescription: String? {
            switch self {
            case .sourceChanged: "The map source changed. Update Almanac to get the current map."
            case .badResponse(let code): "The map server answered \(code)."
            case .shortRead: "The map download was cut short."
            }
        }
    }

    /// One tile blob to copy from the source to the output.
    struct Copy: Sendable {
        var source: UInt64
        var length: UInt32
        var destination: UInt64
    }

    /// One range request covering several copies.
    struct Chunk: Sendable {
        var start: UInt64
        var end: UInt64
        var copies: Range<Int>
    }

    struct Plan: Sendable {
        var index: Data
        var header: PMTiles.Header
        var copies: [Copy]
        var chunks: [Chunk]
        var tileCompression: PMTiles.Compression
        /// Where tile data starts in the source build; copy sources are relative to it.
        var sourceDataOffset: UInt64
        var totalBytes: Int64 { Int64(header.dataOffset + header.dataLength) }
        var dataBytes: Int64 { Int64(header.dataLength) }
        var indexSHA256: String { SHA256.hash(data: index).map { String(format: "%02x", $0) }.joined() }
    }

    // MARK: Planning

    func plan() async throws -> Plan {
        let head = try await fetch(0, UInt64(PMTiles.rootLimit), checkIdentity: true)
        let src = try PMTiles.Header(head)
        let rootRaw = head.subdata(in: Int(src.rootOffset)..<Int(src.rootOffset + src.rootLength))
        let root = try PMTiles.decodeDirectory(PMTiles.decompress(rootRaw, src.internalCompression))

        var wanted: [UInt64] = []
        let maxZoom = min(extract.maxzoom, Int(src.maxZoom))
        let minZoom = max(extract.minzoom ?? 0, Int(src.minZoom))
        for z in minZoom...maxZoom {
            let r = PMTiles.tileRange(bbox: extract.bbox, z: z)
            wanted.reserveCapacity(wanted.count + r.x.count * r.y.count)
            for x in r.x { for y in r.y { wanted.append(PMTiles.tileID(z: z, x: x, y: y)) } }
        }
        wanted.sort()

        let found = try await resolve(wanted[...], in: root, leafBase: src.leafOffset, compression: src.internalCompression)

        // Output blobs in order of first use; tiles sharing a blob (ocean, say) share it again.
        var copies: [Copy] = []
        var destinationFor: [UInt64: UInt64] = [:]
        var entries: [PMTiles.Entry] = []
        var dataLength: UInt64 = 0
        for tile in found {
            let dest: UInt64
            if let known = destinationFor[tile.offset] {
                dest = known
            } else {
                dest = dataLength
                destinationFor[tile.offset] = dest
                copies.append(Copy(source: tile.offset, length: tile.length, destination: dest))
                dataLength += UInt64(tile.length)
            }
            if var last = entries.last, last.offset == dest, last.tileID + UInt64(last.runLength) == tile.id {
                last.runLength += 1
                entries[entries.count - 1] = last
            } else {
                entries.append(PMTiles.Entry(tileID: tile.id, offset: dest, length: tile.length, runLength: 1))
            }
        }

        let metaRaw = try await fetch(src.metadataOffset, src.metadataLength)
        let metadata = try PMTiles.decompress(metaRaw, src.internalCompression)
        let dirs = PMTiles.buildDirectories(entries)

        var out = PMTiles.Header()
        out.rootOffset = UInt64(PMTiles.headerLength)
        out.rootLength = UInt64(dirs.root.count)
        out.metadataOffset = out.rootOffset + out.rootLength
        out.metadataLength = UInt64(metadata.count)
        out.leafOffset = out.metadataOffset + out.metadataLength
        out.leafLength = UInt64(dirs.leaves.count)
        out.dataOffset = out.leafOffset + out.leafLength
        out.dataLength = dataLength
        out.addressedTiles = UInt64(found.count)
        out.tileEntries = UInt64(entries.count)
        out.tileContents = UInt64(copies.count)
        out.clustered = true
        out.internalCompression = .none
        out.tileCompression = src.tileCompression
        out.tileType = src.tileType
        out.minZoom = UInt8(minZoom)
        out.maxZoom = UInt8(maxZoom)
        out.minLon = max(extract.bbox[0], -180)
        out.minLat = max(extract.bbox[1], -85.0511)
        out.maxLon = min(extract.bbox[2], 180)
        out.maxLat = min(extract.bbox[3], 85.0511)
        out.centerLon = (out.minLon + out.maxLon) / 2
        out.centerLat = (out.minLat + out.maxLat) / 2
        out.centerZoom = UInt8(min(maxZoom, max(minZoom, 6)))

        var index = out.encoded()
        index.append(dirs.root)
        index.append(metadata)
        index.append(dirs.leaves)

        // Range requests in source order; small gaps are read through to save round trips.
        let order = copies.indices.sorted { copies[$0].source < copies[$1].source }
        copies = order.map { copies[$0] }
        var chunks: [Chunk] = []
        var i = 0
        while i < copies.count {
            let start = copies[i].source
            var end = start + UInt64(copies[i].length)
            var j = i + 1
            while j < copies.count {
                let next = copies[j]
                if next.source < end {
                    end = max(end, next.source + UInt64(next.length))
                } else if next.source - end <= 64 * 1024 && next.source + UInt64(next.length) - start <= 8 << 20 {
                    end = next.source + UInt64(next.length)
                } else {
                    break
                }
                j += 1
            }
            chunks.append(Chunk(start: start, end: end, copies: i..<j))
            i = j
        }
        // Sources are relative to the data section; requests need absolute offsets.
        for k in chunks.indices {
            chunks[k].start += src.dataOffset
            chunks[k].end += src.dataOffset
        }
        return Plan(
            index: index, header: out, copies: copies, chunks: chunks, tileCompression: src.tileCompression,
            sourceDataOffset: src.dataOffset)
    }

    private struct Found {
        var id: UInt64
        var offset: UInt64
        var length: UInt32
    }

    /// Looks up sorted tile IDs, fetching the leaf directories they live in.
    private func resolve(
        _ ids: ArraySlice<UInt64>, in dir: [PMTiles.Entry], leafBase: UInt64, compression: PMTiles.Compression,
        depth: Int = 0
    ) async throws -> [Found] {
        guard depth < 4 else { throw PMTiles.Failure.corruptDirectory }
        var found: [Found] = []
        var leafIDs: [UInt64: (entry: PMTiles.Entry, ids: [UInt64])] = [:]
        for id in ids {
            guard let e = PMTiles.find(id, in: dir) else { continue }
            if e.runLength > 0 {
                found.append(Found(id: id, offset: e.offset, length: e.length))
            } else {
                leafIDs[e.offset, default: (e, [])].ids.append(id)
            }
        }
        guard !leafIDs.isEmpty else { return found }

        let leaves = leafIDs.values.sorted { $0.entry.offset < $1.entry.offset }
        // Neighbouring leaves come back in one request.
        var groups: [[Int]] = []
        for (k, leaf) in leaves.enumerated() {
            if let lastIndex = groups.last?.last {
                let last = leaves[lastIndex].entry
                let first = leaves[groups[groups.count - 1][0]].entry
                let gap = leaf.entry.offset - (last.offset + UInt64(last.length))
                if gap <= 256 * 1024, leaf.entry.offset + UInt64(leaf.entry.length) - first.offset <= 16 << 20 {
                    groups[groups.count - 1].append(k)
                    continue
                }
            }
            groups.append([k])
        }
        let fetched = try await withThrowingTaskGroup(of: [(Int, [PMTiles.Entry])].self) { group in
            var results: [Int: [PMTiles.Entry]] = [:]
            var next = 0
            func launch(_ g: [Int]) {
                let first = leaves[g[0]].entry
                let last = leaves[g[g.count - 1]].entry
                let start = leafBase + first.offset
                let end = leafBase + last.offset + UInt64(last.length)
                group.addTask {
                    let data = try await fetch(start, end - start)
                    return try g.map { k in
                        let e = leaves[k].entry
                        let from = Int(leafBase + e.offset - start)
                        let raw = data.subdata(in: from..<(from + Int(e.length)))
                        return (k, try PMTiles.decodeDirectory(PMTiles.decompress(raw, compression)))
                    }
                }
            }
            while next < min(concurrency, groups.count) {
                launch(groups[next])
                next += 1
            }
            for try await batch in group {
                for (k, entries) in batch { results[k] = entries }
                if next < groups.count {
                    launch(groups[next])
                    next += 1
                }
            }
            return results
        }
        for (k, leaf) in leaves.enumerated() {
            guard let entries = fetched[k] else { continue }
            found += try await resolve(
                leaf.ids[...], in: entries, leafBase: leafBase, compression: compression, depth: depth + 1)
        }
        return found.sorted { $0.id < $1.id }
    }

    // MARK: Downloading

    /// Writes the pack to `output`, resuming from `journal` (finished chunk numbers) when present.
    /// `progress` gets tile bytes written so far.
    func run(
        _ plan: Plan, output: URL, journal: URL, progress: @escaping @Sendable (Int64) -> Void
    ) async throws {
        let fm = FileManager.default
        if !fm.fileExists(atPath: output.path) {
            fm.createFile(atPath: output.path, contents: nil)
        }
        let handle = try FileHandle(forWritingTo: output)
        defer { try? handle.close() }
        try handle.truncate(atOffset: UInt64(plan.totalBytes))
        try handle.seek(toOffset: 0)
        try handle.write(contentsOf: plan.index)

        let done = Set(
            ((try? String(contentsOf: journal, encoding: .utf8)) ?? "").split(separator: "\n").compactMap { Int($0) })
        if !fm.fileExists(atPath: journal.path) { fm.createFile(atPath: journal.path, contents: nil) }
        let log = try FileHandle(forWritingTo: journal)
        defer { try? log.close() }
        try log.seekToEnd()

        var written: Int64 = done.reduce(0) { sum, k in
            sum + plan.chunks[k].copies.reduce(0) { $0 + Int64(plan.copies[$1].length) }
        }
        progress(written)
        let pending = plan.chunks.indices.filter { !done.contains($0) }
        let dataOffset = plan.header.dataOffset
        let verify = plan.tileCompression == .gzip

        try await withThrowingTaskGroup(of: (Int, Data).self) { group in
            var next = 0
            func launch(_ k: Int) {
                let chunk = plan.chunks[k]
                group.addTask {
                    try Task.checkCancellation()
                    return (k, try await fetch(chunk.start, chunk.end - chunk.start))
                }
            }
            while next < min(concurrency, pending.count) {
                launch(pending[next])
                next += 1
            }
            for try await (k, data) in group {
                let chunk = plan.chunks[k]
                for c in chunk.copies {
                    let copy = plan.copies[c]
                    let local = Int(plan.sourceDataOffset + copy.source - chunk.start)
                    let blob = data.subdata(in: local..<(local + Int(copy.length)))
                    if verify { _ = try PMTiles.gunzip(blob) }
                    try handle.seek(toOffset: dataOffset + copy.destination)
                    try handle.write(contentsOf: blob)
                    written += Int64(copy.length)
                }
                try log.write(contentsOf: Data("\(k)\n".utf8))
                progress(written)
                if next < pending.count {
                    launch(pending[next])
                    next += 1
                }
            }
        }
        try handle.synchronize()
    }

    // MARK: HTTP

    private func fetch(_ offset: UInt64, _ length: UInt64, checkIdentity: Bool = false) async throws -> Data {
        var request = URLRequest(url: source)
        request.setValue("bytes=\(offset)-\(offset + length - 1)", forHTTPHeaderField: "Range")
        if let etag { request.setValue(etag, forHTTPHeaderField: "If-Match") }
        var lastError: Error = Failure.shortRead
        for attempt in 0..<4 {
            if attempt > 0 { try await Task.sleep(for: .seconds(Double(attempt) * 1.5)) }
            do {
                let (data, response) = try await session.data(for: request)
                guard let http = response as? HTTPURLResponse else { throw Failure.shortRead }
                if http.statusCode == 412 { throw Failure.sourceChanged }
                guard http.statusCode == 206 else { throw Failure.badResponse(http.statusCode) }
                if checkIdentity {
                    let total = (http.value(forHTTPHeaderField: "Content-Range") ?? "").split(separator: "/").last
                        .flatMap { Int64($0) }
                    if let sourceBytes, total != sourceBytes { throw Failure.sourceChanged }
                    if let etag, let got = http.value(forHTTPHeaderField: "ETag"), got != etag { throw Failure.sourceChanged }
                }
                guard UInt64(data.count) == length else { throw Failure.shortRead }
                return data
            } catch let error as Failure {
                if case .sourceChanged = error { throw error }
                lastError = error
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                lastError = error
            }
        }
        throw lastError
    }
}
