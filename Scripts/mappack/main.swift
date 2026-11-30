// Plans or builds an Almanac map pack exactly as the app does, to fill in catalog.json.
//
//   Scripts/mappack.sh plan    <source-url> <west,south,east,north> <maxzoom>
//   Scripts/mappack.sh extract <source-url> <west,south,east,north> <maxzoom> <out.pmtiles>
import CryptoKit
import Foundation

let args = CommandLine.arguments
guard args.count >= 5, let maxzoom = Int(args[4]), let url = URL(string: args[2]) else {
    FileHandle.standardError.write(Data("usage: mappack plan|extract <url> <w,s,e,n> <maxzoom> [out]\n".utf8))
    exit(2)
}
let bbox = args[3].split(separator: ",").compactMap { Double($0) }
guard bbox.count == 4 else { exit(2) }

let extractor = PMTilesExtractor(source: url, extract: MapExtract(bbox: bbox, maxzoom: maxzoom))
let started = Date()
let plan = try await extractor.plan()
print("bytes \(plan.totalBytes)")
print("indexSha256 \(plan.indexSHA256)")
print("tiles \(plan.header.addressedTiles) entries \(plan.header.tileEntries) contents \(plan.header.tileContents)")
print("requests \(plan.chunks.count) planned in \(Int(Date().timeIntervalSince(started)))s")

if args[1] == "extract", args.count >= 6 {
    let out = URL(fileURLWithPath: args[5])
    let journal = URL(fileURLWithPath: args[5] + ".journal")
    let total = plan.dataBytes
    let last = UnsafeMutablePointer<Int>.allocate(capacity: 1)
    last.pointee = -1
    try await extractor.run(plan, output: out, journal: journal) { written in
        let pct = total > 0 ? Int(written * 100 / total) : 100
        if pct != last.pointee, pct % 5 == 0 {
            last.pointee = pct
            print("  \(pct)%")
        }
    }
    try? FileManager.default.removeItem(at: journal)
    let handle = try FileHandle(forReadingFrom: out)
    var hasher = SHA256()
    while let chunk = try handle.read(upToCount: 8 << 20), !chunk.isEmpty { hasher.update(data: chunk) }
    print("sha256 \(hasher.finalize().map { String(format: "%02x", $0) }.joined())")
    print("done in \(Int(Date().timeIntervalSince(started)))s")
}
