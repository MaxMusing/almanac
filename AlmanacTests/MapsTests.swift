import XCTest
import zlib

@testable import Almanac

final class PMTilesTests: XCTestCase {
    func testTileIDsFollowTheSpec() {
        XCTAssertEqual(PMTiles.tileID(z: 0, x: 0, y: 0), 0)
        XCTAssertEqual(PMTiles.tileID(z: 1, x: 0, y: 0), 1)
        XCTAssertEqual(PMTiles.tileID(z: 1, x: 0, y: 1), 2)
        XCTAssertEqual(PMTiles.tileID(z: 1, x: 1, y: 1), 3)
        XCTAssertEqual(PMTiles.tileID(z: 1, x: 1, y: 0), 4)
        XCTAssertEqual(PMTiles.tileID(z: 2, x: 0, y: 0), 5)
        XCTAssertEqual(PMTiles.tileID(z: 12, x: 3423, y: 1763), 19_078_479)
    }

    func testTileRangeCoversBox() {
        let r = PMTiles.tileRange(bbox: [-80.0, 43.3, -78.8, 44.1], z: 10)
        XCTAssertEqual(r.x, 284...287)
        XCTAssertEqual(r.y, 371...375)
        let world = PMTiles.tileRange(bbox: [-180, -85.0511, 180, 85.0511], z: 3)
        XCTAssertEqual(world.x, 0...7)
        XCTAssertEqual(world.y, 0...7)
    }

    func testDirectoryRoundTrip() throws {
        let entries = [
            PMTiles.Entry(tileID: 0, offset: 0, length: 100, runLength: 1),
            PMTiles.Entry(tileID: 1, offset: 100, length: 50, runLength: 3),
            PMTiles.Entry(tileID: 7, offset: 0, length: 100, runLength: 1),
            PMTiles.Entry(tileID: 9, offset: 150, length: 20, runLength: 0),
        ]
        XCTAssertEqual(try PMTiles.decodeDirectory(PMTiles.encodeDirectory(entries)), entries)
    }

    func testFindHandlesRunsAndGaps() {
        let entries = [
            PMTiles.Entry(tileID: 1, offset: 0, length: 10, runLength: 3),
            PMTiles.Entry(tileID: 10, offset: 10, length: 10, runLength: 1),
        ]
        XCTAssertNil(PMTiles.find(0, in: entries))
        XCTAssertEqual(PMTiles.find(3, in: entries)?.offset, 0)
        XCTAssertNil(PMTiles.find(4, in: entries))
        XCTAssertEqual(PMTiles.find(10, in: entries)?.offset, 10)
        XCTAssertNil(PMTiles.find(11, in: entries))
    }

    func testLargeDirectoriesSplitIntoLeaves() throws {
        let entries = (0..<20_000).map {
            PMTiles.Entry(tileID: UInt64($0 * 2), offset: UInt64($0 * 37), length: 37, runLength: 1)
        }
        let (root, leaves) = PMTiles.buildDirectories(entries)
        XCTAssertLessThanOrEqual(root.count, PMTiles.rootLimit - PMTiles.headerLength)
        XCTAssertFalse(leaves.isEmpty)
        let rootEntries = try PMTiles.decodeDirectory(root)
        XCTAssertTrue(rootEntries.allSatisfy { $0.runLength == 0 })
        let leaf = try XCTUnwrap(PMTiles.find(31_000, in: rootEntries))
        let start = Int(leaf.offset)
        let leafEntries = try PMTiles.decodeDirectory(leaves.subdata(in: start..<start + Int(leaf.length)))
        XCTAssertEqual(PMTiles.find(31_000, in: leafEntries)?.offset, 15_500 * 37)
    }

    func testHeaderRoundTrip() throws {
        var h = PMTiles.Header()
        h.rootOffset = 127
        h.rootLength = 300
        h.dataOffset = 9000
        h.dataLength = 123_456_789_012
        h.addressedTiles = 42
        h.minZoom = 0
        h.maxZoom = 15
        h.minLon = -80
        h.minLat = 43.3
        h.maxLon = -78.8
        h.maxLat = 44.1
        h.centerZoom = 9
        h.centerLon = -79.4
        h.centerLat = 43.7
        XCTAssertEqual(try PMTiles.Header(h.encoded()), h)
    }

    func testGunzipChecksData() throws {
        let text = Data(String(repeating: "Almanac offline map ", count: 200).utf8)
        let packed = try gzip(text)
        XCTAssertEqual(try PMTiles.gunzip(packed), text)
        var broken = packed
        broken[broken.count - 6] ^= 0xFF
        XCTAssertThrowsError(try PMTiles.gunzip(broken))
    }

