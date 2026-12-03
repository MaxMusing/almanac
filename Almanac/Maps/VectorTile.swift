import Foundation

/// Just enough of the Mapbox Vector Tile format to read named features for place search.
/// https://github.com/mapbox/vector-tile-spec/tree/master/2.1
enum VectorTile {
    enum GeometryType: Int { case unknown = 0, point = 1, line = 2, polygon = 3 }

    enum Value: Equatable {
        case string(String), double(Double), int(Int64), bool(Bool)

        var string: String? {
            if case .string(let s) = self { return s }
            return nil
        }

        var number: Double? {
            switch self {
            case .double(let d): d
            case .int(let i): Double(i)
            default: nil
            }
        }
    }

    struct Feature {
        var type: GeometryType
        var properties: [String: Value]
        /// The first point of the geometry, in tile coordinates (0...extent).
        var anchor: (x: Double, y: Double)?
        /// The middle of the geometry's bounding box, for lines and areas.
        var center: (x: Double, y: Double)?
        /// The geometry's bounding box, in tile coordinates (may reach into the tile's buffer).
        var bounds: (minX: Double, minY: Double, maxX: Double, maxY: Double)? = nil
    }

    struct Layer {
        var name: String
        var extent: Double
        var features: [Feature]
    }

    /// Decodes the named layers; others are skipped without being parsed. With `properties`,
    /// features keep only those keys (Protomaps labels carry dozens of `name:xx`).
    static func decode(_ data: Data, layers wanted: Set<String>? = nil, properties: Set<String>? = nil) -> [Layer] {
        var out: [Layer] = []
        var tile = Protobuf(data)
        while let (field, wire) = tile.nextKey() {
            if field == 3, wire == 2, let message = tile.message() {
                if let layer = decodeLayer(message, wanted: wanted, properties: properties) { out.append(layer) }
            } else {
                tile.skip(wire)
            }
        }
        return out
    }

    /// Layers and features are read in place, without copying their bytes; a layer that isn't
    /// wanted stops being read once its name is known (writers put it first).
    private static func decodeLayer(_ message: Protobuf, wanted: Set<String>?, properties: Set<String>?) -> Layer? {
        var p = message
        var name = ""
        var extent = 4096.0
        var keys: [String] = []
        var values: [Protobuf] = []
        var rawFeatures: [Protobuf] = []
        while let (field, wire) = p.nextKey() {
            switch (field, wire) {
            case (1, 2):
                name = p.string() ?? ""
                if let wanted, !wanted.contains(name) { return nil }
            case (2, 2): if let f = p.message() { rawFeatures.append(f) }
            case (3, 2): keys.append(p.string() ?? "")
            case (4, 2): if let v = p.message() { values.append(v) }
            case (5, 0): extent = Double(p.varint() ?? 4096)
            default: p.skip(wire)
            }
        }
        if let wanted, !wanted.contains(name) { return nil }
        let keep = keys.map { properties?.contains($0) ?? true }
        let features = rawFeatures.compactMap { decodeFeature($0, keys: keys, keep: keep, values: values) }
        return Layer(name: name, extent: extent, features: features)
    }

    private static func decodeValue(_ message: Protobuf) -> Value {
        var p = message
        while let (field, wire) = p.nextKey() {
            switch (field, wire) {
            case (1, 2): return .string(p.string() ?? "")
            case (2, 5): return .double(Double(Float(bitPattern: p.fixed32() ?? 0)))
            case (3, 1): return .double(Double(bitPattern: p.fixed64() ?? 0))
            case (4, 0): return .int(Int64(bitPattern: p.varint() ?? 0))
            case (5, 0): return .int(Int64(p.varint() ?? 0))
            case (6, 0): return .int(Protobuf.zigzag(p.varint() ?? 0))
            case (7, 0): return .bool((p.varint() ?? 0) != 0)
            default: p.skip(wire)
            }
        }
        return .string("")
    }

