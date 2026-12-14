import Foundation
import Combine
import GamePracticeCore

enum PracticeGame: String, CaseIterable, Codable, Identifiable, Sendable {
    case chess = "Chess", poker = "Poker", blackjack = "Blackjack"
    var id: String { rawValue }
}

struct PracticeSession: Codable, Equatable, Sendable {
    var game: PracticeGame = .chess
    var chessFEN = ChessCoach.startingFEN
    var chessHistory: [String] = []
    var pokerHero = ""
    var pokerBoard = ""
    var pokerOpponents = 1
    var pokerPot = ""
    var pokerCall = ""
    var blackjackPlayer = ""
    var blackjackDealer = ""
    var blackjackRules = BlackjackRules()
    var afterSplit = false
    var canSplit = true
    var canDouble = true
    var splitAces = false
}

struct PracticeFeedback: Sendable {
    var spoken: String
    var detail: String
    var suggestedMove: String?
    var isError = false
}

@MainActor
final class GamePracticeStore: ObservableObject {
    static let shared = GamePracticeStore()
    private static let storageKey = "openvision.gamePractice.v1"
    @Published var session: PracticeSession {
        didSet {
            feedback = nil
            if let data = try? JSONEncoder().encode(session) { UserDefaults.standard.set(data, forKey: Self.storageKey) }
        }
    }
    @Published private(set) var feedback: PracticeFeedback?
    @Published private(set) var busy = false
    @Published var visionReviewPending = false
    private init() {
        if let data = UserDefaults.standard.data(forKey: Self.storageKey),
           let saved = try? JSONDecoder().decode(PracticeSession.self, from: data) { session = saved }
        else { session = PracticeSession() }
    }

    func showError(_ error: Error) {
        feedback = PracticeFeedback(spoken: error.localizedDescription, detail: "Correct the entered state and try again.", isError: true)
    }
    func playChess(_ move: String) {
        do {
            let previous = session.chessFEN
            let next = try ChessCoach.play(fen: previous, move: move)
            var updated = session
            updated.chessHistory.append(previous)
            updated.chessHistory = Array(updated.chessHistory.suffix(300))
            updated.chessFEN = next
            session = updated
        } catch { showError(error) }
    }
    func undoChess() {
        var updated = session
        guard let previous = updated.chessHistory.popLast() else { return }
        updated.chessFEN = previous
        session = updated
    }
    func importChess(_ fen: String) {
        do {
            let valid = try ChessCoach.validate(fen)
            var updated = session
            updated.chessFEN = valid; updated.chessHistory = []
            session = updated
        } catch { showError(error) }
    }

    @discardableResult
    func analyze() async -> String {
        guard !visionReviewPending else { return "Review or discard the scanned photo before asking for a game hint." }
        guard !busy else { return "Game analysis is already running." }
        let snapshot = session
        busy = true
        defer { busy = false }
        let answer = await Task.detached(priority: .userInitiated) { () -> PracticeFeedback in
            do {
                switch snapshot.game {
                case .chess:
                    // Repetition can be verified for moves played here, but not from a lone FEN.
                    let key = snapshot.chessFEN.split(separator: " ").prefix(4).joined(separator: " ")
                    let repeats = (snapshot.chessHistory + [snapshot.chessFEN]).filter {
                        $0.split(separator: " ").prefix(4).joined(separator: " ") == key
                    }.count
                    if repeats >= 3 { return PracticeFeedback(spoken: "This position has repeated three times. You can claim a draw.", detail: "Based on this session's recorded moves.") }
                    let result = try ChessCoach.analyze(fen: snapshot.chessFEN)
                    return PracticeFeedback(spoken: result.spoken, detail: result.detail, suggestedMove: result.move)
                case .poker:
                    func amount(_ text: String) throws -> Double {
                        if text.trimmingCharacters(in: .whitespaces).isEmpty { return 0 }
                        guard let value = Double(text) else { throw PracticeError.invalid("Enter pot and call amounts as numbers.") }
                        return value
                    }
                    let result = try PokerCoach.analyze(hero: snapshot.pokerHero, board: snapshot.pokerBoard,
                        opponents: snapshot.pokerOpponents, pot: amount(snapshot.pokerPot), call: amount(snapshot.pokerCall))
                    return PracticeFeedback(spoken: result.spoken, detail: result.explanation)
                case .blackjack:
                    let result = try BlackjackCoach.analyze(player: snapshot.blackjackPlayer, dealer: snapshot.blackjackDealer,
                        rules: snapshot.blackjackRules, afterSplit: snapshot.afterSplit, canSplit: snapshot.canSplit,
                        canDouble: snapshot.canDouble, splitAces: snapshot.splitAces)
                    return PracticeFeedback(spoken: result.spoken, detail: snapshot.blackjackRules.summary)
                }
            } catch { return PracticeFeedback(spoken: error.localizedDescription, detail: "Correct the entered state and try again.", isError: true) }
        }.value
        guard session == snapshot else { return "The game inputs changed. Ask for analysis again." }
        feedback = answer
        return answer.spoken
    }

    /// Exact commands work without a language model. Card dictation through natural language
    /// uses game_practice on tool-capable backends; the UI always provides direct input.
    func handleVoiceCommand(_ command: String) async -> String? {
        let text = command.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).joined(separator: " ")
        let starts: [String: PracticeGame] = ["chess coach": .chess, "start chess coach": .chess,
            "poker practice": .poker, "start poker practice": .poker,
            "blackjack practice": .blackjack, "start blackjack practice": .blackjack]
        if let game = starts[text] {
            session.game = game
            return "\(game.rawValue) practice selected. Enter the current state in Games, then say game hint."
        }
        if ["game hint", "analyze game", "analyse game", "best chess move"].contains(text) {
            if text == "best chess move" { session.game = .chess }
            return "Using your entered \(session.game.rawValue.lowercased()) state. " + (await analyze())
        }
        return nil
    }
}
