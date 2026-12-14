import SwiftUI
import GamePracticeCore

struct GamesView: View {
    @StateObject private var store = GamePracticeStore.shared
    @ObservedObject private var gameWatch = GameWatchController.shared
    @State private var fenDraft = ""
    @State private var moveDraft = ""
    @State private var sourceSquare: String?
    @State private var flipped = false
    @State private var pendingMove: String?
    @State private var showPromotion = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Mode", selection: $store.session.game) {
                        ForEach(PracticeGame.allCases) { Text($0.rawValue).tag($0) }
                    }.pickerStyle(.segmented).disabled(gameWatch.isActive || store.busy)
                    Text("Practice together, with everyone's agreement. Enter or correct the current board or cards below.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                GameWatchControls()
                GameScanControls()
                Group {
                    switch store.session.game {
                    case .chess: chessSection
                    case .poker: pokerSection
                    case .blackjack: blackjackSection
                    }
                }.disabled(gameWatch.isActive || store.busy)
                Section {
                    Button {
                        sourceSquare = nil
                        Task { await store.analyze() }
                    } label: {
                        HStack {
                            if store.busy { ProgressView() }
                            Text(store.busy ? "Analyzing…" : "Analyze entered state")
                        }
                    }.disabled(store.busy || store.visionReviewPending || gameWatch.isActive)
                    if let result = store.feedback {
                        Text(result.spoken).font(.headline).foregroundStyle(result.isError ? Color.orange : Theme.accent)
                        if !result.isError {
                            Button("Read aloud", systemImage: "speaker.wave.2.fill") { TTSService.shared.speak(result.spoken) }
                            Button("Stop speaking", systemImage: "stop.fill") { TTSService.shared.stop() }
                            if let move = result.suggestedMove {
                                Button("Play \(move)") { store.playChess(move) }.disabled(gameWatch.isActive || store.busy)
                            }
                        }
                        Text(result.detail).font(.footnote).foregroundStyle(.secondary)
                    }
                } header: { Text("Coach") } footer: {
                    Text("Photo mode asks you to review a draft. Watch mode announces automatically after matching clear readings. Say “start blackjack watch”, “start poker watch” or “start chess watch” for automatic updates. Say “stop game watch” to end.")
                }
                Section("About") {
                    Text("Calculations run on your iPhone. No PC, API credits or model download needed. Voice recognition and your chosen AI backend may still need internet.")
                    Text("Chess: basic local search, not tournament-strength analysis. Poker: simulated equity against random hands, with ties shared. Blackjack: 4–8 deck US peek basic strategy.")
                    DisclosureGroup("ChessKit license") {
                        Text(Self.chessKitLicense).font(.caption).textSelection(.enabled)
                    }
                }.font(.footnote).foregroundStyle(.secondary)
            }
            .navigationTitle("Games")
            .tint(Theme.accent)
            .onChange(of: store.session.chessFEN) { _, _ in sourceSquare = nil }
            .onChange(of: store.session.game) { _, _ in sourceSquare = nil }
            .confirmationDialog("Promote pawn to", isPresented: $showPromotion, titleVisibility: .visible) {
                ForEach(["q": "Queen", "r": "Rook", "b": "Bishop", "n": "Knight"].sorted(by: { $0.key < $1.key }), id: \.key) { piece in
                    Button(piece.value) { if let pendingMove { store.playChess(pendingMove + piece.key) } }
                }
                Button("Cancel", role: .cancel) { pendingMove = nil }
            }
        }
    }

    private var chessSection: some View {
        Group {
            Section("Chess Coach") {
                Text(store.session.chessFEN.split(separator: " ").dropFirst().first == "w" ? "White to move" : "Black to move")
                    .font(.headline)
                chessBoard
                Text(sourceSquare.map { "Selected \($0). Tap the destination; tap again to deselect." } ?? "Tap a piece, then its destination to record a move.")
                    .font(.caption).foregroundStyle(.secondary)
                HStack {
                    Button("Flip board") { flipped.toggle(); sourceSquare = nil }
                    Spacer()
                    Button("Undo") { store.undoChess() }.disabled(store.session.chessHistory.isEmpty)
                }
                HStack {
                    TextField("Move, e.g. e2e4", text: $moveDraft).textInputAutocapitalization(.never).autocorrectionDisabled()
                    Button("Play") { store.playChess(moveDraft); moveDraft = "" }.disabled(moveDraft.isEmpty)
                }
                Button("New game") { store.importChess(ChessCoach.startingFEN) }
            }
            Section("Import or edit a position") {
                TextField("Complete FEN", text: $fenDraft, axis: .vertical)
                    .font(.system(.caption, design: .monospaced)).textInputAutocapitalization(.never).autocorrectionDisabled()
                HStack {
                    Button("Copy current to editor") { fenDraft = store.session.chessFEN }
                    Spacer()
                    Button("Load FEN") { store.importChess(fenDraft) }.disabled(fenDraft.isEmpty)
                }
                Text(store.session.chessFEN).font(.system(.caption2, design: .monospaced)).textSelection(.enabled)
                Text("FEN includes side to move, castling and en-passant rights. Import clears move history.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var chessBoard: some View {
        let pieces = (try? ChessCoach.squares(store.session.chessFEN)) ?? [:]
        let files = flipped ? Array("hgfedcba") : Array("abcdefgh")
        let ranks = flipped ? Array(1...8) : Array((1...8).reversed())
        let symbols = ["K": "♔", "Q": "♕", "R": "♖", "B": "♗", "N": "♘", "P": "♙",
                       "k": "♚", "q": "♛", "r": "♜", "b": "♝", "n": "♞", "p": "♟"]
        return VStack(spacing: 0) {
            ForEach(ranks, id: \.self) { rank in
                HStack(spacing: 0) {
                    ForEach(Array(files.enumerated()), id: \.offset) { index, file in
                        let square = "\(file)\(rank)"
                        Button { tapSquare(square, pieces: pieces) } label: {
                            ZStack(alignment: .bottomLeading) {
                                Rectangle().fill((Int(file.asciiValue ?? 97) + rank).isMultiple(of: 2) ? Color(red: 0.25, green: 0.39, blue: 0.29) : Color(red: 0.74, green: 0.82, blue: 0.70))
                                Text(symbols[pieces[square] ?? ""] ?? "").font(.system(size: 30)).foregroundStyle(.black)
                                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                                Text(square).font(.system(size: 8)).foregroundStyle(.black.opacity(0.7)).padding(2)
                            }.aspectRatio(1, contentMode: .fit)
                                .overlay { if sourceSquare == square { Rectangle().stroke(Color.yellow, lineWidth: 3) } }
                        }.buttonStyle(.plain).accessibilityLabel("\(square), \(pieces[square] ?? "empty")")
                    }
                }
            }
        }.clipShape(RoundedRectangle(cornerRadius: 8))
    }

    private func tapSquare(_ square: String, pieces: [String: String]) {
        guard let source = sourceSquare else {
            if pieces[square] != nil { sourceSquare = square }
            return
        }
        sourceSquare = nil
        guard source != square else { return }
        let move = source + square
        if let piece = pieces[source], piece.lowercased() == "p",
           (piece == "P" && square.hasSuffix("8") || piece == "p" && square.hasSuffix("1")) {
            pendingMove = move; showPromotion = true
        } else { store.playChess(move) }
    }

    private var pokerSection: some View {
        Section("Texas Hold'em Practice") {
            TextField("Your two cards: As Kh", text: $store.session.pokerHero)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
            TextField("Board: Qs Jh 10d (empty preflop)", text: $store.session.pokerBoard)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
            Text("Suits: c clubs, d diamonds, h hearts, s spades. Separate cards with spaces.")
                .font(.caption).foregroundStyle(.secondary)
            Stepper("Opponents: \(store.session.pokerOpponents)", value: $store.session.pokerOpponents, in: 1...8)
            TextField("Pot including opponent's bet (optional)", text: $store.session.pokerPot).keyboardType(.decimalPad)
            TextField("Amount to call (optional)", text: $store.session.pokerCall).keyboardType(.decimalPad)
            Text("Pot excludes your proposed call. Equity assumes uniformly random opponent hands and no further betting; it is not a prediction of a particular player's cards.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private var blackjackSection: some View {
        Group {
            Section("Blackjack Practice") {
                TextField("Player ranks: A 7 or 10 6", text: $store.session.blackjackPlayer)
                    .textInputAutocapitalization(.characters).autocorrectionDisabled()
                TextField("Dealer upcard: 6 or A", text: $store.session.blackjackDealer)
                    .textInputAutocapitalization(.characters).autocorrectionDisabled()
                Toggle("Hand is after a split", isOn: $store.session.afterSplit)
                    .onChange(of: store.session.afterSplit) { _, split in if !split { store.session.splitAces = false } }
                Toggle(store.session.splitAces ? "Resplitting aces is available" : "Splitting is available", isOn: $store.session.canSplit)
                Toggle("Doubling is available", isOn: $store.session.canDouble)
                if store.session.afterSplit { Toggle("Split ace: one card only", isOn: $store.session.splitAces) }
            }
            Section("Table rules") {
                Picker("Decks", selection: $store.session.blackjackRules.decks) {
                    ForEach([4, 6, 8], id: \.self) { Text("\($0)").tag($0) }
                }
                Toggle("Dealer hits soft 17", isOn: $store.session.blackjackRules.dealerHitsSoft17)
                Toggle("Double after split", isOn: $store.session.blackjackRules.doubleAfterSplit)
                Toggle("Late surrender", isOn: $store.session.blackjackRules.lateSurrender)
                Text("US hole card with dealer peek for blackjack; double on any first two cards. Late surrender follows the dealer check. Other rules need a different strategy.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private static let chessKitLicense = """
    ChessKit — https://github.com/chesskit-app/chesskit-swift
    MIT License
    Copyright (c) 2023 ChessKit (https://github.com/chesskit-app)
    Permission is hereby granted, free of charge, to any person obtaining a copy of this software and associated documentation files (the "Software"), to deal in the Software without restriction, including without limitation the rights to use, copy, modify, merge, publish, distribute, sublicense, and/or sell copies of the Software, and to permit persons to whom the Software is furnished to do so, subject to the following conditions:
    The above copyright notice and this permission notice shall be included in all copies or substantial portions of the Software.
    THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.
    """
}
