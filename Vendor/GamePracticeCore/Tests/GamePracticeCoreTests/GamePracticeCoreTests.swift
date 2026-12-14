import XCTest
@testable import GamePracticeCore

final class GamePracticeCoreTests: XCTestCase {
    func testChessStartingPositionAndPerftTwo() throws {
        let moves = try ChessCoach.legalMoves(fen: ChessCoach.startingFEN)
        XCTAssertEqual(moves.count, 20)
        var leaves = 0
        for move in moves {
            let next = try ChessCoach.play(fen: ChessCoach.startingFEN, move: move)
            leaves += try ChessCoach.legalMoves(fen: next).count
        }
        XCTAssertEqual(leaves, 400)
        XCTAssertThrowsError(try ChessCoach.play(fen: ChessCoach.startingFEN, move: "e7e5"))
        XCTAssertThrowsError(try ChessCoach.play(fen: ChessCoach.startingFEN, move: "e2e5"))
    }

    func testChessSpecialMovesAndKingSafety() throws {
        let castle = "r3k2r/8/8/8/8/8/8/R3K2R w KQkq - 0 1"
        let castled = try ChessCoach.squares(ChessCoach.play(fen: castle, move: "e1g1"))
        XCTAssertEqual(castled["g1"], "K"); XCTAssertEqual(castled["f1"], "R"); XCTAssertNil(castled["h1"])
        let ep = "4k3/8/8/3pP3/8/8/8/4K3 w - d6 0 2"
        let captured = try ChessCoach.squares(ChessCoach.play(fen: ep, move: "e5d6"))
        XCTAssertEqual(captured["d6"], "P"); XCTAssertNil(captured["d5"])
        let promoted = try ChessCoach.squares(ChessCoach.play(fen: "4k3/P7/8/8/8/8/8/4K3 w - - 0 1", move: "a7a8n"))
        XCTAssertEqual(promoted["a8"], "N")
        let pinned = "4r1k1/8/8/8/8/8/4R3/4K3 w - - 0 1"
        XCTAssertThrowsError(try ChessCoach.play(fen: pinned, move: "e2f2"))
    }

    func testChessImportedMateStalemateAndMatingAdvice() throws {
        let mate = try ChessCoach.analyze(fen: "7k/6Q1/5K2/8/8/8/8/8 b - - 0 1")
        XCTAssertNil(mate.move); XCTAssertTrue(mate.spoken.contains("Checkmate"))
        let stale = try ChessCoach.analyze(fen: "7k/5K2/6Q1/8/8/8/8/8 b - - 0 1")
        XCTAssertNil(stale.move); XCTAssertTrue(stale.spoken.contains("stalemate"))
        let fen = "7k/8/5KQ1/8/8/8/8/8 w - - 0 1"
        let advice = try ChessCoach.analyze(fen: fen)
        let final = try ChessCoach.play(fen: fen, move: XCTUnwrap(advice.move))
        XCTAssertTrue(try ChessCoach.analyze(fen: final).spoken.contains("Checkmate"))
    }

    func testChessRejectsMalformedAndImpossibleMetadata() {
        for fen in ["8/8/8/8/8/8/8/8 w - - 0 1", "9/8/8/8/8/8/4k3/4K3 w - - 0 1",
                    "4k3/8/8/8/8/8/8/4K3 x - - 0 1", "4k3/8/8/8/8/8/8/4K3 w K - 0 1",
                    "4k3/8/8/8/8/8/8/4K3 w - d6 0 1", "4k3/8/8/8/8/8/8/4K3 w - - -1 1",
                    "4k3/8/8/8/8/8/4K3/4P3 w - - 0 1"] {
            XCTAssertThrowsError(try ChessCoach.validate(fen), fen)
        }
    }

    func testPokerAllCategoriesAndWheel() throws {
        let hands = ["As Kd 9c 7h 3s", "As Ad 9c 7h 3s", "As Ad 9c 9h 3s",
                     "As Ad Ac 7h 3s", "As 2d 3c 4h 5s", "As Js 9s 7s 3s",
                     "As Ad Ac 7h 7s", "As Ad Ac Ah 3s", "9s Ts Js Qs Ks"]
        for (category, hand) in hands.enumerated() {
            XCTAssertEqual(try PokerCoach.rank(PlayingCard.parse(hand)).category, category)
        }
        let wheel = try PokerCoach.rank(PlayingCard.parse(hands[4]))
        let sixHigh = try PokerCoach.rank(PlayingCard.parse("2s 3h 4c 5d 6s"))
        XCTAssertLessThan(wheel, sixHigh)
    }

    func testPokerBestFiveAndKickers() throws {
        let trips = try PokerCoach.rank(PlayingCard.parse("As Ah Ad Ks Kh Kd 2c"))
        XCTAssertEqual(trips.category, 6); XCTAssertEqual(trips.kickers, [14, 13])
        let pairs = try PokerCoach.rank(PlayingCard.parse("As Ah Ks Kh Qs Qh 2c"))
        XCTAssertEqual(pairs.kickers, [14, 13, 12])
        XCTAssertGreaterThan(try PokerCoach.rank(PlayingCard.parse("As Ah Ks Qh 9c")),
                             try PokerCoach.rank(PlayingCard.parse("Ad Ac Kc Jh Ts")))
        XCTAssertEqual(try PokerCoach.rank(PlayingCard.parse("As Ah Ks Kh 2c 3d Qh")), pairs)
    }

