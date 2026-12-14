import Foundation
import ChessKit

public struct ChessAdvice: Sendable {
    public let move: String?
    public let spoken: String
    public let detail: String
    public let depth: Int
}

public enum ChessCoach {
    public static let startingFEN = "rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1"

    /// ChessKit's parser is permissive; validate untrusted FEN before constructing a Board.
    private static func position(_ fen: String) throws -> Position {
        let parts = fen.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        guard parts.count == 6, ["w", "b"].contains(parts[1]),
              let half = Int(parts[4]), (0...10000).contains(half),
              let full = Int(parts[5]), (1...10000).contains(full) else {
            throw PracticeError.invalid("FEN needs six fields: board, w/b, castling, en passant, halfmove, fullmove.")
        }
        let rows = parts[0].split(separator: "/", omittingEmptySubsequences: false)
        guard rows.count == 8 else { throw PracticeError.invalid("FEN needs eight ranks.") }
        for row in rows {
            var width = 0
            for character in row {
                if let n = character.wholeNumberValue, (1...8).contains(n), character.isASCII { width += n }
                else if "prnbqkPRNBQK".contains(character) { width += 1 }
                else { throw PracticeError.invalid("FEN contains an invalid piece or empty-square count.") }
            }
            guard width == 8 else { throw PracticeError.invalid("Each FEN rank must contain eight squares.") }
        }
        guard let p = Position(fen: parts.joined(separator: " ")) else { throw PracticeError.invalid("Cannot read this FEN.") }
        for color in Piece.Color.allCases {
            let pieces = p.pieces.filter { $0.color == color }
            guard pieces.filter({ $0.kind == .king }).count == 1, pieces.count <= 16,
                  pieces.filter({ $0.kind == .pawn }).count <= 8 else {
                throw PracticeError.invalid("Each side needs exactly one king and at most sixteen pieces/eight pawns.")
            }
        }
        guard !p.pieces.contains(where: { $0.kind == .pawn && [1, 8].contains($0.square.rank.value) }) else {
            throw PracticeError.invalid("Promote pawns on the first or eighth rank before analysis.")
        }
        let rights = parts[2]
        guard rights == "-" || (!rights.isEmpty && rights.allSatisfy({ "KQkq".contains($0) }) && Set(rights).count == rights.count) else {
            throw PracticeError.invalid("Castling rights must be KQkq or -.")
        }
        for (symbol, kingSquare, rookSquare, color) in [
            ("K", "e1", "h1", Piece.Color.white), ("Q", "e1", "a1", .white),
            ("k", "e8", "h8", .black), ("q", "e8", "a8", .black)
        ] where rights.contains(symbol) {
            guard p.piece(at: Square(kingSquare))?.kind == .king,
                  p.piece(at: Square(kingSquare))?.color == color,
                  p.piece(at: Square(rookSquare))?.kind == .rook,
                  p.piece(at: Square(rookSquare))?.color == color else {
                throw PracticeError.invalid("Castling rights do not match the king and rook positions.")
            }
        }
        if parts[3] != "-" {
            let ep = parts[3], rank = p.sideToMove == .white ? "6" : "3"
            guard ep.count == 2, ep.first.map({ "abcdefgh".contains($0) }) == true,
                  ep.hasSuffix(rank) else { throw PracticeError.invalid("En-passant target does not match the side to move.") }
            let target = Square(ep), pawn = Square(target.file, .init(p.sideToMove == .white ? 5 : 4))
            let origin = Square(target.file, .init(p.sideToMove == .white ? 7 : 2))
            guard half == 0, p.piece(at: target) == nil, p.piece(at: origin) == nil,
                  p.piece(at: pawn)?.kind == .pawn, p.piece(at: pawn)?.color == p.sideToMove.opposite else {
                throw PracticeError.invalid("En-passant metadata does not match the last pawn move.")
            }
        }
        let inactiveKing = p.pieces.first { $0.kind == .king && $0.color != p.sideToMove }!
        guard !isAttacked(inactiveKing.square, by: p.sideToMove, in: p) else {
            throw PracticeError.invalid("The side that just moved cannot leave its own king in check. Check side-to-move and pieces.")
        }
        return p
    }

