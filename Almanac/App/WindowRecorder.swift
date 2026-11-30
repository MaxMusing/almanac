import AVFoundation
import AppKit
import QuartzCore

/// Records one of Almanac's own windows to a QuickTime movie. Frames come from the window
/// server on a background queue (like `WindowSnapshot`), so it needs no Screen Recording
/// permission and adds no work to the main thread being measured.
final class WindowRecorder: @unchecked Sendable {
    private typealias CreateImage = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?

    private static let createImage: CreateImage? = {
        guard let sym = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage") else {
            return nil
        }
        return unsafeBitCast(sym, to: CreateImage.self)
    }()

    private let windowID: UInt32
    private let url: URL
    private let fps: Double
    private let queue = DispatchQueue(label: "almanac.window-recorder", qos: .userInitiated)
    private var timer: DispatchSourceTimer?
    private var writer: AVAssetWriter?
    private var input: AVAssetWriterInput?
    private var adaptor: AVAssetWriterInputPixelBufferAdaptor?
    private var size = CGSize.zero
    private var startTime: CFTimeInterval = 0
    private(set) var frames = 0

    init(windowNumber: Int, url: URL, fps: Double = 30) {
        self.windowID = UInt32(windowNumber)
        self.url = url
        self.fps = fps
    }

    func start() {
        try? FileManager.default.removeItem(at: url)
        startTime = CACurrentMediaTime()
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: 1 / fps, leeway: .milliseconds(2))
        timer.setEventHandler { [weak self] in self?.captureFrame() }
        self.timer = timer
        timer.resume()
    }

    /// Stops recording and returns the number of frames written.
    func stop() async -> Int {
        await withCheckedContinuation { (cont: CheckedContinuation<Int, Never>) in
            queue.async {
                self.timer?.cancel()
                self.timer = nil
                guard let writer = self.writer, writer.status == .writing else {
                    cont.resume(returning: self.frames)
                    return
                }
                self.input?.markAsFinished()
                writer.finishWriting { cont.resume(returning: self.frames) }
            }
        }
    }

    private func captureFrame() {
        let ignoreFraming: UInt32 = 1 << 0
        let includingWindow: UInt32 = 1 << 3
        let bestResolution: UInt32 = 1 << 3
        guard let createImage = Self.createImage,
            let image = createImage(.null, includingWindow, windowID, ignoreFraming | bestResolution)?
                .takeRetainedValue(),
            image.width > 1
        else { return }
        if writer == nil { setUpWriter(width: image.width, height: image.height) }
        guard let input, let adaptor, input.isReadyForMoreMediaData,
            let pool = adaptor.pixelBufferPool
        else { return }
        var buffer: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
        guard let buffer else { return }
        CVPixelBufferLockBaseAddress(buffer, [])
        if let context = CGContext(
            data: CVPixelBufferGetBaseAddress(buffer), width: Int(size.width), height: Int(size.height),
            bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        {
            context.setFillColor(CGColor(gray: 0, alpha: 1))
            context.fill(CGRect(origin: .zero, size: size))
            context.draw(image, in: CGRect(x: 0, y: size.height - CGFloat(image.height), width: CGFloat(image.width), height: CGFloat(image.height)))
        }
        CVPixelBufferUnlockBaseAddress(buffer, [])
        let time = CMTime(seconds: CACurrentMediaTime() - startTime, preferredTimescale: 6000)
        if adaptor.append(buffer, withPresentationTime: time) { frames += 1 }
    }

    private func setUpWriter(width: Int, height: Int) {
        size = CGSize(width: width / 2 * 2, height: height / 2 * 2)
        guard let writer = try? AVAssetWriter(outputURL: url, fileType: .mov) else { return }
        let input = AVAssetWriterInput(
            mediaType: .video,
            outputSettings: [
                AVVideoCodecKey: AVVideoCodecType.h264,
                AVVideoWidthKey: Int(size.width),
                AVVideoHeightKey: Int(size.height),
                AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 12_000_000],
            ])
        input.expectsMediaDataInRealTime = true
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: Int(size.width),
                kCVPixelBufferHeightKey as String: Int(size.height),
            ])
        writer.add(input)
        writer.startWriting()
        writer.startSession(atSourceTime: .zero)
        self.writer = writer
        self.input = input
        self.adaptor = adaptor
    }
}

/// Measures main-thread frame pacing with a display link: a late or skipped callback means
/// the main thread missed a frame.
@MainActor
final class FrameMonitor: NSObject {
    struct Summary: CustomStringConvertible {
        var frames: Int
        var hz: Int
        var dropped: Int
        var longestMs: Double
        /// Gaps of 50 ms or more, as (seconds into the scene, gap in ms).
        var stalls: [(at: Double, ms: Double)]
        var description: String {
            let pct = frames > 0 ? Double(frames - dropped) / Double(frames) * 100 : 100
            var s = "\(frames) frames at \(hz) Hz, \(dropped) late (\(String(format: "%.1f", pct))% on time), longest \(String(format: "%.0f", longestMs)) ms"
            if !stalls.isEmpty {
                s += "; stalls " + stalls.map { String(format: "%.2fs:%.0fms", $0.at, $0.ms) }.joined(separator: " ")
            }
            return s
        }
    }

    private var link: CADisplayLink?
    private var first: CFTimeInterval = 0
    private var last: CFTimeInterval = 0
    private var period: CFTimeInterval = 1 / 60
    private var intervals: [CFTimeInterval] = []
    private var stalls: [(at: Double, ms: Double)] = []

    func start(in view: NSView) {
        intervals = []
        stalls = []
        first = 0
        last = 0
        let link = view.displayLink(target: self, selector: #selector(tick(_:)))
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    @objc private func tick(_ link: CADisplayLink) {
        if link.duration > 0 { period = link.duration }
        if last > 0 {
            let gap = link.timestamp - last
            intervals.append(gap)
            if gap >= 0.05 { stalls.append((last - first, gap * 1000)) }
        } else {
            first = link.timestamp
        }
        last = link.timestamp
    }

    func stop() -> Summary {
        link?.invalidate()
        link = nil
        let late = intervals.filter { $0 > period * 1.5 }
        let missed = late.reduce(0) { $0 + max(1, Int(($1 / period).rounded()) - 1) }
        return Summary(
            frames: intervals.count + missed, hz: Int((1 / period).rounded()), dropped: missed,
            longestMs: (intervals.max() ?? 0) * 1000, stalls: stalls)
    }
}
