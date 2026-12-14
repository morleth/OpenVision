import Foundation

public struct PokerRank: Comparable, Sendable {
    public let category: Int
    public let kickers: [Int]
    public var name: String {
        ["High card", "One pair", "Two pair", "Three of a kind", "Straight", "Flush", "Full house", "Four of a kind", "Straight flush"][category]
    }
    public static func < (lhs: Self, rhs: Self) -> Bool {
        lhs.category == rhs.category ? lhs.kickers.lexicographicallyPrecedes(rhs.kickers) : lhs.category < rhs.category
    }
}

public struct PokerAdvice: Sendable {
    public let madeHand: String
    public let equity: Double
    public let trials: Int
    public let requiredEquity: Double?
    public var uncertainty: Double { 0.98 / sqrt(Double(trials)) }
    public var spoken: String {
        "\(madeHand). About \(Int((equity * 100).rounded())) percent showdown equity against random hands."
    }
    public var explanation: String {
        var text = "\(trials) simulated deals; roughly ±\(Int(ceil(uncertainty * 100))) percentage points sampling uncertainty. Ties share the pot. Opponents have random hands; actual ranges change the result."
        if let requiredEquity {
            text += " Calling needs \(Int((requiredEquity * 100).rounded()))% equity if there is no further betting or rake. This is a pot-odds comparison, not a complete betting strategy."
        }
        return text
    }
}

public enum PokerCoach {
    /// Direct best-five evaluation for 5–7 cards. Never infer missing/duplicate cards.
    public static func rank(_ cards: [PlayingCard]) throws -> PokerRank {
        guard (5...7).contains(cards.count), Set(cards).count == cards.count else {
            throw PracticeError.invalid("Hand evaluation needs 5–7 distinct cards.")
        }
        return evaluate(cards)
    }

    private static func straight(_ ranks: [Int]) -> Int? {
        var set = Set(ranks)
        if set.contains(14) { set.insert(1) }
        for high in stride(from: 14, through: 5, by: -1) {
            if (0..<5).allSatisfy({ set.contains(high - $0) }) { return high }
        }
        return nil
    }

    private static func evaluate(_ cards: [PlayingCard]) -> PokerRank {
        let counts = Dictionary(grouping: cards, by: \.rank).mapValues(\.count)
        let ranks = counts.keys.sorted(by: >)
        let groups = ranks.sorted { counts[$0] == counts[$1] ? $0 > $1 : counts[$0]! > counts[$1]! }
        let flush = Dictionary(grouping: cards, by: \.suit).values.first(where: { $0.count >= 5 })
        if let flush, let high = straight(flush.map(\.rank)) { return PokerRank(category: 8, kickers: [high]) }
        if let four = groups.first, counts[four] == 4 {
            return PokerRank(category: 7, kickers: [four, ranks.first(where: { $0 != four })!])
        }
        if let three = groups.first, counts[three]! >= 3,
           let pair = groups.dropFirst().first(where: { counts[$0]! >= 2 }) {
            return PokerRank(category: 6, kickers: [three, pair])
        }
        if let flush { return PokerRank(category: 5, kickers: Array(flush.map(\.rank).sorted(by: >).prefix(5))) }
        if let high = straight(ranks) { return PokerRank(category: 4, kickers: [high]) }
        if let three = groups.first, counts[three] == 3 {
            return PokerRank(category: 3, kickers: [three] + ranks.filter { $0 != three }.prefix(2))
        }
        let pairs = ranks.filter { counts[$0] == 2 }
        if pairs.count >= 2 {
            return PokerRank(category: 2, kickers: Array(pairs.prefix(2)) + [ranks.first(where: { !pairs.prefix(2).contains($0) })!])
        }
        if let pair = pairs.first {
            return PokerRank(category: 1, kickers: [pair] + ranks.filter { $0 != pair }.prefix(3))
        }
        return PokerRank(category: 0, kickers: Array(ranks.prefix(5)))
    }

    public static func analyze(hero: String, board: String, opponents: Int = 1,
                               pot: Double = 0, call: Double = 0, trials: Int = 1000,
                               seed: UInt64? = nil) throws -> PokerAdvice {
        let heroCards = try PlayingCard.parse(hero), boardCards = try PlayingCard.parse(board)
        guard heroCards.count == 2 else { throw PracticeError.invalid("Enter exactly two hole cards.") }
        guard [0, 3, 4, 5].contains(boardCards.count) else { throw PracticeError.invalid("Board must have 0, 3, 4 or 5 cards.") }
        guard (1...8).contains(opponents) else { throw PracticeError.invalid("Choose 1–8 opponents.") }
        let known = heroCards + boardCards
        guard Set(known).count == known.count else { throw PracticeError.invalid("Hole cards and board contain the same card.") }
        guard pot.isFinite, call.isFinite, pot >= 0, call >= 0 else { throw PracticeError.invalid("Pot and call must be nonnegative numbers.") }
        let count = min(3000, max(100, trials))
        var rng = SimulationRandom(state: seed ?? UInt64.random(in: 1...UInt64.max))
        let available = PlayingCard.deck.filter { !known.contains($0) }
        let missing = 5 - boardCards.count
        var shares = 0.0
        for _ in 0..<count {
            var deck = available
            for i in 0..<(missing + 2 * opponents) {
                let j = Int.random(in: i..<deck.count, using: &rng)
                deck.swapAt(i, j)
            }
            let completedBoard = boardCards + deck.prefix(missing)
            let heroRank = evaluate(heroCards + completedBoard)
            var ties = 1, beaten = false
            for opponent in 0..<opponents {
                let i = missing + 2 * opponent
                let other = evaluate([deck[i], deck[i + 1]] + completedBoard)
                if other > heroRank { beaten = true; break }
                if other == heroRank { ties += 1 }
            }
            if !beaten { shares += 1.0 / Double(ties) }
        }
        let made = known.count >= 5 ? evaluate(known).name : "Preflop"
        return PokerAdvice(madeHand: made, equity: shares / Double(count), trials: count,
                           requiredEquity: call > 0 ? call / (pot + call) : nil)
    }
}

private struct SimulationRandom: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
}
