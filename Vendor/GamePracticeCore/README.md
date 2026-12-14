# On-device game practice

No network, account, model or paid service is required by these calculators.

- Chess: legal moves from ChessKit, with a bounded depth-three alpha-beta coach.
  This is a basic material/position evaluator, not Stockfish. FEN import validates
  structure, kings, pawns, side, castling and en-passant metadata before analysis.
- Texas Hold'em: best five of seven, Monte Carlo showdown equity against uniformly
  random opponent hands; fractional pot shares include ties. No betting model,
  ranges, rake, future betting or fold equity is assumed. Pot includes the opponent's
  current bet but excludes the user's proposed call.
- Blackjack: total-dependent 4–8 deck, US peek basic strategy, any-two-card doubling,
  optional DAS, S17/H17 and late surrender. No single/double-deck or no-hole-card
  strategy. Split-ace restrictions and exhausted splits are explicit hand inputs.

Blackjack reference: https://wizardofodds.com/games/blackjack/strategy/4-decks/
No reference artwork or prose is bundled. Strategy facts are implemented as rules.

## Third-party notice

Vendored ChessKit library source from https://github.com/chesskit-app/chesskit-swift
revision `03873f295bef5caabe40c10949f16b33b5d76fd2` (MIT); copyright and complete license
are in `Vendor/ChessKit-LICENSE.txt`. No CLI or Dye dependency is included.
Local corrections: Board.updateState evaluates the active side on FEN initialization
by treating the opposite side as the previous mover. En-passant capture consumes its
one-turn target and resets the halfmove clock before exporting FEN. Regression coverage includes
FEN checkmate and stalemate, and normal sequential play.

Run `swift test --package-path Vendor/GamePracticeCore -c release` from the app repo.
