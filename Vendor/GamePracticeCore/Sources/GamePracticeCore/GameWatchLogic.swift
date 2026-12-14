import Foundation

public enum GameWatchRules {
    public static func needsSplitContext(previous: [Int]?, previousDealer: Int?, hand: [Int], dealer: Int,
                                          lastAction: String?, afterSplit: Bool, confirmed: Bool) -> Bool {
        guard !confirmed, let previous, lastAction == "Split" || afterSplit else { return false }
        var remainder = hand
        let extendsHand = previous.allSatisfy { rank in
            guard let i = remainder.firstIndex(of: rank) else { return false }
            remainder.remove(at: i); return true
        }
        return !extendsHand || (previousDealer != nil && previousDealer != dealer)
    }
}

/// Two independent, recent, agreeing image reads are needed before an automatic update.
/// Invalid/old reads break agreement; repeating an already announced state stays silent.
public struct GameWatchAgreement: Sendable {
    private var candidate: String?
    private var lastCapture = -Double.infinity
    private var lastAnnounced: String?
    public init() {}
    public mutating func observe(key: String?, capturedAt: Double, now: Double) -> Bool {
        guard capturedAt > lastCapture, now >= capturedAt, now - capturedAt <= 12 else { candidate = nil; return false }
        lastCapture = capturedAt
        guard let key else { candidate = nil; return false }
        guard key == candidate else { candidate = key; return false }
        guard key != lastAnnounced else { return false }
        lastAnnounced = key
        return true
    }
    public mutating func reset() { candidate = nil; lastAnnounced = nil; lastCapture = -.infinity }
    public mutating func retryCurrent() { candidate = nil; lastAnnounced = nil }
}

extension GameScanObservation {
    public func automaticKey() throws -> String {
        guard issues.isEmpty else { throw PracticeError.invalid("The image reader reported uncertainty.") }
        switch game {
        case "poker":
            let cards = try pokerCards()
            return "poker:" + (try PlayingCard.parse(cards.hero)).map(\.description).sorted().joined(separator: " ")
                + ":" + (try PlayingCard.parse(cards.board)).map(\.description).sorted().joined(separator: " ")
        case "blackjack":
            let cards = try blackjackCards()
            return "blackjack:" + (try BlackjackCoach.ranks(cards.player)).sorted().map(String.init).joined(separator: ",")
                + ":" + (try BlackjackCoach.ranks(cards.dealer)).map(String.init).joined()
        case "chess":
            return "chess:" + (try chessDiagram()).sorted(by: { $0.key < $1.key }).map { $0.key + $0.value }.joined(separator: ",")
        default: throw PracticeError.invalid("Unknown game.")
        }
    }
}