    private static func isAttacked(_ square: Square, by color: Piece.Color, in p: Position) -> Bool {
        for piece in p.pieces where piece.color == color {
            let dx = square.file.number - piece.square.file.number
            let dy = square.rank.value - piece.square.rank.value
            switch piece.kind {
            case .pawn: if abs(dx) == 1 && dy == (color == .white ? 1 : -1) { return true }
            case .knight: if [abs(dx), abs(dy)].sorted() == [1, 2] { return true }
            case .king: if max(abs(dx), abs(dy)) == 1 { return true }
            default:
                let diagonal = abs(dx) == abs(dy) && dx != 0
                let straight = (dx == 0) != (dy == 0)
                let appropriate = piece.kind == .queen ? (diagonal || straight) : piece.kind == .rook ? straight : diagonal
                if appropriate {
                    let steps = max(abs(dx), abs(dy)), sx = dx.signum(), sy = dy.signum()
                    let blocked = (1..<steps).contains { step in
                        p.piece(at: Square(.init(piece.square.file.number + sx * step), .init(piece.square.rank.value + sy * step))) != nil
                    }
                    if !blocked { return true }
                }
            }
        }
        return false
    }

    public static func validate(_ fen: String) throws -> String { try position(fen).fen }

    public static func squares(_ fen: String) throws -> [String: String] {
        let p = try position(fen)
        return Dictionary(uniqueKeysWithValues: p.pieces.map { piece in
            let code = piece.kind == .pawn ? "p" : piece.kind.rawValue.lowercased()
            return (piece.square.notation, piece.color == .white ? code.uppercased() : code)
        })
    }

    private struct Candidate {
        let start: Square
        let end: Square
        let promotion: Piece.Kind?
        var uci: String { start.notation + end.notation + (promotion?.rawValue.lowercased() ?? "") }
    }
    private static func candidates(_ board: Board) -> [Candidate] {
        board.position.pieces.filter { $0.color == board.position.sideToMove }.flatMap { piece in
            board.legalMoves(forPieceAt: piece.square).flatMap { end -> [Candidate] in
                if piece.kind == .pawn && [1, 8].contains(end.rank.value) {
                    return [Piece.Kind.queen, .rook, .bishop, .knight].map { Candidate(start: piece.square, end: end, promotion: $0) }
                }
                return [Candidate(start: piece.square, end: end, promotion: nil)]
            }
        }.sorted {
            let left = board.position.piece(at: $0.end).map { value($0.kind) } ?? 0
            let right = board.position.piece(at: $1.end).map { value($0.kind) } ?? 0
            return left == right ? $0.uci < $1.uci : left > right
        }
    }
    private static func applying(_ candidate: Candidate, to board: Board) -> Board {
        var copy = board
        if let move = copy.move(pieceAt: candidate.start, to: candidate.end), let promotion = candidate.promotion {
            copy.completePromotion(of: move, to: promotion)
        }
        return copy
    }

    public static func legalMoves(fen: String) throws -> [String] {
        candidates(Board(position: try position(fen))).map(\.uci)
    }

    public struct ObservedTransition: Sendable {
        public let fen: String
        public let priorPositions: [String]
    }

    /// Track at most two legal plies from a known position. A camera never supplies
    /// castling/en-passant history or whose turn it is by guessing.
    public static func followObservedBoard(fen: String, placement: String) throws -> ObservedTransition {
        var observation = GameScanObservation(game: "chess", issue: "")
        observation.placement = placement
        let expected = try observation.chessDiagram()
        let board = Board(position: try position(fen))
        func matches(_ board: Board) -> Bool {
            var actual: [String: String] = [:]
            for piece in board.position.pieces {
                let code = piece.kind == .pawn ? "p" : piece.kind.rawValue.lowercased()
                actual[piece.square.notation] = piece.color == .white ? code.uppercased() : code
            }
            return actual == expected
        }
        if matches(board) { return ObservedTransition(fen: board.position.fen, priorPositions: []) }
        var frontier: [(Board, [String])] = [(board, [])]
        for _ in 1...2 {
            var next: [(Board, [String])] = []
            var found: [String: [String]] = [:]
            for (current, history) in frontier {
                switch current.state { case .checkmate, .draw: continue; default: break }
                for move in candidates(current) {
                    let changed = applying(move, to: current)
                    let prior = history + [current.position.fen]
                    if matches(changed) { found[changed.position.fen] = prior }
                    next.append((changed, prior))
                }
            }
            if found.count == 1, let result = found.first { return ObservedTransition(fen: result.key, priorPositions: result.value) }
            if found.count > 1 { break }
            frontier = next
        }
        throw PracticeError.invalid("The board doesn't match the known game. Start a new chess game or set the position once before watching.")
    }
    public static func play(fen: String, move: String) throws -> String {
        let board = Board(position: try position(fen))
        if case .draw = board.state { throw PracticeError.invalid("This position is drawn. Start a new position to continue.") }
        let text = move.lowercased().filter { !$0.isWhitespace && $0 != "-" }
        guard let candidate = candidates(board).first(where: { $0.uci == text }) else {
            throw PracticeError.invalid("Illegal move. Use source and destination, such as e2e4; add q/r/b/n for promotion.")
        }
        return applying(candidate, to: board).position.fen
    }

