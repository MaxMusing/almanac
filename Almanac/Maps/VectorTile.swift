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
    }

    struct Layer {
        var name: String
        var extent: Double
        var features: [Feature]
    }

    /// Decodes the named layers; others are skipped without being parsed.
    static func decode(_ data: Data, layers wanted: Set<String>? = nil) -> [Layer] {
        var out: [Layer] = []
        var tile = Protobuf(data)
        while let (field, wire) = tile.nextKey() {
            if field == 3, wire == 2, let bytes = tile.bytes() {
                if let layer = decodeLayer(bytes, wanted: wanted) { out.append(layer) }
            } else {
                tile.skip(wire)
            }
        }
        return out
    }

    private static func decodeLayer(_ data: Data, wanted: Set<String>?) -> Layer? {
        var p = Protobuf(data)
        var name = ""
        var extent = 4096.0
        var keys: [String] = []
        var values: [Value] = []
        var rawFeatures: [Data] = []
        while let (field, wire) = p.nextKey() {
            switch (field, wire) {
            case (1, 2): name = p.string() ?? ""
            case (2, 2): if let b = p.bytes() { rawFeatures.append(b) }
            case (3, 2): keys.append(p.string() ?? "")
            case (4, 2): values.append(p.bytes().map(decodeValue) ?? .string(""))
            case (5, 0): extent = Double(p.varint() ?? 4096)
            default: p.skip(wire)
            }
        }
        if let wanted, !wanted.contains(name) { return nil }
        let features = rawFeatures.compactMap { decodeFeature($0, keys: keys, values: values) }
        return Layer(name: name, extent: extent, features: features)
    }

    private static func decodeValue(_ data: Data) -> Value {
        var p = Protobuf(data)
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

    private static func decodeFeature(_ data: Data, keys: [String], values: [Value]) -> Feature? {
        var p = Protobuf(data)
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
            if k < keys.count, v < values.count { props[keys[k]] = values[v] }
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
                    x += Protobuf.zigzag(geometry[g])
                    y += Protobuf.zigzag(geometry[g + 1])
                    g += 2
                    if anchor == nil { anchor = (Double(x), Double(y)) }
                    minX = min(minX, x)
                    minY = min(minY, y)
                    maxX = max(maxX, x)
                    maxY = max(maxY, y)
                }
            }
        }
        let center = anchor == nil ? nil : (Double(minX + maxX) / 2, Double(minY + maxY) / 2)
        return Feature(type: type, properties: props, anchor: anchor, center: center)
    }
}

/// A minimal protobuf wire-format reader.
struct Protobuf {
    private let buf: [UInt8]
    private var i = 0

    init(_ data: Data) { buf = [UInt8](data) }

    static func zigzag(_ v: UInt64) -> Int64 { Int64(bitPattern: v >> 1) ^ -Int64(bitPattern: v & 1) }

    mutating func nextKey() -> (field: Int, wire: Int)? {
        guard i < buf.count, let key = varint() else { return nil }
        return (Int(key >> 3), Int(key & 0x7))
    }

    mutating func varint() -> UInt64? {
        var value: UInt64 = 0
        var shift: UInt64 = 0
        while i < buf.count, shift < 64 {
            let b = buf[i]
            i += 1
            value |= UInt64(b & 0x7F) << shift
            if b & 0x80 == 0 { return value }
            shift += 7
        }
        return nil
    }

    mutating func bytes() -> Data? {
        guard let n = varint(), i + Int(n) <= buf.count else {
            i = buf.count
            return nil
        }
        let out = Data(buf[i..<(i + Int(n))])
        i += Int(n)
        return out
    }

    mutating func string() -> String? { bytes().map { String(decoding: $0, as: UTF8.self) } }

    mutating func packed() -> [UInt64] {
        guard let n = varint() else { return [] }
        let end = min(i + Int(n), buf.count)
        var out: [UInt64] = []
        while i < end, let v = varint() { out.append(v) }
        i = end
        return out
    }

    mutating func fixed32() -> UInt32? {
        guard i + 4 <= buf.count else { return nil }
        let v = (0..<4).reduce(UInt32(0)) { $0 | UInt32(buf[i + $1]) << (8 * UInt32($1)) }
        i += 4
        return v
    }

    mutating func fixed64() -> UInt64? {
        guard i + 8 <= buf.count else { return nil }
        let v = (0..<8).reduce(UInt64(0)) { $0 | UInt64(buf[i + $1]) << (8 * UInt64($1)) }
        i += 8
        return v
    }

    mutating func skip(_ wire: Int) {
        switch wire {
        case 0: _ = varint()
        case 1: i += 8
        case 2: _ = bytes()
        case 5: i += 4
        default: i = buf.count
        }
    }
}