    /// Values are decoded only for the keys kept.
    private static func decodeFeature(_ message: Protobuf, keys: [String], keep: [Bool], values: [Protobuf]) -> Feature? {
        var p = message
        var tags: [UInt64] = []
        var type = GeometryType.unknown
        var geometry: [UInt64] = []
        while let (field, wire) = p.nextKey() {
            switch (field, wire) {
            case (2, 2): tags = p.packed()
            case (3, 0): type = GeometryType(rawValue: Int(p.varint() ?? 0)) ?? .unknown
            case (4, 2): geometry = p.packed()
            default: p.skip(wire)
            }
        }
        var props: [String: Value] = [:]
        var i = 0
        while i + 1 < tags.count {
            let k = Int(tags[i])
            let v = Int(tags[i + 1])
            if k < keys.count, v < values.count, keep[k] { props[keys[k]] = decodeValue(values[v]) }
            i += 2
        }
        // Walk the geometry commands for the first point and the bounding box.
        var x: Int64 = 0
        var y: Int64 = 0
        var anchor: (Double, Double)?
        var minX = Int64.max
        var minY = Int64.max
        var maxX = Int64.min
        var maxY = Int64.min
        var g = 0
        while g < geometry.count {
            let command = geometry[g] & 0x7
            let count = Int(geometry[g] >> 3)
            g += 1
            if command == 1 || command == 2 {
                for _ in 0..<count {
                    guard g + 1 < geometry.count else { break }
                    x &+= Protobuf.zigzag(geometry[g])
                    y &+= Protobuf.zigzag(geometry[g + 1])
                    g += 2
                    if anchor == nil { anchor = (Double(x), Double(y)) }
                    minX = min(minX, x)
                    minY = min(minY, y)
                    maxX = max(maxX, x)
                    maxY = max(maxY, y)
                }
            }
        }
        guard anchor != nil else { return Feature(type: type, properties: props, anchor: nil, center: nil) }
        let center = ((Double(minX) + Double(maxX)) / 2, (Double(minY) + Double(maxY)) / 2)
        let bounds = (Double(minX), Double(minY), Double(maxX), Double(maxY))
        return Feature(type: type, properties: props, anchor: anchor, center: center, bounds: bounds)
    }
}

/// A minimal protobuf wire-format reader. Nested messages share the buffer (`message()`), so
/// reading a tile copies it once.
struct Protobuf {
    private let buf: [UInt8]
    private var i = 0
    private var end: Int

    init(_ data: Data) {
        buf = [UInt8](data)
        end = buf.count
    }

    private init(buf: [UInt8], start: Int, end: Int) {
        self.buf = buf
        i = start
        self.end = end
    }

    static func zigzag(_ v: UInt64) -> Int64 { Int64(bitPattern: v >> 1) ^ -Int64(bitPattern: v & 1) }

    mutating func nextKey() -> (field: Int, wire: Int)? {
        guard i < end, let key = varint() else { return nil }
        return (Int(key >> 3), Int(key & 0x7))
    }

    mutating func varint() -> UInt64? {
        var value: UInt64 = 0
        var shift: UInt64 = 0
        while i < end, shift < 64 {
            let b = buf[i]
            i += 1
            value |= UInt64(b & 0x7F) << shift
            if b & 0x80 == 0 { return value }
            shift += 7
        }
        return nil
    }

    /// The length of a length-delimited field, if it fits in what's left.
    private mutating func length() -> Int? {
        guard let n = varint(), n <= UInt64(end - i) else {
            i = end
            return nil
        }
        return Int(n)
    }

    mutating func bytes() -> Data? {
        guard let n = length() else { return nil }
        let out = Data(buf[i..<(i + n)])
        i += n
        return out
    }

    /// A length-delimited field as a reader of its own, over the same bytes.
    mutating func message() -> Protobuf? {
        guard let n = length() else { return nil }
        let sub = Protobuf(buf: buf, start: i, end: i + n)
        i += n
        return sub
    }

    mutating func string() -> String? {
        guard let n = length() else { return nil }
        let out = String(decoding: buf[i..<(i + n)], as: UTF8.self)
        i += n
        return out
    }

    mutating func packed() -> [UInt64] {
        guard let n = length() else { return [] }
        let stop = i + n
        var out: [UInt64] = []
        out.reserveCapacity(n)
        while i < stop, let v = varint() { out.append(v) }
        i = stop
        return out
    }

    mutating func fixed32() -> UInt32? {
        guard i + 4 <= end else { return nil }
        let v = (0..<4).reduce(UInt32(0)) { $0 | UInt32(buf[i + $1]) << (8 * UInt32($1)) }
        i += 4
        return v
    }

    mutating func fixed64() -> UInt64? {
        guard i + 8 <= end else { return nil }
        let v = (0..<8).reduce(UInt64(0)) { $0 | UInt64(buf[i + $1]) << (8 * UInt64($1)) }
        i += 8
        return v
    }

    mutating func skip(_ wire: Int) {
        switch wire {
        case 0: _ = varint()
        case 1: i = min(i + 8, end)
        case 2:
            if let n = length() { i += n }
        case 5: i = min(i + 4, end)
        default: i = end
        }
    }
}
