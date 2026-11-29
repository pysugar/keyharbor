import Foundation

public enum PasswordStyle: String, CaseIterable, Sendable {
    case random, passphrase, pin
}

public struct PasswordRecipe: Equatable, Sendable {
    public var style: PasswordStyle = .random
    public var length = 24
    public var lowercase = true
    public var uppercase = true
    public var digits = true
    public var symbols = true
    public var avoidLookalikes = true
    public var words = 6
    public var separator = "-"
    public var pinLength = 6
    public init() {}
}

public enum PasswordGenerator {
    static let wordList: [Substring] = {
        guard let url = Bundle.module.url(forResource: "eff-large", withExtension: "txt"),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        let words = text.split(whereSeparator: \.isNewline)
        return words.count == 7776 && Set(words).count == words.count ? words : []
    }()

    public static func generate(_ recipe: PasswordRecipe) -> String? {
        var rng = SystemRandomNumberGenerator()
        switch recipe.style {
        case .passphrase:
            guard !wordList.isEmpty else { return nil }
            return (0..<min(max(recipe.words, 4), 10)).map { _ in wordList.randomElement(using: &rng)! }
                .joined(separator: recipe.separator)
        case .pin:
            return String((0..<min(max(recipe.pinLength, 4), 12)).map { _ in "0123456789".randomElement(using: &rng)! })
        case .random:
            var sets: [Set<Character>] = []
            if recipe.lowercase { sets.append(Set("abcdefghijklmnopqrstuvwxyz")) }
            if recipe.uppercase { sets.append(Set("ABCDEFGHIJKLMNOPQRSTUVWXYZ")) }
            if recipe.digits { sets.append(Set("0123456789")) }
            if recipe.symbols { sets.append(Set("!@#$%&*+-=?_")) }
            if recipe.avoidLookalikes { sets = sets.map { $0.subtracting("Il1O0o") } }
            guard !sets.isEmpty else { return nil }
            let alphabet = sets.flatMap { $0 }
            let length = min(max(recipe.length, 8), 128)
            // Uniform sampling conditional on including every selected character class.
            while true {
                let value = (0..<length).map { _ in alphabet.randomElement(using: &rng)! }
                if sets.allSatisfy({ !$0.isDisjoint(with: value) }) { return String(value) }
            }
        }
    }

    public static func generate(length: Int = 24, symbols: Bool = true) -> String {
        var recipe = PasswordRecipe()
        recipe.length = length
        recipe.symbols = symbols
        return generate(recipe)!
    }
}
