import XCTest

@testable import Almanac

final class ModelInstallTests: XCTestCase {
    /// An entry with only the weights downloads fine and then can't load ("Error reading
    /// 'config.json'") or answer ("This tokenizer does not have a chat template").
    func testEveryModelListsWhatALoadNeeds() {
        for model in CatalogStore.bundled().models where model.engine == "mlx" {
            let paths = Set(model.files.map(\.path))
            for required in ["config.json", "tokenizer.json", "tokenizer_config.json", "chat_template.jinja"] {
                XCTAssertTrue(paths.contains(required), "\(model.id) lacks \(required)")
            }
            let shards = paths.filter { $0.hasSuffix(".safetensors") }
            XCTAssertFalse(shards.isEmpty, model.id)
            if shards.count > 1 { XCTAssertTrue(paths.contains("model.safetensors.index.json"), model.id) }
            for file in model.files {
                XCTAssertEqual(file.sha256?.count, 64, "\(model.id) \(file.path) needs a sha256")
                XCTAssertNotNil(file.bytes, "\(model.id) \(file.path) needs bytes")
            }
            XCTAssertEqual(model.files.reduce(0) { $0 + ($1.bytes ?? 0) }, model.bytes, model.id)
        }
    }

    func testMissingFilesFindsAbsentAndWrongSizeFiles() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let elsewhere = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: dir)
            try? FileManager.default.removeItem(at: elsewhere)
        }
        let model = CatalogModel(
            id: "m", name: "M", engine: "mlx", recommendedFor: [16], bytes: 10,
            hf: .init(repo: "r", revision: "abc"),
            files: [
                CatalogFile(path: "weights.safetensors", bytes: 4),
                CatalogFile(path: "config.json", bytes: 2),
                CatalogFile(path: "tokenizer.json", bytes: 3),
                CatalogFile(path: "chat_template.jinja", bytes: 1),
            ])
        // Weights linked from another folder, as a test install might; a short config; no tokenizer.
        try Data("1234".utf8).write(to: elsewhere.appendingPathComponent("weights.safetensors"))
        try FileManager.default.createSymbolicLink(
            at: dir.appendingPathComponent("weights.safetensors"),
            withDestinationURL: elsewhere.appendingPathComponent("weights.safetensors"))
        try Data("{".utf8).write(to: dir.appendingPathComponent("config.json"))
        try Data("x".utf8).write(to: dir.appendingPathComponent("chat_template.jinja"))

        XCTAssertEqual(model.missingFiles(in: dir).map(\.path), ["config.json", "tokenizer.json"])

        try Data("{}".utf8).write(to: dir.appendingPathComponent("config.json"))
        try Data("abc".utf8).write(to: dir.appendingPathComponent("tokenizer.json"))
        XCTAssertTrue(model.missingFiles(in: dir).isEmpty)
    }
}
