import Foundation

/// Which of a model's two loads answers: the text-only one, or the one that also reads photos.
/// They come from the same files; only one is in memory at a time.
enum EngineContainerKind: String, Sendable {
    /// `LLMModelFactory`: language weights only, with the prompt cache.
    case text
    /// `VLMModelFactory`: the vision tower too. Prefills the whole prompt every pass.
    case vision

    /// The load a conversation needs: the vision one when any turn carries a photo.
    static func needed(for messages: [EngineMessage]) -> Self {
        messages.contains { !$0.images.isEmpty } ? .vision : .text
    }
}

/// Decides which load answers a conversation. Text-only conversations always get the text load
/// (with its prompt cache); a conversation with a photo gets the vision load and keeps it for as
/// long as the photo is in the conversation. Going back to a text-only one swaps back, lazily, on
/// its next question.
struct EngineLoadPlan: Equatable, Sendable {
    /// The text-only loader can load this model. When it can't, the vision load answers everything.
    var textLoads = true
    /// The vision load may be used: the catalog says the model reads photos, and loading it hasn't
    /// failed since the model was chosen.
    var visionLoads = false

    func container(for messages: [EngineMessage]) -> EngineContainerKind {
        if EngineContainerKind.needed(for: messages) == .vision && visionLoads { return .vision }
        return textLoads ? .text : .vision
    }

    /// Whether a conversation's photos reach the model when `kind` answers it.
    func readsImages(with kind: EngineContainerKind) -> Bool {
        kind == .vision && visionLoads
    }
}

/// How big a photo the loaded model takes. Qwen3.5's vision tower cuts an image into 16-pixel
/// patches and merges 2×2 of them into one token, so one token covers 32×32 pixels.
struct ImageInputSpec: Equatable, Sendable {
    /// Pixels along one side of a vision token (patch size × merge size).
    var factor = 32
    /// Vision tokens one photo may cost.
    var maxTokens = 1_280

    /// The pixel budget for one photo, for `UserInput.Processing.maxPixels`.
    var maxPixels: Int { factor * factor * maxTokens }

    /// Photos in the conversation the model sees at once, by token cost: four at the cap.
    var historyTokens: Int { maxTokens * ImageHistory.maxImagesPerMessage }

    /// The cap per photo: smaller on 16 GB Macs, where the vision tower's working memory is
    /// tightest. The tower's attention grows with the square of the patch count.
    static func maxTokens(physicalMemory: UInt64) -> Int {
        physicalMemory <= 16 << 30 ? 1_024 : 1_280
    }

    /// The vision token size the model ships: `patch_size` × `merge_size` from
    /// `preprocessor_config.json`, else `patch_size` × `spatial_merge_size` from `config.json`'s
    /// `vision_config`, else 32.
    static func factor(preprocessorConfig: Data?, config: Data?) -> Int {
        func object(_ data: Data?) -> [String: Any]? {
            data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        }
        func product(_ dict: [String: Any]?, _ a: String, _ b: String) -> Int? {
            guard let x = dict?[a] as? Int, let y = dict?[b] as? Int else { return nil }
            let value = x * y
            // Anything else is a config we don't understand.
            return (8...128).contains(value) ? value : nil
        }
        let vision = object(config)?["vision_config"] as? [String: Any]
        return product(object(preprocessorConfig), "patch_size", "merge_size")
            ?? product(vision, "patch_size", "spatial_merge_size") ?? 32
    }

    /// Vision tokens a photo of this size costs at most.
    func tokens(width: Int, height: Int) -> Int {
        let side = max(factor, 1)
        return max(1, (width + side - 1) / side) * max(1, (height + side - 1) / side)
    }
}

extension ImageInputSpec {
    /// The spec for the model installed in `directory`, on a Mac with this much memory.
    init(modelDirectory directory: URL, physicalMemory: UInt64) {
        func read(_ name: String) -> Data? {
            // Small JSON files; a huge one isn't a config.
            let url = directory.appendingPathComponent(name)
            guard let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize, size < 1 << 20 else { return nil }
            return try? Data(contentsOf: url)
        }
        self.init(
            factor: Self.factor(preprocessorConfig: read("preprocessor_config.json"), config: read("config.json")),
            maxTokens: Self.maxTokens(physicalMemory: physicalMemory))
    }
}

/// The photos of a conversation, as the model gets them.
enum ImageHistory {
    /// Photos one message can carry.
    static let maxImagesPerMessage = 4
    /// What Almanac says when photos reach a model that can't read them.
    static let cantReadMessage = "This model can't read images."

    /// What the model is asked for a question: a photo sent without words means "what's this?".
    /// The bubble shows only the photo; this is for the prompt.
    static func question(_ content: String, imageCount: Int) -> String {
        guard imageCount > 0, content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return content }
        return imageCount == 1 ? "What's in this image?" : "What's in these images?"
    }

    /// Text that stands in for a photo the model no longer gets.
    static func earlierNote(count: Int) -> String {
        count == 1 ? "[image shown earlier]" : "[\(count) images shown earlier]"
    }

    /// Text that stands in for photos a model that can't read them never gets.
    static func unreadableNote(count: Int) -> String {
        count == 1
            ? "[The user attached an image, but this model can't read images.]"
            : "[The user attached \(count) images, but this model can't read images.]"
    }

    /// Keeps the newest photos whose tokens fit `spec.historyTokens`; each older one becomes a short
    /// note in its message, so a follow-up can still refer to the latest photos. The newest message's
    /// photos always fit: it holds at most four, each within the per-photo cap.
    static func fitting(_ messages: [EngineMessage], spec: ImageInputSpec) -> [EngineMessage] {
        var out = messages
        var used = 0
        var full = false
        for index in out.indices.reversed() where !out[index].images.isEmpty {
            var kept: [EngineImage] = []
            for image in out[index].images.reversed() {
                let cost = spec.tokens(width: image.width, height: image.height)
                if !full && used + cost <= spec.historyTokens {
                    used += cost
                    kept.insert(image, at: 0)
                } else {
                    // Older photos go too, even small ones: the model keeps the latest run of them.
                    full = true
                }
            }
            let dropped = out[index].images.count - kept.count
            out[index].images = kept
            if dropped > 0 { out[index].content = note(earlierNote(count: dropped), before: out[index].content) }
        }
        return out
    }

    /// The conversation with every photo replaced by `note` (nil: dropped silently). Pictures a
    /// tool showed go silently: their text is in the tool's result.
    static func withoutImages(_ messages: [EngineMessage], note make: ((Int) -> String)?) -> [EngineMessage] {
        messages.map { message in
            guard !message.images.isEmpty else { return message }
            var message = message
            if let make, message.role == .user { message.content = note(make(message.images.count), before: message.content) }
            message.images = []
            return message
        }
    }

    private static func note(_ note: String, before content: String) -> String {
        content.isEmpty ? note : note + "\n" + content
    }
}