    /// Writes a one-tile pack and reads it back through the reader, the tile decoder and
    /// the place index.
    @MainActor
    func testReaderDecoderAndGazetteer() async throws {
        let tile = MVT.tile(layers: [
            MVT.layer(
                name: "places",
                features: [
                    (["name": .string("Toronto"), "kind": .string("locality"), "population": .int(2_700_000)], 1024, 1500),
                    (["name": .string("Montréal"), "kind": .string("locality"), "population": .int(1_700_000)], 1200, 1450),
                ]),
            MVT.layer(name: "roads", features: [(["name": .string("Queen Street")], 10, 10)]),
        ])
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("almanac-test-\(UUID()).pmtiles")
        defer { try? FileManager.default.removeItem(at: url) }
        try writePack(tile: try gzip(tile), to: url)

        let reader = try PMTilesReader(url: url)
        XCTAssertEqual(reader.header.maxZoom, 0)
        XCTAssertEqual(reader.tile(z: 0, x: 0, y: 0), tile)
        XCTAssertNil(reader.tile(z: 1, x: 0, y: 0))

        let layers = VectorTile.decode(tile, layers: ["places"])
        XCTAssertEqual(layers.map(\.name), ["places"])
        XCTAssertEqual(layers[0].features.count, 2)
        XCTAssertEqual(layers[0].features[0].properties["name"]?.string, "Toronto")
        XCTAssertEqual(layers[0].features[0].properties["population"]?.number, 2_700_000)
        XCTAssertEqual(layers[0].features[0].anchor?.x, 1024)

        let pack = MapPack(
            id: "test", name: "Test", file: url, bytes: Int64(reader.fileSize), bounds: [-180, -85, 180, 85],
            minZoom: 0, maxZoom: 0, isOverview: true)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("almanac-places-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let gazetteer = Gazetteer(folder: folder)
        gazetteer.index(packs: [pack], readers: [pack.id: reader])
        await gazetteer.indexed()
        let toron = await gazetteer.search("toron")
        let toronto = try XCTUnwrap(toron.first)
        XCTAssertEqual(toronto.name, "Toronto")
        XCTAssertEqual(toronto.kindLabel, "City")
        XCTAssertEqual(toronto.lon, -90, accuracy: 0.01)
        let montreal = await gazetteer.search("montreal")
        XCTAssertEqual(montreal.first?.name, "Montréal")
        let queen = await gazetteer.search("queen")
        XCTAssertTrue(queen.isEmpty)
    }

    func testBundledCatalogHasMapPacks() throws {
        let catalog = CatalogStore.bundled()
        let maps = catalog.library.filter { $0.source == "pmtiles" }
        XCTAssertTrue(maps.contains { $0.map?.overview == true })
        XCTAssertTrue(maps.contains { $0.id == "map-ontario" })
        for item in maps {
            let map = try XCTUnwrap(item.map)
            // Hosted whole files: no range extracts from a source build that rotates out.
            XCTAssertNil(map.extract, item.id)
            XCTAssertTrue(map.url.hasPrefix("https://github.com/MaxMusing/almanac/releases/download/"), item.id)
            XCTAssertTrue(map.url.hasSuffix("/\(item.id).pmtiles"), item.id)
            XCTAssertEqual(map.sha256?.count, 64, item.id)
            XCTAssertNotNil(map.recipe, item.id)
            let bytes = try XCTUnwrap(item.bytes, item.id)
            XCTAssertGreaterThan(bytes, 0)
            XCTAssertLessThan(bytes, 1_950_000_000, "\(item.id) is too big for a release asset")
        }
        XCTAssertFalse(catalog.mapAssets?.files.isEmpty ?? true)
    }

    // MARK: Helpers

    private func writePack(tile: Data, to url: URL) throws {
        let root = PMTiles.encodeDirectory([PMTiles.Entry(tileID: 0, offset: 0, length: UInt32(tile.count), runLength: 1)])
        var h = PMTiles.Header()
        h.rootOffset = UInt64(PMTiles.headerLength)
        h.rootLength = UInt64(root.count)
        h.metadataOffset = h.rootOffset + h.rootLength
        h.leafOffset = h.metadataOffset
        h.dataOffset = h.metadataOffset
        h.dataLength = UInt64(tile.count)
        h.addressedTiles = 1
        h.tileEntries = 1
        h.tileContents = 1
        h.internalCompression = .none
        h.tileCompression = .gzip
        var file = h.encoded()
        file.append(root)
        file.append(tile)
        try file.write(to: url)
    }

    private func gzip(_ data: Data) throws -> Data {
        var stream = z_stream()
        guard deflateInit2_(&stream, 6, Z_DEFLATED, 31, 8, Z_DEFAULT_STRATEGY, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK
        else { throw PMTiles.Failure.notPMTiles }
        defer { deflateEnd(&stream) }
        var input = [UInt8](data)
        var output = [UInt8](repeating: 0, count: data.count + 1024)
        let produced: Int = input.withUnsafeMutableBufferPointer { inBuf in
            output.withUnsafeMutableBufferPointer { outBuf in
                stream.next_in = inBuf.baseAddress
                stream.avail_in = uInt(inBuf.count)
                stream.next_out = outBuf.baseAddress
                stream.avail_out = uInt(outBuf.count)
                deflate(&stream, Z_FINISH)
                return outBuf.count - Int(stream.avail_out)
            }
        }
        return Data(output.prefix(produced))
    }
}

/// A tiny Mapbox Vector Tile writer for tests: point features only.
private enum MVT {
    enum Value { case string(String), int(Int64) }

    static func tile(layers: [Data]) -> Data {
        var out = Data()
        for layer in layers { bytes(3, layer, into: &out) }
        return out
    }

    static func layer(name: String, features: [([String: Value], Int, Int)]) -> Data {
        var keys: [String] = []
        var values: [String] = []
        var encodedValues: [Data] = []
        var out = Data()
        varint(15, 2, into: &out)
        bytes(1, Data(name.utf8), into: &out)
        for (props, x, y) in features {
            var tags: [UInt64] = []
            for (k, v) in props.sorted(by: { $0.key < $1.key }) {
                if !keys.contains(k) { keys.append(k) }
                let id: String
                var value = Data()
                switch v {
                case .string(let s):
                    id = "s:" + s
                    bytes(1, Data(s.utf8), into: &value)
                case .int(let i):
                    id = "i:\(i)"
                    varint(4, UInt64(bitPattern: i), into: &value)
                }
                if !values.contains(id) {
                    values.append(id)
                    encodedValues.append(value)
                }
                tags += [UInt64(keys.firstIndex(of: k)!), UInt64(values.firstIndex(of: id)!)]
            }
            var feature = Data()
            bytes(2, packed(tags), into: &feature)
            varint(3, 1, into: &feature)
            bytes(4, packed([9, zigzag(x), zigzag(y)]), into: &feature)
            bytes(2, feature, into: &out)
        }
        for k in keys { bytes(3, Data(k.utf8), into: &out) }
        for v in encodedValues { bytes(4, v, into: &out) }
        varint(5, 4096, into: &out)
        return out
    }

    private static func zigzag(_ v: Int) -> UInt64 { UInt64(bitPattern: Int64((v << 1) ^ (v >> 63))) }

    private static func packed(_ values: [UInt64]) -> Data {
        var out = Data()
        for v in values { raw(v, into: &out) }
        return out
    }

    private static func raw(_ value: UInt64, into out: inout Data) {
        var v = value
        while v >= 0x80 {
            out.append(UInt8(v & 0x7F) | 0x80)
            v >>= 7
        }
        out.append(UInt8(v))
    }

    private static func varint(_ field: UInt64, _ value: UInt64, into out: inout Data) {
        raw(field << 3, into: &out)
        raw(value, into: &out)
    }

    private static func bytes(_ field: UInt64, _ data: Data, into out: inout Data) {
        raw(field << 3 | 2, into: &out)
        raw(UInt64(data.count), into: &out)
        out.append(data)
    }
}

@MainActor
final class LibraryBrowserTests: XCTestCase {
    func testHistoryAndSearchRoutes() {
        let browser = LibraryBrowser()
        browser.resetForTour()
        XCTAssertEqual(browser.route, .home)
        XCTAssertFalse(browser.canGoBack)

        browser.search("w")
        XCTAssertEqual(browser.route, .search("w"))
        browser.search("water")
        XCTAssertEqual(browser.route, .search("water"))
        XCTAssertTrue(browser.canGoBack)

        browser.search("")
        XCTAssertEqual(browser.route, .home)
        XCTAssertTrue(browser.canGoForward)

        let file = LibraryRoute.myFile(ArticleRef(archiveID: "myfiles", path: "lease#p1", title: "Lease"))
        browser.open(file)
        XCTAssertEqual(browser.route, file)
        XCTAssertFalse(browser.canGoForward, "opening a screen drops the forward history")
        browser.back()
        XCTAssertEqual(browser.route, .home)
        browser.forward()
        XCTAssertEqual(browser.route, file)
    }
}

final class MapSchemeHandlerTests: XCTestCase {
    func testPathSegmentsCantLeaveTheirFolder() {
        for good in ["map.html", "Noto Sans Regular", "0-255.pbf", "light@2x.json", "..hidden", "a..b"] {
            XCTAssertTrue(MapSchemeHandler.isSafeSegment(good), good)
        }
        for bad in ["", ".", "..", "../maps", "a/b", "/etc", "fonts\u{0}.pbf", "\u{0}"] {
            XCTAssertFalse(MapSchemeHandler.isSafeSegment(bad), bad)
        }
        // Segments are percent-decoded before they're checked, so escapes can't sneak past.
        XCTAssertFalse(MapSchemeHandler.isSafeSegment("%2E%2E".removingPercentEncoding!))
        XCTAssertFalse(MapSchemeHandler.isSafeSegment("..%2F..%2Fdata".removingPercentEncoding!))
    }
}
