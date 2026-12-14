import XCTest
@testable import GamePracticeCore

final class GameWatchLogicTests: XCTestCase {
    func testSplitHistoryIsNotGuessedFromReplacementCards() {
        XCTAssertTrue(GameWatchRules.needsSplitContext(previous: [8, 8], previousDealer: 6, hand: [8, 3], dealer: 6, lastAction: "Split", afterSplit: false, confirmed: false))
        XCTAssertFalse(GameWatchRules.needsSplitContext(previous: [8, 3], previousDealer: 6, hand: [8, 3, 4], dealer: 6, lastAction: "Hit", afterSplit: true, confirmed: false))
        XCTAssertTrue(GameWatchRules.needsSplitContext(previous: [8, 3], previousDealer: 6, hand: [8, 3], dealer: 10, lastAction: "Hit", afterSplit: true, confirmed: false))
        XCTAssertFalse(GameWatchRules.needsSplitContext(previous: [8, 8], previousDealer: 6, hand: [8, 3], dealer: 6, lastAction: "Split", afterSplit: false, confirmed: true))
    }

    func testRequiresDistinctFreshAgreeingReadsAndDoesNotRepeat() {
        var gate = GameWatchAgreement()
        XCTAssertFalse(gate.observe(key: "A", capturedAt: 1, now: 2))
        XCTAssertFalse(gate.observe(key: "A", capturedAt: 1, now: 2)) // same image is not corroboration
        XCTAssertFalse(gate.observe(key: "A", capturedAt: 3, now: 4)) // invalid read broke agreement
        XCTAssertTrue(gate.observe(key: "A", capturedAt: 5, now: 6))
        XCTAssertFalse(gate.observe(key: "A", capturedAt: 7, now: 8))
        XCTAssertFalse(gate.observe(key: "B", capturedAt: 9, now: 10))
        XCTAssertTrue(gate.observe(key: "B", capturedAt: 11, now: 12))
    }

    func testUncertainDisagreeingAndStaleViewsDoNotAuthorizeAdvice() {
        var gate = GameWatchAgreement()
        XCTAssertFalse(gate.observe(key: "A", capturedAt: 1, now: 2))
        XCTAssertFalse(gate.observe(key: nil, capturedAt: 3, now: 4))
        XCTAssertFalse(gate.observe(key: "A", capturedAt: 5, now: 6))
        XCTAssertFalse(gate.observe(key: "B", capturedAt: 7, now: 8))
        XCTAssertFalse(gate.observe(key: "B", capturedAt: 9, now: 25))
        XCTAssertFalse(gate.observe(key: "B", capturedAt: 26, now: 27))
        XCTAssertTrue(gate.observe(key: "B", capturedAt: 28, now: 29))
    }

    func testCardOrderDoesNotCreateFakeChangesAndUncertaintyBlocksKey() throws {
        let a = try GameScanObservation.parse(#"{"game":"poker","hero":"As Kh","board":"2c 3d 4s","issues":[]}"#, expectedGame: "poker")
        let b = try GameScanObservation.parse(#"{"game":"poker","hero":"Kh As","board":"4s 2c 3d","issues":[]}"#, expectedGame: "poker")
        XCTAssertEqual(try a.automaticKey(), try b.automaticKey())
        let bad = try GameScanObservation.parse(#"{"game":"blackjack","player":"10 6","dealer":"10","issues":["Dealer card is unclear"]}"#, expectedGame: "blackjack")
        XCTAssertThrowsError(try bad.automaticKey())
    }

    func testChessFollowsOneOrTwoLegalMovesAndRejectsUnrelatedBoard() throws {
        let start = ChessCoach.startingFEN
        let one = try ChessCoach.play(fen: start, move: "e2e4")
        let two = try ChessCoach.play(fen: one, move: "e7e5")
        let oneResult = try ChessCoach.followObservedBoard(fen: start, placement: String(one.split(separator: " ")[0]))
        XCTAssertEqual(oneResult.fen, one); XCTAssertEqual(oneResult.priorPositions, [start])
        let twoResult = try ChessCoach.followObservedBoard(fen: start, placement: String(two.split(separator: " ")[0]))
        XCTAssertEqual(twoResult.fen, two); XCTAssertEqual(twoResult.priorPositions, [start, one])
        XCTAssertThrowsError(try ChessCoach.followObservedBoard(fen: start, placement: "4k3/8/8/8/8/8/8/4K3"))
    }
}
