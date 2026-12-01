import Foundation

/// A question the empty chat offers to send with one click.
struct StarterPrompt: Hashable, Sendable {
    enum Category: CaseIterable, Sendable {
        case firstAid, preparedness, howTo, places, history, science
    }

    let category: Category
    let icon: Icon.Name
    let text: String

    init(_ category: Category, _ icon: Icon.Name, _ text: String) {
        self.category = category
        self.icon = icon
        self.text = text
    }
}

/// The pool the empty chat draws its three suggestions from. Each one is answerable from a
/// Library with Wikipedia and medical guides, with no internet: nothing that changes (news,
/// weather, prices, "today"), and nothing risky to get wrong, like medicine doses. Each fits on
/// one line, even in the smallest window; a unit test holds the length.
enum StarterPrompts {
    static let all: [StarterPrompt] = [
        // First aid and medical
        .init(.firstAid, .bandage, "What's the first aid for a burn?"),
        .init(.firstAid, .heart, "How do I do CPR on an adult?"),
        .init(.firstAid, .crossCase, "How do I stop a nosebleed?"),
        .init(.firstAid, .brain, "What are the signs of a stroke?"),
        .init(.firstAid, .lungs, "How do I help someone who is choking?"),
        .init(.firstAid, .stethoscope, "How can I tell if a cut is infected?"),
        .init(.firstAid, .thermometer, "What are the signs of heat stroke?"),
        .init(.firstAid, .figureWalk, "How do I treat a sprained ankle?"),
        // Water, food, shelter and emergencies
        .init(.preparedness, .drop, "How do I make water safe to drink?"),
        .init(.preparedness, .flame, "How do I start a fire without matches?"),
        .init(.preparedness, .tent, "How do I build an emergency shelter?"),
        .init(.preparedness, .snowflake, "What are the signs of hypothermia?"),
        .init(.preparedness, .backpack, "What should go in an emergency kit?"),
        .init(.preparedness, .tornado, "What should I do if a tornado hits?"),
        .init(.preparedness, .refrigerator, "How long is food safe without power?"),
        .init(.preparedness, .bolt, "How do I stay safe in a lightning storm?"),
        // Practical how-tos
        .init(.howTo, .lasso, "How do I tie a bowline knot?"),
        .init(.howTo, .north, "How do I find north without a compass?"),
        .init(.howTo, .map, "How do I read a topographic map?"),
        .init(.howTo, .sun, "How can I tell the time by the sun?"),
        .init(.howTo, .forkKnife, "How do I make bread without yeast?"),
        .init(.howTo, .carrot, "How do I start a vegetable garden?"),
        .init(.howTo, .leaf, "How does composting work?"),
        .init(.howTo, .wrench, "How do I fix a flat bike tire?"),
        // Places and geography
        .init(.places, .waves, "What's the deepest lake in the world?"),
        .init(.places, .globe, "Why is the Dead Sea so salty?"),
        .init(.places, .mountain, "How tall is Mount Everest?"),
        .init(.places, .map, "Which countries border Switzerland?"),
        .init(.places, .flame, "Why does Iceland have so many volcanoes?"),
        .init(.places, .globeAmericas, "Where does the Amazon River begin?"),
        .init(.places, .sailboat, "Why is Venice built on water?"),
        .init(.places, .sun, "What's the largest desert on Earth?"),
        // History
        .init(.history, .pyramid, "Who built the pyramids of Giza?"),
        .init(.history, .columns, "What caused the fall of Rome?"),
        .init(.history, .book, "How did the printing press change Europe?"),
        .init(.history, .scroll, "What were the ancient Seven Wonders?"),
        .init(.history, .ferry, "Why did the Titanic sink?"),
        .init(.history, .globeAsia, "What was the Silk Road?"),
        .init(.history, .flag, "How did Apollo 11 reach the Moon?"),
        .init(.history, .crown, "Who was Genghis Khan?"),
        // Science and nature
        .init(.science, .moonStars, "Why does the Moon have phases?"),
        .init(.science, .sun, "Why is the sky blue?"),
        .init(.science, .hexagon, "How do bees make honey?"),
        .init(.science, .bird, "How do migrating birds find their way?"),
        .init(.science, .sparkles, "What causes the northern lights?"),
        .init(.science, .waves, "What causes the tides?"),
        .init(.science, .atom, "How does the Sun make its energy?"),
        .init(.science, .fish, "How do octopuses change color?"),
        .init(.science, .leaf, "Why do leaves change color in the fall?"),
    ]

    /// The three the empty chat showed before the pool, kept for the UI tour so its screenshots
    /// don't change between runs.
    static let classic: [StarterPrompt] = [
        .init(.preparedness, .drop, "How do I make water safe to drink?"),
        .init(.firstAid, .bandage, "What's the first aid for a burn?"),
        .init(.science, .moonStars, "Why does the Moon have phases?"),
    ]

    /// Longest first, for the UI tour's check that every prompt fits on one line.
    static var longest: [StarterPrompt] {
        all.sorted { ($0.text.count, $0.text) > ($1.text.count, $1.text) }
    }

    /// `count` different prompts, each from a different category while categories last, in
    /// random order.
    static func pick(count: Int = 3, from pool: [StarterPrompt] = StarterPrompts.all, using rng: inout some RandomNumberGenerator) -> [StarterPrompt] {
        guard count > 0 else { return [] }
        var groups = StarterPrompt.Category.allCases.map { category in pool.filter { $0.category == category } }
        groups.removeAll { $0.isEmpty }
        groups.shuffle(using: &rng)
        var picked: [StarterPrompt] = []
        for group in groups.prefix(count) {
            if let prompt = group.randomElement(using: &rng) { picked.append(prompt) }
        }
        // More asked for than there are categories: the rest come from anywhere.
        if picked.count < count {
            var rest = pool.filter { !picked.contains($0) }
            rest.shuffle(using: &rng)
            picked += rest.prefix(count - picked.count)
        }
        picked.shuffle(using: &rng)
        return picked
    }

    static func pick(count: Int = 3) -> [StarterPrompt] {
        var generator = SystemRandomNumberGenerator()
        return pick(count: count, using: &generator)
    }
}

/// A small seeded generator (SplitMix64), so the UI tour and tests get the same picks every run.
struct SeededGenerator: RandomNumberGenerator {
    private var state: UInt64

    init(seed: UInt64) {
        state = seed
    }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
