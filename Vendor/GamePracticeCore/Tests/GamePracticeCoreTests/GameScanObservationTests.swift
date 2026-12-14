import XCTest
@testable import GamePracticeCore

final class GameScanObservationTests: XCTestCase {
    func testBoardOrientationAndSquareCorrectionsRoundTrip() throws {
        var draft = GameScanObservation(game: "chess", issue: "Manually entered")
        draft.placement = "8/8/8/8/8/8/8/8"
        try draft.setChessPiece("k", at: "e8")
        try draft.setChessPiece("K", at: "e1")
        try draft.setChessPiece("P", at: "a2")
        XCTAssertEqual(draft.placement, "4k3/8/8/8/8/8/P7/4K3")
        XCTAssertEqual(try draft.chessDiagram()["e8"], "k")
        XCTAssertEqual(try draft.chessDiagram()["e1"], "K")
        try draft.setChessPiece(nil, at: "a2")
        XCTAssertEqual(draft.placement, "4k3/8/8/8/8/8/8/4K3")
        XCTAssertThrowsError(try draft.setChessPiece("Q", at: "z9"))
        draft.placement = "9/8/8/8/8/8/8/8"
        XCTAssertThrowsError(try draft.chessDiagram())
    }

    func testJSONDraftCannotSwitchGamesOrUseProse() {
        XCTAssertThrowsError(try GameScanObservation.parse("Move the queen to h7", expectedGame: "chess"))
        XCTAssertThrowsError(try GameScanObservation.parse(#"{"game":"blackjack","player":"10 6","dealer":"10","issues":[]}"#, expectedGame: "poker"))
        XCTAssertThrowsError(try GameScanObservation.parse(#"{"game":"poker","hero":"As Kh","board":""}"#, expectedGame: "poker"))
        XCTAssertThrowsError(try GameScanObservation.parse(#"{"game":"poker","hero":null,"board":null,"issues":[]}"#, expectedGame: "poker"))
    }

    func testUncertainDraftCanBeCorrectedBeforeValidation() throws {
        var draft = try GameScanObservation.parse(#"{"game":"poker","hero":null,"board":null,"issues":["The second hole card is hidden."]}"#, expectedGame: "poker")
        XCTAssertThrowsError(try draft.pokerCards())
        draft.hero = "As Kh"; draft.board = "Qs Jh 10d"
        let cards = try draft.pokerCards()
        XCTAssertEqual(cards.hero, "As Kh"); XCTAssertEqual(cards.board, "Qs Jh 10d")
    }

    func testPokerDraftRejectsDuplicatesAndIncompleteBoard() throws {
        let duplicate = try GameScanObservation.parse(#"{"game":"poker","hero":"As Kh","board":"As 2c 3d","issues":[]}"#, expectedGame: "poker")
        XCTAssertThrowsError(try duplicate.pokerCards())
        let partial = try GameScanObservation.parse(#"{"game":"poker","hero":"As Kh","board":"2c 3d","issues":[]}"#, expectedGame: "poker")
        XCTAssertThrowsError(try partial.pokerCards())
    }

    func testChessNeedsExplicitHistoryMetadataAndValidBoard() throws {
        let placement = "rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR"
        let draft = try GameScanObservation.parse("{\"game\":\"chess\",\"placement\":\"\(placement)\",\"issues\":[]}", expectedGame: "chess")
        XCTAssertThrowsError(try draft.chessFEN(side: "w", castling: "KQkq", enPassant: "-", halfmove: 0, fullmove: 1, metadataConfirmed: false))
        XCTAssertThrowsError(try draft.chessFEN(side: "", castling: "KQkq", enPassant: "-", halfmove: 0, fullmove: 1, metadataConfirmed: true))
        XCTAssertEqual(try draft.chessFEN(side: "w", castling: "KQkq", enPassant: "-", halfmove: 0, fullmove: 1, metadataConfirmed: true), ChessCoach.startingFEN)
        var malformed = draft; malformed.placement = "8/8/8/8/8/8/8/8"
        XCTAssertThrowsError(try malformed.chessFEN(side: "w", castling: "-", enPassant: "-", halfmove: 0, fullmove: 1, metadataConfirmed: true))
    }

    func testBlackjackRolesAndRanksMustBeComplete() throws {
        let draft = try GameScanObservation.parse("```json\n{\"game\":\"blackjack\",\"player\":\"A 7\",\"dealer\":\"6\",\"issues\":[]}\n```", expectedGame: "blackjack")
        XCTAssertEqual(try draft.blackjackCards().player, "A 7")
        var bad = draft; bad.dealer = "6 K"
        XCTAssertThrowsError(try bad.blackjackCards())
        bad.dealer = "?"
        XCTAssertThrowsError(try bad.blackjackCards())
    }
}
