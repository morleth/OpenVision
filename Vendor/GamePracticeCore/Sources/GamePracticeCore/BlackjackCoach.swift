import Foundation

public struct BlackjackRules: Codable, Equatable, Sendable {
    public var decks = 6
    public var dealerHitsSoft17 = false
    public var doubleAfterSplit = true
    public var lateSurrender = false
    public init() {}
    public var summary: String {
        "\(decks) decks, \(dealerHitsSoft17 ? "H17" : "S17"), \(doubleAfterSplit ? "DAS" : "no DAS"), \(lateSurrender ? "late surrender" : "no surrender"). US peek; double any first two."
    }
}

public struct BlackjackAdvice: Sendable {
    public let action: String
    public let total: Int
    public let soft: Bool
    public let reason: String
    public var spoken: String { "\(action). \(soft ? "Soft" : "Hard") \(total). \(reason)" }
}

public enum BlackjackCoach {
    public static func ranks(_ text: String) throws -> [Int] {
        try text.uppercased().replacingOccurrences(of: ",", with: " ")
            .split(whereSeparator: { $0.isWhitespace }).map { token in
                guard let value = ["A": 11, "K": 10, "Q": 10, "J": 10, "T": 10][String(token)] ?? Int(token),
                      (2...11).contains(value) else {
                    throw PracticeError.invalid("Enter ranks such as A 7 or 10 6, without suits.")
                }
                return value
            }
    }

    public static func analyze(player: String, dealer: String, rules: BlackjackRules = .init(),
                               afterSplit: Bool = false, canSplit: Bool = true,
                               canDouble: Bool = true, splitAces: Bool = false) throws -> BlackjackAdvice {
        let cards = try ranks(player), upcards = try ranks(dealer)
        guard [4, 6, 8].contains(rules.decks) else { throw PracticeError.invalid("This strategy supports 4, 6 or 8 decks.") }
        guard (2...12).contains(cards.count), upcards.count == 1 else { throw PracticeError.invalid("Enter 2–12 player cards and one dealer upcard.") }
        guard !splitAces || afterSplit else { throw PracticeError.invalid("Split-aces restriction requires an after-split hand.") }
        var total = cards.reduce(0, +), highAces = cards.filter { $0 == 11 }.count
        while total > 21 && highAces > 0 { total -= 10; highAces -= 1 }
        let soft = highAces > 0, d = upcards[0], pair = cards.count == 2 && cards[0] == cards[1]
        func advice(_ action: String, _ reason: String) -> BlackjackAdvice {
            BlackjackAdvice(action: action, total: total, soft: soft, reason: reason)
        }
        if total > 21 { return advice("Bust", "The hand is over 21.") }
        if total == 21 { return advice(afterSplit || cards.count > 2 ? "Stand" : "Blackjack", "No further card is needed.") }
        if splitAces {
            guard cards.count == 2, cards.contains(11) else {
                throw PracticeError.invalid("A restricted split-ace hand has one ace and exactly one drawn card.")
            }
            if pair && canSplit { return advice("Split", "Resplitting aces is available for this hand.") }
            return advice("Stand", "Only one card is allowed on each split ace.")
        }
        let doubleAllowed = canDouble && cards.count == 2 && (!afterSplit || rules.doubleAfterSplit)
        func doubleOr(_ fallback: String) -> BlackjackAdvice {
            doubleAllowed ? advice("Double", "Basic strategy for this dealer upcard.") : advice(fallback, "Doubling is unavailable for this hand.")
        }
        // Late surrender is evaluated after the dealer has checked for blackjack.
        if rules.lateSurrender && cards.count == 2 && !afterSplit && !soft {
            let surrender16 = total == 16 && [9, 10, 11].contains(d) && (!pair || !canSplit || (d == 11 && rules.dealerHitsSoft17))
            let surrender15 = total == 15 && (d == 10 || (d == 11 && rules.dealerHitsSoft17))
            let surrender17 = total == 17 && d == 11 && rules.dealerHitsSoft17
            if surrender16 || surrender15 || surrender17 { return advice("Surrender", "Late surrender minimizes expected loss here.") }
        }
        if pair && canSplit {
            let r = cards[0]
            var split = r == 11 || r == 8
            if r == 9 { split = (2...6).contains(d) || d == 8 || d == 9 }
            if r == 7 { split = (2...7).contains(d) }
            if r == 6 { split = ((rules.doubleAfterSplit ? 2 : 3)...6).contains(d) }
            if r == 4 { split = rules.doubleAfterSplit && [5, 6].contains(d) }
            if r == 2 || r == 3 { split = ((rules.doubleAfterSplit ? 2 : 4)...7).contains(d) }
            if split { return advice("Split", "Play these as separate practice hands.") }
        }
        if soft {
            switch total {
            case 20...: return advice("Stand", "Keep the strong soft total.")
            case 19:
                if d == 6 && rules.dealerHitsSoft17 { return doubleOr("Stand") }
                return advice("Stand", "Keep the strong soft total.")
            case 18:
                if (3...6).contains(d) || (d == 2 && rules.dealerHitsSoft17) { return doubleOr("Stand") }
                return advice([2, 7, 8].contains(d) ? "Stand" : "Hit", "Soft 18 depends on the dealer upcard.")
            case 17: if (3...6).contains(d) { return doubleOr("Hit") }
            case 15, 16: if (4...6).contains(d) { return doubleOr("Hit") }
            case 13, 14: if [5, 6].contains(d) { return doubleOr("Hit") }
            default: break
            }
            return advice("Hit", "A low soft hand can improve safely.")
        }
        switch total {
        case 17...: return advice("Stand", "Avoid breaking a strong hard total.")
        case 13...16: return advice((2...6).contains(d) ? "Stand" : "Hit", "Basic strategy for this dealer upcard.")
        case 12: return advice((4...6).contains(d) ? "Stand" : "Hit", "Twelve needs this dealer-upcard distinction.")
        case 11: if d != 11 || rules.dealerHitsSoft17 { return doubleOr("Hit") }
        case 10: if (2...9).contains(d) { return doubleOr("Hit") }
        case 9: if (3...6).contains(d) { return doubleOr("Hit") }
        default: break
        }
        return advice("Hit", "Improve the low hard total.")
    }
}
