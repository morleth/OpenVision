import Foundation
import GamePracticeCore

struct GamePracticeTool: NativeTool {
    let name = "game_practice"
    let description = "Local chess, Texas Hold'em and blackjack practice calculator. Uses entered state, never a camera. Actions: analyze saved state, replace state with set, or play a chess move. For set, require full FEN for chess, both hero AND board (empty preflop) for poker, or both player AND dealer for blackjack. Repeat interpreted state before advice. Never infer missing cards, castling rights, board updates or rule changes from prior conversation. Rules are configured on Games screen. Keep recommendations to one short sentence; identify random-hand equity assumptions."
    let parametersSchema: [String: Any] = [
        "type": "object",
        "properties": [
            "game": ["type": "string", "enum": ["chess", "poker", "blackjack"]],
            "action": ["type": "string", "enum": ["analyze", "set", "move", "status"]],
            "fen": ["type": "string", "description": "Complete six-field chess FEN; do not guess missing metadata."],
            "move": ["type": "string", "description": "Coordinate move such as e2e4 or a7a8q."],
            "hero": ["type": "string", "description": "Two Hold'em cards with suits: As Kh."],
            "board": ["type": "string", "description": "All current community cards with suits; empty string preflop."],
            "opponents": ["type": "integer", "minimum": 1, "maximum": 8],
            "player": ["type": "string", "description": "All blackjack player ranks: A 7; no suits."],
            "dealer": ["type": "string", "description": "One dealer upcard rank: 6 or A."]
        ],
        "required": ["game", "action"]
    ]

    func execute(args: [String: Any]) async throws -> String {
        let gameName = args["game"] as? String ?? ""
        guard let game = PracticeGame.allCases.first(where: { $0.rawValue.lowercased() == gameName.lowercased() }) else {
            throw PracticeError.invalid("Choose chess, poker or blackjack.")
        }
        let action = args["action"] as? String ?? "status"
        return try await Self.perform(game: game, action: action, args: args)
    }

    @MainActor
    private static func perform(game: PracticeGame, action: String, args: [String: Any]) async throws -> String {
        let store = GamePracticeStore.shared
        guard !GameWatchController.shared.isActive else { return "Automatic game watch is active. Stop game watch before replacing state with this tool." }
        guard !store.busy else { return "Game analysis is already running." }
        var updated = store.session
        updated.game = game
        if action == "set" {
            switch game {
            case .chess:
                guard let fen = args["fen"] as? String else { throw PracticeError.invalid("Provide the complete chess FEN or enter the board in Games.") }
                updated.chessFEN = try ChessCoach.validate(fen); updated.chessHistory = []
            case .poker:
                guard let hero = args["hero"] as? String, let board = args["board"] as? String else { throw PracticeError.invalid("Provide both hole cards and the complete current board, with suits.") }
                _ = try PlayingCard.parse(hero + " " + board)
                updated.pokerHero = hero; updated.pokerBoard = board
                updated.pokerOpponents = args["opponents"] as? Int ?? 1
                updated.pokerPot = ""; updated.pokerCall = ""
            case .blackjack:
                guard let player = args["player"] as? String, let dealer = args["dealer"] as? String else { throw PracticeError.invalid("Provide all player cards and the dealer upcard.") }
                _ = try BlackjackCoach.ranks(player); _ = try BlackjackCoach.ranks(dealer)
                updated.blackjackPlayer = player; updated.blackjackDealer = dealer
                updated.afterSplit = false; updated.canSplit = true; updated.canDouble = true; updated.splitAces = false
            }
        } else if action == "move" {
            guard game == .chess, let move = args["move"] as? String else { throw PracticeError.invalid("Move requires chess and a coordinate move.") }
            let next = try ChessCoach.play(fen: updated.chessFEN, move: move)
            updated.chessHistory.append(updated.chessFEN)
            updated.chessHistory = Array(updated.chessHistory.suffix(300))
            updated.chessFEN = next
        } else if !["status", "analyze"].contains(action) {
            throw PracticeError.invalid("Unknown game action.")
        }
        store.session = updated
        let state: String
        switch game {
        case .chess: state = "Entered FEN: \(updated.chessFEN)."
        case .poker: state = "Entered Hold'em cards: \(updated.pokerHero); board: \(updated.pokerBoard.isEmpty ? "preflop" : updated.pokerBoard); \(updated.pokerOpponents) random opponents."
        case .blackjack: state = "Entered player: \(updated.blackjackPlayer); dealer: \(updated.blackjackDealer). \(updated.blackjackRules.summary)"
        }
        if action == "status" || action == "move" { return state }
        // State replacement is a draft: get user confirmation before analyzing it.
        if action == "set" { return state + " Ask the user to confirm this state, then call analyze. This is manual input; no photo was used." }
        return state + " " + (await store.analyze()) + " Use the tool's result; do not invent a different move or claim a camera scan."
    }
}
