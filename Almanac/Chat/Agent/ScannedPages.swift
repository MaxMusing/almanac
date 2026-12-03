import Foundation

/// Scanned pages of a PDF in My files, shown to a model that reads images as pictures beside the
/// text Vision read from them, so the model reads the page itself (handwriting, stamps, tables
/// and figures that OCR misses or garbles).
///
/// The pictures ride on the `read` tool's own result. Qwen3.5's chat template renders a tool
/// message's content through the same `render_content` macro as a user turn, so an image in a
/// tool result gets its own `<|vision_start|><|image_pad|><|vision_end|>` inside
/// `<tool_response>`; mlx-swift-lm's `Qwen3VLMessageGenerator` turns every message's images into
/// content parts, images first, and `UserInput` gathers them from every message in order. So no
/// extra user turn is needed.
///
/// A turn with page pictures needs the vision load (`EngineLoadPlan` sees them like photos), and
/// they count toward the same history budget (`ImageHistory.fitting`). They're never saved with
/// the thread: tool results live only for the answer that asked for them.
enum ScannedPages {
    /// Pictures one `read` adds at most.
    static let maxPerRead = 2

    /// The pages of a read to show as pictures: the scanned ones among `chunks` (what `read`
    /// shows), the page asked for first, then the nearest. None when the model can't read images or
    /// the passage isn't a PDF page.
    static func pages(target: MyFilePath, chunks: [MyFileChunk], readsImages: Bool) -> [Int] {
        guard readsImages, let page = target.page else { return [] }
        var scanned: [Int] = []
        for chunk in chunks where chunk.scanned {
            if let p = chunk.page, !scanned.contains(p) { scanned.append(p) }
        }
        let nearest = scanned.sorted { (abs($0 - page), $0) < (abs($1 - page), $1) }
        return Array(nearest.prefix(maxPerRead))
    }

    /// The line before the text of a read with pictures. The template puts the pictures before it.
    static func note(pages: [Int]) -> String {
        guard pages.count > 1 else {
            let page = pages.first.map(String.init) ?? ""
            return "(Scanned page \(page) is attached as a picture above. Read it yourself: the text below was read from the scan and may have mistakes.)"
        }
        let list = pages.map(String.init).joined(separator: " and ")
        return "(Scanned pages \(list) are attached as pictures above. Read them yourself: the text below was read from the scans and may have mistakes.)"
    }

    /// A tool result without its pictures and the line that announces them, for a model that turns
    /// out not to read images after all.
    static func withoutPictures(_ message: EngineMessage) -> EngineMessage {
        guard message.role == .tool, !message.images.isEmpty else { return message }
        var message = message
        message.images = []
        if message.content.hasPrefix("(Scanned "), let end = message.content.firstIndex(of: "\n") {
            message.content = String(message.content[message.content.index(after: end)...])
        }
        return message
    }
}
