import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Turns a photo the user adds (PNG, JPEG, HEIC, TIFF, GIF's first frame, WebP: whatever ImageIO
/// reads) into a small sRGB JPEG the model can read: turned the way the camera held it, scaled
/// down so it costs at most `ImageInputSpec.maxTokens` vision tokens, never scaled up, and with
/// every bit of metadata (location, camera, dates) left behind.
///
/// Sizes are checked before anything is decoded, and decoding goes through ImageIO's thumbnailer,
/// so a huge or hostile file never becomes a huge bitmap.
enum ImagePreparer {
    struct Prepared: Equatable, Sendable {
        /// JPEG, sRGB, no metadata.
        var data: Data
        var width: Int
        var height: Int
    }

    enum Failure: LocalizedError, Equatable {
        case notAnImage
        case fileTooLarge
        case tooManyPixels
        case tooSmall
        case tooNarrow
        case unreadable

        var errorDescription: String? {
            switch self {
            case .notAnImage: "That file isn't an image Almanac can read."
            case .fileTooLarge: "That image is over 50 MB. Try a smaller copy."
            case .tooManyPixels: "That image is too large to read."
            case .tooSmall: "That image is too small to read."
            case .tooNarrow: "That image is too long and narrow to read."
            case .unreadable: "Almanac couldn't read that image."
            }
        }
    }

    static let maxFileBytes = 50 << 20
    /// Declared pixels, before decoding: 100 megapixels.
    static let maxPixels = 100_000_000
    /// The longest side over the shortest that mlx-swift-lm's Qwen processor accepts.
    static let maxAspect = 200
    static let jpegQuality = 0.85

    /// Refuses sizes no photo has, before any decoding: nothing, over 100 megapixels, under one
    /// vision token on a side (the processor rejects those), or longer than 200 times its width.
    static func check(width: Int, height: Int, factor: Int) throws {
        guard width > 0, height > 0 else { throw Failure.notAnImage }
        let (pixels, overflow) = width.multipliedReportingOverflow(by: height)
        guard !overflow, pixels <= maxPixels else { throw Failure.tooManyPixels }
        guard min(width, height) >= factor else { throw Failure.tooSmall }
        guard max(width, height) / min(width, height) < maxAspect else { throw Failure.tooNarrow }
    }

    /// The size a `width`×`height` image scales to so it costs at most `spec.maxTokens` vision
    /// tokens, keeping its shape. An image that already fits keeps its size.
    static func targetSize(width: Int, height: Int, spec: ImageInputSpec) -> (width: Int, height: Int) {
        guard spec.tokens(width: width, height: height) > spec.maxTokens else { return (width, height) }
        var scale = (Double(spec.maxPixels) / (Double(width) * Double(height))).squareRoot()
        var size = (width: width, height: height)
        // Partial tokens round up, so the first guess can be a token over; a few steps settle it.
        for _ in 0..<500 {
            size = (
                max(spec.factor, Int((Double(width) * scale).rounded(.down))),
                max(spec.factor, Int((Double(height) * scale).rounded(.down)))
            )
            if spec.tokens(width: size.width, height: size.height) <= spec.maxTokens { break }
            scale *= 0.99
        }
        return size
    }

    static func prepare(url: URL, spec: ImageInputSpec) throws -> Prepared {
        let file = url.resolvingSymlinksInPath()
        let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values?.isRegularFile == true, let bytes = values?.fileSize else { throw Failure.notAnImage }
        guard bytes <= maxFileBytes else { throw Failure.fileTooLarge }
        guard let source = CGImageSourceCreateWithURL(file as CFURL, sourceOptions) else { throw Failure.notAnImage }
        return try prepare(source, spec: spec)
    }

    /// A pasted image's bytes.
    static func prepare(data: Data, spec: ImageInputSpec) throws -> Prepared {
        guard !data.isEmpty else { throw Failure.notAnImage }
        guard data.count <= maxFileBytes else { throw Failure.fileTooLarge }
        guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions) else { throw Failure.notAnImage }
        return try prepare(source, spec: spec)
    }

    private static var sourceOptions: CFDictionary { [kCGImageSourceShouldCache: false] as CFDictionary }

    private static func prepare(_ source: CGImageSource, spec: ImageInputSpec) throws -> Prepared {
        guard let type = CGImageSourceGetType(source) as String?, UTType(type)?.conforms(to: .image) == true,
            CGImageSourceGetCount(source) > 0,
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
            let rawWidth = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
            let rawHeight = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue
        else { throw Failure.notAnImage }
        // EXIF orientations 5 to 8 turn the picture a quarter turn.
        let orientation = (properties[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
        let (width, height) = (5...8).contains(orientation) ? (rawHeight, rawWidth) : (rawWidth, rawHeight)
        try check(width: width, height: height, factor: spec.factor)

        let target = targetSize(width: width, height: height, spec: spec)
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(target.width, target.height),
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let decoded = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
            let image = render(decoded, width: target.width, height: target.height),
            let data = jpeg(image)
        else { throw Failure.unreadable }
        return Prepared(data: data, width: target.width, height: target.height)
    }

    /// Draws into a fresh sRGB bitmap of exactly this size, over white (for transparent images).
    /// Only pixels come across.
    private static func render(_ image: CGImage, width: Int, height: Int) -> CGImage? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
            let context = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return nil }
        let rect = CGRect(x: 0, y: 0, width: width, height: height)
        context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
        context.fill(rect)
        context.interpolationQuality = .high
        context.draw(image, in: rect)
        return context.makeImage()
    }

    private static func jpeg(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: jpegQuality] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }
}
