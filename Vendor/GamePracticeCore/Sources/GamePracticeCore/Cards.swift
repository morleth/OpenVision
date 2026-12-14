import Foundation

public enum PracticeError: LocalizedError {
    case invalid(String)
    public var errorDescription: String? {
        switch self { case .invalid(let message): return message }
    }
}

public struct PlayingCard: Hashable, Sendable, CustomStringConvertible {
    public let rank: Int
    public let suit: Int
    public var description: String {
        let r = [11: "J", 12: "Q", 13: "K", 14: "A"][rank] ?? String(rank)
        return r + ["c", "d", "h", "s"][suit]
    }
    public static let deck: [PlayingCard] = (2...14).flatMap { rank in
        (0...3).map { PlayingCard(rank: rank, suit: $0) }
    }
    public static func parse(_ text: String) throws -> [PlayingCard] {
        let normalized = text.lowercased().replacingOccurrences(of: "♣", with: "c")
            .replacingOccurrences(of: "♦", with: "d").replacingOccurrences(of: "♥", with: "h")
            .replacingOccurrences(of: "♠", with: "s").replacingOccurrences(of: ",", with: " ")
        let cards = try normalized.split(whereSeparator: { $0.isWhitespace }).map { token in
            let t = String(token)
            guard let last = t.last, let suit = ["c": 0, "d": 1, "h": 2, "s": 3][String(last)] else {
                throw PracticeError.invalid("Use cards such as As Kh 10d, separated by spaces.")
            }
            let r = String(t.dropLast())
            guard let rank = ["a": 14, "k": 13, "q": 12, "j": 11, "t": 10][r] ?? Int(r), (2...14).contains(rank) else {
                throw PracticeError.invalid("Invalid card: \(t). Use ranks 2–10, J, Q, K, A.")
            }
            return PlayingCard(rank: rank, suit: suit)
        }
        guard Set(cards).count == cards.count else { throw PracticeError.invalid("A card appears more than once.") }
        return cards
    }
}
