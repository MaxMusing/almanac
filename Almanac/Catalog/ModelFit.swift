import Foundation

/// Whether a model can run in this Mac's memory.
///
/// The rule: a model's weights may fill at most three quarters of the Mac's memory
/// (`weightShare`). The rest is for macOS, Almanac, the Library search and the model's working
/// memory while it answers. A model past that crashes inside MLX instead of loading. A catalog
/// entry can pin its own floor with `minMemoryGB`.
///
/// Under this rule, with the current catalog: Qwen3.5 9B (6.0 GB) needs 8 GB, Qwen3.6 35B-A3B
/// (20.4 GB) needs 32 GB, and Qwen3.5 122B-A10B (69.6 GB) needs 96 GB. The retired Gemma 4 12B
/// (6.8 GB) needs 16 GB and the retired Gemma 4 26B A4B (15.4 GB) needs 24 GB.
struct ModelFit: Equatable {
    static let weightShare = 0.75
    /// Memory sizes Apple silicon Macs come with, to name a requirement the way Macs are sold.
    static let macMemorySizes = [8, 16, 18, 24, 32, 36, 48, 64, 96, 128, 192, 256, 512]

    /// Least physical memory the model needs.
    let requiredBytes: UInt64
    let physicalBytes: UInt64

    init(_ model: CatalogModel, physicalBytes: UInt64 = SystemMemory.physicalBytes) {
        if let gb = model.minMemoryGB {
            requiredBytes = UInt64(gb) << 30
        } else {
            requiredBytes = UInt64((Double(max(0, model.bytes)) / Self.weightShare).rounded(.up))
        }
        self.physicalBytes = physicalBytes
    }

    var fits: Bool { physicalBytes >= requiredBytes }

    /// The requirement as a Mac memory size: "32" for 25.3 GB.
    var requiredGB: Int {
        Self.macMemorySizes.first { UInt64($0) << 30 >= requiredBytes }
            ?? Int((Double(requiredBytes) / 1_073_741_824).rounded(.up))
    }

    var thisMacGB: Int { Int((Double(physicalBytes) / 1_073_741_824).rounded()) }

    /// "Needs a Mac with 32 GB of memory. This Mac has 16 GB."
    var message: String { "Needs a Mac with \(requiredGB) GB of memory. This Mac has \(thisMacGB) GB." }

    /// Shown in place of loading a model that doesn't fit.
    var loadMessage: String {
        "It needs a Mac with \(requiredGB) GB of memory, and this Mac has \(thisMacGB) GB. You can pick another model in Settings."
    }
}