    private static func value(_ kind: Piece.Kind) -> Int {
        switch kind { case .pawn: 100; case .knight: 320; case .bishop: 330; case .rook: 500; case .queen: 900; case .king: 0 }
    }
    private static func evaluate(_ board: Board, ply: Int) -> Int {
        if case .checkmate = board.state { return -100000 + ply }
        if case .draw = board.state { return 0 }
        var score = 0
        for piece in board.position.pieces {
            let file = piece.square.file.number, rank = piece.square.rank.value
            let center = 7 - abs(2 * file - 9) / 2 - abs(2 * rank - 9) / 2
            let advance = piece.color == .white ? rank - 2 : 7 - rank
            let bonus = piece.kind == .pawn ? advance * 5 : [.knight, .bishop].contains(piece.kind) ? center * 8 : 0
            score += (value(piece.kind) + bonus) * (piece.color == board.position.sideToMove ? 1 : -1)
        }
        return score
    }
    private enum SearchLimit: Error { case reached }
    private static func search(_ board: Board, depth: Int, alpha: Int, beta: Int, ply: Int,
                               nodes: inout Int, deadline: Date) throws -> Int {
        nodes += 1
        if nodes > 12000 || Date() > deadline { throw SearchLimit.reached }
        if depth == 0 { return evaluate(board, ply: ply) }
        switch board.state { case .checkmate, .draw: return evaluate(board, ply: ply); default: break }
        let moves = candidates(board)
        if moves.isEmpty { return evaluate(board, ply: ply) }
        var best = -1000000, bound = alpha
        for move in moves {
            let score = try -search(applying(move, to: board), depth: depth - 1, alpha: -beta, beta: -bound, ply: ply + 1, nodes: &nodes, deadline: deadline)
            best = max(best, score); bound = max(bound, score)
            if bound >= beta { break }
        }
        return best
    }

    public static func analyze(fen: String) throws -> ChessAdvice {
        let board = Board(position: try position(fen))
        if case .checkmate = board.state { return ChessAdvice(move: nil, spoken: "Checkmate. No legal move remains.", detail: "The side to move is checkmated.", depth: 0) }
        if case .draw(let reason) = board.state { return ChessAdvice(move: nil, spoken: "Draw: \(reason.rawValue).", detail: "No recommendation for a finished position.", depth: 0) }
        let moves = candidates(board)
        guard var bestMove = moves.first else { throw PracticeError.invalid("No legal move is available.") }
        var completed = 0, nodes = 0
        let deadline = Date().addingTimeInterval(2)
        for depth in 1...3 {
            do {
                var currentBest = moves[0], best = -1000000
                for move in moves {
                    let score = try -search(applying(move, to: board), depth: depth - 1, alpha: -1000000, beta: -best, ply: 1, nodes: &nodes, deadline: deadline)
                    if score > best { best = score; currentBest = move }
                }
                bestMove = currentBest; completed = depth
            } catch SearchLimit.reached { break }
        }
        let piece = board.position.piece(at: bestMove.start)!
        let after = applying(bestMove, to: board)
        let reason: String
        switch after.state {
        case .checkmate: reason = "That is checkmate."
        case .check: reason = "Give check."
        default: reason = board.position.piece(at: bestMove.end) != nil ? "Capture the opposing piece." : "Improve material and piece activity."
        }
        let promotion = bestMove.promotion.map { " Promote to \($0.description.lowercased())." } ?? ""
        return ChessAdvice(move: bestMove.uci,
            spoken: "\(piece.kind.description) \(bestMove.start.notation) to \(bestMove.end.notation).\(promotion) \(reason)",
            detail: "Basic local coach: completed \(completed)-ply search, \(nodes) nodes; material and piece activity. Limited tactical depth. FEN has no repetition history; verify repetition separately.", depth: completed)
    }
}
