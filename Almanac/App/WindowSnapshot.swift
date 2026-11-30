import AppKit
import WebKit

/// Captures one of Almanac's own windows exactly as the window server composites it
/// (materials, web views, shadows excluded). Apps may always capture their own windows,
/// so this works without Screen Recording permission.
@MainActor
enum WindowSnapshot {
    private typealias CreateImage = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?

    private static let createImage: CreateImage? = {
        guard let sym = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage") else {
            return nil
        }
        return unsafeBitCast(sym, to: CreateImage.self)
    }()

    @discardableResult
    static func capture(_ window: NSWindow, to url: URL) -> Bool {
        guard let image = image(of: window) else { return false }
        let rep = NSBitmapImageRep(cgImage: image)
        guard let png = rep.representation(using: .png, properties: [:]) else { return false }
        do {
            try png.write(to: url)
            return true
        } catch {
            return false
        }
    }

    static func image(of window: NSWindow) -> CGImage? {
        windowServerImage(window) ?? cachedDisplayImage(window)
    }

    private static func windowServerImage(_ window: NSWindow) -> CGImage? {
        guard let createImage, window.windowNumber > 0 else { return nil }
        let includingWindow: UInt32 = 1 << 3
        let ignoreFraming: UInt32 = 1 << 0
        let bestResolution: UInt32 = 1 << 3
        guard
            let image = createImage(
                .null, includingWindow, UInt32(window.windowNumber), ignoreFraming | bestResolution)?
                .takeRetainedValue(),
            image.width > 1, !isBlank(image)
        else { return nil }
        return image
    }

    /// Fallback that renders the window's view hierarchy (no behind-window blur).
    private static func cachedDisplayImage(_ window: NSWindow) -> CGImage? {
        guard let view = window.contentView?.superview ?? window.contentView,
            let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds)
        else { return nil }
        view.cacheDisplay(in: view.bounds, to: rep)
        return rep.cgImage
    }

    private static func isBlank(_ image: CGImage) -> Bool {
        guard let data = image.dataProvider?.data, let ptr = CFDataGetBytePtr(data) else {
            return true
        }
        let length = CFDataGetLength(data)
        let stride = max(4, length / 4096 / 4 * 4)
        var i = 0
        while i < length {
            if ptr[i] != 0 || ptr[min(i + 3, length - 1)] != 0 { return false }
            i += stride
        }
        return true
    }
}