    func testPokerEquityTiesNutsAndPotOdds() throws {
        let tie = try PokerCoach.analyze(hero: "2c 3d", board: "As Ks Qs Js Ts", opponents: 2, pot: 100, call: 50, trials: 100, seed: 7)
        XCTAssertEqual(tie.equity, 1.0 / 3, accuracy: 0.00001)
        XCTAssertEqual(try XCTUnwrap(tie.requiredEquity), 1.0 / 3, accuracy: 0.00001)
        let nuts = try PokerCoach.analyze(hero: "As Ks", board: "Qs Js Ts 2d 3c", trials: 100, seed: 8)
        XCTAssertEqual(nuts.equity, 1)
        let aces = try PokerCoach.analyze(hero: "As Ah", board: "", trials: 1000, seed: 42)
        XCTAssertEqual(aces.equity, 0.852, accuracy: 0.06)
    }

    func testPokerRejectsBadInputs() {
        XCTAssertThrowsError(try PokerCoach.analyze(hero: "As As", board: ""))
        XCTAssertThrowsError(try PokerCoach.analyze(hero: "As Kh", board: "As 2c 3d"))
        XCTAssertThrowsError(try PokerCoach.analyze(hero: "As Kh", board: "2c 3d"))
        XCTAssertThrowsError(try PokerCoach.analyze(hero: "As Kh", board: "", opponents: 0))
        XCTAssertThrowsError(try PokerCoach.analyze(hero: "As Kh", board: "", call: .nan))
    }

    func testBlackjackHardSoftAndPairs() throws {
        for (player, dealer, expected) in [("10 6", "10", "Hit"), ("10 6", "6", "Stand"),
            ("10 2", "3", "Hit"), ("10 2", "4", "Stand"), ("5 6", "6", "Double"),
            ("A 7", "3", "Double"), ("A 7", "2", "Stand"), ("A 7", "9", "Hit"),
            ("8 8", "10", "Split"), ("A A", "A", "Split"), ("9 9", "7", "Stand"),
            ("9 9", "9", "Split"), ("5 5", "9", "Double"), ("10 10", "6", "Stand")] {
            XCTAssertEqual(try BlackjackCoach.analyze(player: player, dealer: dealer).action, expected, "\(player) vs \(dealer)")
        }
        let multiAce = try BlackjackCoach.analyze(player: "A A 9", dealer: "10")
        XCTAssertEqual(multiAce.total, 21); XCTAssertTrue(multiAce.soft)
        XCTAssertEqual(try BlackjackCoach.analyze(player: "A 6 10", dealer: "10").action, "Stand")
    }

    func testBlackjackRuleChangesAndUnavailableActions() throws {
        var rules = BlackjackRules()
        XCTAssertEqual(try BlackjackCoach.analyze(player: "5 6", dealer: "A", rules: rules).action, "Hit")
        rules.dealerHitsSoft17 = true
        XCTAssertEqual(try BlackjackCoach.analyze(player: "5 6", dealer: "A", rules: rules).action, "Double")
        XCTAssertEqual(try BlackjackCoach.analyze(player: "A 7", dealer: "2", rules: rules).action, "Double")
        XCTAssertEqual(try BlackjackCoach.analyze(player: "A 8", dealer: "6", rules: rules).action, "Double")
        rules.lateSurrender = true
        XCTAssertEqual(try BlackjackCoach.analyze(player: "8 8", dealer: "A", rules: rules).action, "Surrender")
        XCTAssertEqual(try BlackjackCoach.analyze(player: "10 7", dealer: "A", rules: rules).action, "Surrender")
        rules.dealerHitsSoft17 = false
        XCTAssertEqual(try BlackjackCoach.analyze(player: "8 8", dealer: "10", rules: rules).action, "Split")
        XCTAssertEqual(try BlackjackCoach.analyze(player: "10 6", dealer: "10", rules: rules).action, "Surrender")
        XCTAssertEqual(try BlackjackCoach.analyze(player: "A 7", dealer: "3", canDouble: false).action, "Stand")
        XCTAssertEqual(try BlackjackCoach.analyze(player: "5 6", dealer: "6", canDouble: false).action, "Hit")
        rules.doubleAfterSplit = false
        XCTAssertEqual(try BlackjackCoach.analyze(player: "2 2", dealer: "3", rules: rules).action, "Hit")
        XCTAssertEqual(try BlackjackCoach.analyze(player: "5 6", dealer: "6", rules: rules, afterSplit: true).action, "Hit")
        XCTAssertEqual(try BlackjackCoach.analyze(player: "A 2", dealer: "6", afterSplit: true, splitAces: true).action, "Stand")
        XCTAssertEqual(try BlackjackCoach.analyze(player: "A A", dealer: "6", afterSplit: true, splitAces: true).action, "Split")
        XCTAssertEqual(try BlackjackCoach.analyze(player: "A A", dealer: "6", afterSplit: true, canSplit: false, splitAces: true).action, "Stand")
    }
}
