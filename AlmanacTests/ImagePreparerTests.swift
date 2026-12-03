import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import XCTest

@testable import Almanac

/// Photos are scaled to the vision token budget, keep their shape, turn the way the camera held
/// them, lose their metadata, and anything odd is refused calmly.
final class ImagePreparerTests: XCTestCase {
    private let spec = ImageInputSpec(factor: 32, maxTokens: 1_280)

    /// A `width`×`height` image: `top` over the upper half, `bottom` over the lower.
    private func makeImage(width: Int, height: Int, top: CGColor? = nil, bottom: CGColor? = nil) -> CGImage {
        let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(bottom ?? CGColor(srgbRed: 0.2, green: 0.5, blue: 0.3, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        if let top {
            // Drawing space starts at the bottom left, so the upper half is the higher y.
            context.setFillColor(top)
            context.fill(CGRect(x: 0, y: height / 2, width: width, height: height - height / 2))
        }
        return context.makeImage()!
    }

    private func encode(_ images: [CGImage], as type: UTType, properties: [CFString: Any] = [:]) -> Data {
        let data = NSMutableData()
        let destination = CGImageDestinationCreateWithData(data, type.identifier as CFString, images.count, nil)!
        for image in images {
            CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        }
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return data as Data
    }

    private func decode(_ data: Data) -> (image: CGImage, properties: [CFString: Any], type: String?) {
        let source = CGImageSourceCreateWithData(data as CFData, nil)!
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] ?? [:]
        return (CGImageSourceCreateImageAtIndex(source, 0, nil)!, properties, CGImageSourceGetType(source) as String?)
    }

    /// The (red, green, blue) of one pixel, row 0 at the top.
    private func pixel(_ image: CGImage, x: Int, y: Int) -> (Int, Int, Int) {
        let width = image.width
        let height = image.height
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        bytes.withUnsafeMutableBytes { buffer in
            let context = CGContext(
                data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        let i = (y * width + x) * 4
        return (Int(bytes[i]), Int(bytes[i + 1]), Int(bytes[i + 2]))
    }

    private func assertFits(_ prepared: ImagePreparer.Prepared, spec: ImageInputSpec, aspect: Double, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertLessThanOrEqual(spec.tokens(width: prepared.width, height: prepared.height), spec.maxTokens, file: file, line: line)
        // Most of the budget is used: it isn't scaled down further than it needs.
        XCTAssertGreaterThan(spec.tokens(width: prepared.width, height: prepared.height), spec.maxTokens * 8 / 10, file: file, line: line)
        XCTAssertEqual(Double(prepared.width) / Double(prepared.height), aspect, accuracy: aspect * 0.02, file: file, line: line)
        let decoded = decode(prepared.data)
        XCTAssertEqual(decoded.image.width, prepared.width, file: file, line: line)
        XCTAssertEqual(decoded.image.height, prepared.height, file: file, line: line)
        XCTAssertEqual(decoded.type, UTType.jpeg.identifier, file: file, line: line)
    }

    // MARK: Size

    func testLargePhotoFitsTheBudgetAndKeepsItsShape() throws {
        let data = encode([makeImage(width: 4_000, height: 3_000)], as: .jpeg)
        assertFits(try ImagePreparer.prepare(data: data, spec: spec), spec: spec, aspect: 4.0 / 3.0)
    }

    func testSixteenGBMacsGetTheSmallerBudget() throws {
        let small = ImageInputSpec(maxTokens: ImageInputSpec.maxTokens(physicalMemory: 16 << 30))
        let data = encode([makeImage(width: 3_000, height: 4_000)], as: .png)
        assertFits(try ImagePreparer.prepare(data: data, spec: small), spec: small, aspect: 3.0 / 4.0)
    }

    func testPanoramaFitsTheBudgetAndKeepsItsShape() throws {
        let data = encode([makeImage(width: 9_000, height: 450)], as: .png)
        assertFits(try ImagePreparer.prepare(data: data, spec: spec), spec: spec, aspect: 20)
    }

    func testTallNarrowImageFitsTheBudgetAndKeepsItsShape() throws {
        let data = encode([makeImage(width: 300, height: 7_500)], as: .png)
        assertFits(try ImagePreparer.prepare(data: data, spec: spec), spec: spec, aspect: 300.0 / 7_500.0)
    }

    func testSmallImagesAreNeverScaledUp() throws {
        let prepared = try ImagePreparer.prepare(data: encode([makeImage(width: 120, height: 90)], as: .png), spec: spec)
        XCTAssertEqual([prepared.width, prepared.height], [120, 90])
    }

    func testTargetSize() {
        let fits = ImagePreparer.targetSize(width: 800, height: 600, spec: spec)
        XCTAssertEqual([fits.width, fits.height], [800, 600])
        let target = ImagePreparer.targetSize(width: 12_000, height: 8_000, spec: spec)
        XCTAssertLessThanOrEqual(spec.tokens(width: target.width, height: target.height), 1_280)
        XCTAssertEqual(Double(target.width) / Double(target.height), 1.5, accuracy: 0.01)
        // The short side never drops below one token.
        let thin = ImagePreparer.targetSize(width: 6_000, height: 40, spec: ImageInputSpec(maxTokens: 64))
        XCTAssertEqual(thin.height, 32)
        XCTAssertLessThanOrEqual(spec.tokens(width: thin.width, height: thin.height), 64)
    }

    // MARK: Orientation and metadata

    func testCameraOrientationIsApplied() throws {
        let red = CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)
        let blue = CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 1)
        // Stored 400×200 with red on top; orientation 6 means "turn a quarter clockwise to show".
        let raw = makeImage(width: 400, height: 200, top: red, bottom: blue)
        let data = encode([raw], as: .jpeg, properties: [kCGImagePropertyOrientation: 6])
        let prepared = try ImagePreparer.prepare(data: data, spec: spec)
        XCTAssertEqual([prepared.width, prepared.height], [200, 400])
        // The top edge ends up on the right.
        let image = decode(prepared.data).image
        let right = pixel(image, x: image.width - 10, y: image.height / 2)
        let left = pixel(image, x: 10, y: image.height / 2)
        XCTAssertGreaterThan(right.0, 200)
        XCTAssertLessThan(right.2, 60)
        XCTAssertGreaterThan(left.2, 200)
        XCTAssertLessThan(left.0, 60)
    }

    func testMetadataIsLeftBehind() throws {
        let gps: [CFString: Any] = [
            kCGImagePropertyGPSLatitude: 48.8584, kCGImagePropertyGPSLatitudeRef: "N",
            kCGImagePropertyGPSLongitude: 2.2945, kCGImagePropertyGPSLongitudeRef: "E",
        ]
        let exif: [CFString: Any] = [kCGImagePropertyExifUserComment: "secret", kCGImagePropertyExifDateTimeOriginal: "2026:01:02 03:04:05"]
        let data = encode(
            [makeImage(width: 640, height: 480)], as: .jpeg,
            properties: [kCGImagePropertyGPSDictionary: gps, kCGImagePropertyExifDictionary: exif])
        XCTAssertNotNil(decode(data).properties[kCGImagePropertyGPSDictionary], "the fixture has a location")

        let out = decode(try ImagePreparer.prepare(data: data, spec: spec).data).properties
        XCTAssertNil(out[kCGImagePropertyGPSDictionary])
        let outExif = out[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]
        XCTAssertNil(outExif[kCGImagePropertyExifUserComment])
        XCTAssertNil(outExif[kCGImagePropertyExifDateTimeOriginal])
        XCTAssertEqual((out[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1, 1)
    }

    func testGIFUsesItsFirstFrame() throws {
        let frames = [makeImage(width: 300, height: 200), makeImage(width: 300, height: 200)]
        let prepared = try ImagePreparer.prepare(data: encode(frames, as: .gif), spec: spec)
        XCTAssertEqual([prepared.width, prepared.height], [300, 200])
    }

    func testFilesOnDiskArePrepared() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".tiff")
        defer { try? FileManager.default.removeItem(at: url) }
        try encode([makeImage(width: 500, height: 400)], as: .tiff).write(to: url)
        let prepared = try ImagePreparer.prepare(url: url, spec: spec)
        XCTAssertEqual([prepared.width, prepared.height], [500, 400])
    }

    // MARK: Refusals

    private func assertRefused(_ failure: ImagePreparer.Failure, _ body: () throws -> Void, line: UInt = #line) {
        XCTAssertThrowsError(try body(), line: line) { error in
            XCTAssertEqual(error as? ImagePreparer.Failure, failure, line: line)
            XCTAssertFalse(error.localizedDescription.isEmpty, line: line)
        }
    }

    func testNonImagesAreRefused() {
        assertRefused(.notAnImage) { _ = try ImagePreparer.prepare(data: Data("Just some text, not a picture.".utf8), spec: self.spec) }
        assertRefused(.notAnImage) { _ = try ImagePreparer.prepare(data: Data(), spec: self.spec) }
        assertRefused(.notAnImage) { _ = try ImagePreparer.prepare(data: Data("%PDF-1.4\n%âãÏÓ\n".utf8), spec: self.spec) }
        let folder = FileManager.default.temporaryDirectory
        assertRefused(.notAnImage) { _ = try ImagePreparer.prepare(url: folder, spec: self.spec) }
        assertRefused(.notAnImage) { _ = try ImagePreparer.prepare(url: folder.appendingPathComponent(UUID().uuidString), spec: self.spec) }
    }

    func testTinyImagesAreRefused() {
        assertRefused(.tooSmall) { _ = try ImagePreparer.prepare(data: self.encode([self.makeImage(width: 20, height: 20)], as: .png), spec: self.spec) }
    }

    func testDeclaredSizesAreCheckedBeforeDecoding() {
        assertRefused(.notAnImage) { try ImagePreparer.check(width: 0, height: 100, factor: 32) }
        assertRefused(.tooManyPixels) { try ImagePreparer.check(width: 20_000, height: 10_000, factor: 32) }
        assertRefused(.tooManyPixels) { try ImagePreparer.check(width: Int.max, height: 2, factor: 32) }
        assertRefused(.tooSmall) { try ImagePreparer.check(width: 31, height: 500, factor: 32) }
        assertRefused(.tooNarrow) { try ImagePreparer.check(width: 10_000, height: 40, factor: 32) }
        XCTAssertNoThrow(try ImagePreparer.check(width: 10_000, height: 10_000, factor: 32))
    }

    func testHugeFilesAreRefusedWithoutReadingThem() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".jpg")
        defer { try? FileManager.default.removeItem(at: url) }
        XCTAssertTrue(FileManager.default.createFile(atPath: url.path, contents: nil))
        let handle = try FileHandle(forWritingTo: url)
        try handle.truncate(atOffset: UInt64(ImagePreparer.maxFileBytes) + 1)
        try handle.close()
        assertRefused(.fileTooLarge) { _ = try ImagePreparer.prepare(url: url, spec: self.spec) }
        assertRefused(.fileTooLarge) { _ = try ImagePreparer.prepare(data: Data(count: ImagePreparer.maxFileBytes + 1), spec: self.spec) }
    }
}
