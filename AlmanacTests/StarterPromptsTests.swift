import XCTest

@testable import Almanac

final class StarterPromptsTests: XCTestCase {
    private let all = StarterPrompts.all

    // MARK: The pool

    func testPoolIsBigAndCoversCategories() {
        XCTAssertGreaterThanOrEqual(all.count, 40)
        XCTAssertLessThanOrEqual(all.count, 60)
        let categories = Set(all.map(\.category))
        XCTAssertGreaterThanOrEqual(categories.count, 4)
        XCTAssertEqual(categories, Set(StarterPrompt.Category.allCases), "every category has prompts")
        for category in StarterPrompt.Category.allCases {
            XCTAssertGreaterThanOrEqual(all.filter { $0.category == category }.count, 5, "\(category)")
        }
    }

    func testPromptsFitOnOneLineAndReadAlike() {
        for prompt in all {
            let text = prompt.text
            // One line in the row, even in the smallest window.
            XCTAssertLessThanOrEqual(text.count, 50, text)
            XCTAssertGreaterThan(text.count, 10, text)
            XCTAssertEqual(text, text.trimmingCharacters(in: .whitespacesAndNewlines), "stray whitespace: \(text)")
            XCTAssertFalse(text.contains("  "), text)
            XCTAssertTrue(text.hasSuffix("?"), "questions end in ?: \(text)")
            XCTAssertEqual(text.filter { $0 == "?" }.count, 1, text)
            XCTAssertTrue(text.first?.isUppercase ?? false, text)
        }
        let longest = all.map(\.text.count).max() ?? 0
        XCTAssertLessThanOrEqual(longest, 44, "aim for 44 characters at most")
    }

    func testPromptsAreUnique() {
        let texts = all.map { $0.text.lowercased() }
        XCTAssertEqual(Set(texts).count, texts.count, "duplicate prompt")
    }

    /// Answered from the Library with no internet: nothing that changes from day to day.
    func testNoLiveData() {
        let banned = ["today", "tonight", "latest", "current", "currently", "now", "weather", "forecast", "news", "price", "score", "open"]
        for prompt in all {
            let words = prompt.text.lowercased().split { !$0.isLetter }.map(String.init)
            for word in banned {
                XCTAssertFalse(words.contains(word), "\"\(word)\" in \(prompt.text)")
            }
        }
    }

    func testClassicPromptsStayInThePool() {
        XCTAssertEqual(StarterPrompts.classic.count, 3)
        for prompt in StarterPrompts.classic {
            XCTAssertTrue(all.contains(prompt), prompt.text)
        }
    }

    func testLongestIsSortedByLength() {
        let lengths = StarterPrompts.longest.map(\.text.count)
        XCTAssertEqual(lengths, lengths.sorted(by: >))
        XCTAssertEqual(StarterPrompts.longest.count, all.count)
    }

    // MARK: The pick

    func testPickIsDistinctAndFromDifferentCategories() {
        for seed in UInt64(0)..<500 {
            var generator = SeededGenerator(seed: seed)
            let picked = StarterPrompts.pick(count: 3, using: &generator)
            XCTAssertEqual(picked.count, 3)
            XCTAssertEqual(Set(picked).count, 3, "seed \(seed)")
            XCTAssertEqual(Set(picked.map(\.category)).count, 3, "seed \(seed)")
            XCTAssertTrue(picked.allSatisfy(all.contains))
        }
    }

    func testPickIsDeterministicForASeed() {
        var a = SeededGenerator(seed: 42)
        var b = SeededGenerator(seed: 42)
        XCTAssertEqual(StarterPrompts.pick(count: 3, using: &a), StarterPrompts.pick(count: 3, using: &b))
        // And a second pick from the same generator moves on.
        XCTAssertEqual(StarterPrompts.pick(count: 3, using: &a), StarterPrompts.pick(count: 3, using: &b))
    }

    func testPickVariesAcrossSeeds() {
        var seen = Set<[String]>()
        for seed in UInt64(0)..<50 {
            var generator = SeededGenerator(seed: seed)
            seen.insert(StarterPrompts.pick(count: 3, using: &generator).map(\.text))
        }
        XCTAssertGreaterThan(seen.count, 40, "picks barely change between seeds")
    }

    func testEveryPromptAndOrderIsReachable() {
        var seen = Set<StarterPrompt>()
        var firstCategories = Set<StarterPrompt.Category>()
        for seed in UInt64(0)..<3000 {
            var generator = SeededGenerator(seed: seed)
            let picked = StarterPrompts.pick(count: 3, using: &generator)
            seen.formUnion(picked)
            if let first = picked.first { firstCategories.insert(first.category) }
        }
        XCTAssertEqual(seen, Set(all), "never picked: \(Set(all).subtracting(seen).map(\.text))")
        XCTAssertEqual(firstCategories, Set(StarterPrompt.Category.allCases), "order isn't random")
    }

    func testPickHandlesOddCounts() {
        var generator = SeededGenerator(seed: 7)
        XCTAssertEqual(StarterPrompts.pick(count: 0, using: &generator), [])
        XCTAssertEqual(StarterPrompts.pick(count: -1, using: &generator), [])

        // More than there are categories: one from each, then the rest from anywhere, still distinct.
        let categories = StarterPrompt.Category.allCases.count
        let many = StarterPrompts.pick(count: categories + 4, using: &generator)
        XCTAssertEqual(many.count, categories + 4)
        XCTAssertEqual(Set(many).count, many.count)
        XCTAssertEqual(Set(many.map(\.category)).count, categories)

        // More than the whole pool: all of it, once each.
        let everything = StarterPrompts.pick(count: all.count + 10, using: &generator)
        XCTAssertEqual(Set(everything), Set(all))
        XCTAssertEqual(everything.count, all.count)

        // A pool with fewer categories than asked for.
        let small = Array(all.filter { $0.category == .history }.prefix(4))
        let fromSmall = StarterPrompts.pick(count: 3, from: small, using: &generator)
        XCTAssertEqual(Set(fromSmall).count, 3)
        XCTAssertTrue(fromSmall.allSatisfy(small.contains))
        XCTAssertEqual(StarterPrompts.pick(count: 3, from: [], using: &generator), [])
    }

    func testSystemPickWorks() {
        let picked = StarterPrompts.pick(count: 3)
        XCTAssertEqual(Set(picked.map(\.category)).count, 3)
    }
}
