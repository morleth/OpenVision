import SwiftUI
import PhotosUI
import GamePracticeCore

struct GamePhotoReview: Identifiable {
    let id = UUID()
    let game: PracticeGame
    let image: UIImage
    let capturedAt: Date?
    let observation: GameScanObservation
}

@MainActor
final class GameScanController: ObservableObject {
    static let shared = GameScanController()
    @Published private(set) var busy = false
    @Published private(set) var status = ""
    @Published var review: GamePhotoReview?
    @Published var showGames = false
    private var task: Task<String, Never>?
    private var requestID = UUID()

    func scan(game: PracticeGame, selectedPhoto: Data? = nil) async -> String {
        guard !GameWatchController.shared.isActive else { return "Say stop game watch before starting a separate photo scan." }
        guard !busy, !GamePracticeStore.shared.busy else { return "A game operation is already running." }
        guard SettingsManager.shared.settings.aiBackend == .openAI else {
            status = "Photo reading currently uses your OpenAI connection. Select OpenAI in Settings, or enter the state manually."
            return status
        }
        guard SettingsManager.shared.settings.isOpenAIConfigured else {
            status = "Configure your OpenAI connection in Settings first."
            return status
        }
        review = nil
        let id = UUID()
        requestID = id
        busy = true
        GamePracticeStore.shared.visionReviewPending = true
        let operation = Task { await self.read(game: game, selectedPhoto: selectedPhoto, id: id) }
        task = operation
        let result = await operation.value
        if requestID == id {
            task = nil; busy = false
            GamePracticeStore.shared.visionReviewPending = review != nil
        }
        return result
    }

    private func read(game: PracticeGame, selectedPhoto: Data?, id: UUID) async -> String {
        var image: UIImage?
        var capturedAt: Date?
        do {
            let data: Data
            if let selectedPhoto { data = selectedPhoto }
            else {
                status = "Getting a fresh photo from glasses…"
                data = try await GlassesManager.shared.captureFreshPhoto()
                capturedAt = Date()
            }
            try Task.checkCancellation()
            guard id == requestID else { throw CancellationError() }
            guard data.count <= 25_000_000, let original = UIImage(data: data) else {
                throw PracticeError.invalid("Could not open the photo. Choose an image under 25 MB.")
            }
            // Redrawing strips EXIF/location and bounds upload/memory use. Keep the displayed
            // preview identical to the pixels supplied to the recognizer.
            let scale = min(1, 1600 / max(original.size.width, original.size.height))
            let size = CGSize(width: original.size.width * scale, height: original.size.height * scale)
            let format = UIGraphicsImageRendererFormat(); format.scale = 1
            let resized = UIGraphicsImageRenderer(size: size, format: format).image { _ in
                original.draw(in: CGRect(origin: .zero, size: size))
            }
            guard let jpeg = resized.jpegData(compressionQuality: 0.88), let preview = UIImage(data: jpeg) else {
                throw PracticeError.invalid("Could not prepare the photo.")
            }
            image = preview
            status = "Reading the photo with your OpenAI connection…"
            let reply = try await OpenAIService.shared.inspectGameImage(jpeg,
                instructions: GameScanObservation.instructions(for: game.rawValue.lowercased()))
            try Task.checkCancellation()
            guard id == requestID else { throw CancellationError() }
            let observation = try GameScanObservation.parse(reply, expectedGame: game.rawValue.lowercased())
            review = GamePhotoReview(game: game, image: preview, capturedAt: capturedAt, observation: observation)
            status = "Review and correct the photo draft before analysis."
            return "The photo draft is ready. Review it on your phone before asking for a game hint."
        } catch is CancellationError {
            return "Scan cancelled."
        } catch {
            guard id == requestID else { return "Scan cancelled." }
            status = error.localizedDescription
            if let image {
                // Keep the actual image available for manual correction even when reading fails.
                let observation = GameScanObservation(game: game.rawValue.lowercased(), issue: "Image reading failed: \(error.localizedDescription). Enter the state manually below.")
                review = GamePhotoReview(game: game, image: image, capturedAt: capturedAt, observation: observation)
                return "I captured the image, but couldn't read the game. You can review it and enter the state on your phone."
            }
            return "I couldn't get a photo. The camera error is shown in Games."
        }
    }

    func cancel() {
        guard busy else { return }
        requestID = UUID()
        task?.cancel(); task = nil
        busy = false
        review = nil
        status = "Scan cancelled."
        GamePracticeStore.shared.visionReviewPending = false
    }

    func discardReview() {
        review = nil
        GamePracticeStore.shared.visionReviewPending = busy
    }

    static func requestedGame(for command: String) -> PracticeGame? {
        let text = command.lowercased().split(whereSeparator: { !$0.isLetter }).joined(separator: " ")
        let commands: [String: PracticeGame] = ["scan chess board": .chess, "scan chessboard": .chess,
            "scan poker hand": .poker, "scan blackjack hand": .blackjack, "scan black jack hand": .blackjack]
        let game = commands[text] ?? (text == "scan game" ? GamePracticeStore.shared.session.game : nil)
        return game
    }
}

@MainActor
struct GameScanControls: View {
    @ObservedObject private var watch = GameWatchController.shared
    @ObservedObject private var scan = GameScanController.shared
    @ObservedObject private var store = GamePracticeStore.shared
    @ObservedObject private var glasses = GlassesManager.shared
    @State private var photoItem: PhotosPickerItem?
    @State private var photoLoadID = UUID()
    var body: some View {
        Section {
            Button("Scan with glasses", systemImage: "camera.viewfinder") {
                Task { _ = await scan.scan(game: store.session.game) }
            }.disabled(scan.busy || store.busy || watch.isActive)
            PhotosPicker(selection: $photoItem, matching: .images) {
                Label("Read a selected photo", systemImage: "photo")
            }.disabled(scan.busy || store.busy || watch.isActive)
            if scan.busy {
                ProgressView(scan.status)
                if glasses.isCapturingSnapshot { Text(glasses.cameraStatus).font(.caption) }
                Button("Cancel scan", role: .cancel) { scan.cancel() }
            } else if !scan.status.isEmpty {
                Text(scan.status).font(.footnote).foregroundStyle(.secondary)
            }
            if scan.review != nil {
                Text("An unconfirmed photo draft is open. Confirm it or discard it before game hints.").font(.footnote)
            }
        } header: { Text("Read a board or hand") } footer: {
            Text("Sends the photo to your configured OpenAI connection for recognition. OpenVision keeps the preview only in memory. Review every piece/card; the reader can make mistakes. Selected photos may be old. Keep the iPhone unlocked with OpenVision visible for glasses capture.")
        }
        .onChange(of: photoItem) { _, item in
            guard let item else { return }
            let id = UUID(), game = store.session.game
            photoLoadID = id
            Task {
                guard let data = try? await item.loadTransferable(type: Data.self), photoLoadID == id else { return }
                _ = await scan.scan(game: game, selectedPhoto: data)
                photoItem = nil
            }
        }
    }
}

@MainActor
struct GameScanReviewView: View {
    let photo: GamePhotoReview
    @State private var draft: GameScanObservation
    @State private var reviewed = false
    @State private var metadataConfirmed = false
    @State private var side = ""
    @State private var castling = ""
    @State private var enPassant = ""
    @State private var halfmove = "0"
    @State private var fullmove = "1"
    @State private var opponents: Int
    @State private var afterSplit = false
    @State private var canSplit = true
    @State private var canDouble = true
    @State private var splitAces = false
    @State private var selectedSquare = ""
    @State private var showPiecePicker = false
    @State private var validationError: String?
    @Environment(\.dismiss) private var dismiss

    init(photo: GamePhotoReview) {
        self.photo = photo
        _draft = State(initialValue: photo.observation)
        _opponents = State(initialValue: GamePracticeStore.shared.session.pokerOpponents)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Image(uiImage: photo.image).resizable().scaledToFit().frame(maxHeight: 330)
                    if let date = photo.capturedAt { Text("Glasses photo: \(date.formatted(date: .omitted, time: .standard))") }
                    else { Text("Selected photo. Original capture time is unknown; check that it shows the current game.") }
                }
                if !draft.issues.isEmpty {
                    Section("Reader's uncertainties — correct below") {
                        ForEach(Array(draft.issues.enumerated()), id: \.offset) { _, issue in Text(issue).foregroundStyle(.orange) }
                    }
                }
                if photo.game == .chess { chessFields }
                else if photo.game == .poker {
                    Section("Correct the cards") {
                        TextField("Your two cards: As Kh", text: field(\.hero))
                        TextField("All board cards (empty preflop)", text: field(\.board))
                        Stepper("Opponents: \(opponents)", value: $opponents, in: 1...8)
                    }.textInputAutocapitalization(.never).autocorrectionDisabled()
                } else { blackjackFields }
                Section {
                    Toggle("I checked every piece/card and corrected all uncertainties", isOn: $reviewed)
                    if let validationError { Text(validationError).foregroundStyle(.orange) }
                    Button("Confirm state and analyze") { apply() }
                        .disabled(!reviewed || (photo.game == .chess && !metadataConfirmed))
                } footer: { Text("No recommendation uses this draft until you confirm. Confirmed state replaces the previous \(photo.game.rawValue.lowercased()) position or hand.") }
            }
            .navigationTitle("Review \(photo.game.rawValue)")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Discard") { GameScanController.shared.discardReview(); dismiss() } } }
            .tint(Theme.accent)
            .confirmationDialog("Piece on \(selectedSquare)", isPresented: $showPiecePicker, titleVisibility: .visible) {
                ForEach(Self.pieces, id: \.code) { piece in
                    Button(piece.name) { editPiece(piece.code.isEmpty ? nil : piece.code) }
                }
                Button("Cancel", role: .cancel) {}
            }
        }
    }

    private func field(_ path: WritableKeyPath<GameScanObservation, String?>) -> Binding<String> {
        Binding(get: { draft[keyPath: path] ?? "" }, set: { draft[keyPath: path] = $0; reviewed = false })
    }
    private static let pieces: [(code: String, name: String, symbol: String)] = [
        ("", "Empty square", ""), ("K", "White king", "♔"), ("Q", "White queen", "♕"),
        ("R", "White rook", "♖"), ("B", "White bishop", "♗"), ("N", "White knight", "♘"), ("P", "White pawn", "♙"),
        ("k", "Black king", "♚"), ("q", "Black queen", "♛"), ("r", "Black rook", "♜"),
        ("b", "Black bishop", "♝"), ("n", "Black knight", "♞"), ("p", "Black pawn", "♟")]

    private var chessFields: some View {
        Group {
            Section("Correct the pieces — White's side at bottom") {
                if let squares = try? draft.chessDiagram() { boardDiagram(squares) }
                else { Text("No complete board was read. Correct the placement below or create a blank board.") }
                Text("Tap a square to correct its piece. Check orientation and every square against the photo.").font(.caption)
                TextField("Piece-placement FEN", text: field(\.placement), axis: .vertical)
                    .font(.system(.caption, design: .monospaced)).textInputAutocapitalization(.never).autocorrectionDisabled()
                Button("Create blank board for manual correction") { draft.placement = "8/8/8/8/8/8/8/8"; reviewed = false }
            }
            Section("History the photo cannot establish") {
                Picker("Side to move", selection: $side) {
                    Text("Choose").tag(""); Text("White").tag("w"); Text("Black").tag("b")
                }
                TextField("Castling rights: KQkq, subset, or -", text: $castling).autocorrectionDisabled().textInputAutocapitalization(.never)
                TextField("En-passant target: square, or -", text: $enPassant).autocorrectionDisabled().textInputAutocapitalization(.never)
                TextField("Halfmove clock", text: $halfmove).keyboardType(.numberPad)
                TextField("Move number", text: $fullmove).keyboardType(.numberPad)
                Button("Use starting-position history") { side = "w"; castling = "KQkq"; enPassant = "-"; halfmove = "0"; fullmove = "1" }
                Toggle("I confirmed turn, castling, en passant and counters from the game history", isOn: $metadataConfirmed)
                Text("K/Q: White may castle king/queen side. k/q: Black. Use - only when those rights or an en-passant target are absent. A photo cannot prove prior moves.").font(.caption)
            }
        }
    }

    private func boardDiagram(_ squares: [String: String]) -> some View {
        VStack(spacing: 0) {
            ForEach(Array((1...8).reversed()), id: \.self) { rank in
                HStack(spacing: 0) {
                    ForEach(Array("abcdefgh"), id: \.self) { file in
                        let square = "\(file)\(rank)"
                        Button { selectedSquare = square; showPiecePicker = true } label: {
                            ZStack(alignment: .bottomLeading) {
                                Rectangle().fill((Int(file.asciiValue ?? 97) + rank).isMultiple(of: 2) ? Color(red: 0.25, green: 0.39, blue: 0.29) : Color(red: 0.74, green: 0.82, blue: 0.70))
                                Text(Self.pieces.first(where: { $0.code == squares[square] })?.symbol ?? "")
                                    .font(.system(size: 30)).foregroundStyle(.black).frame(maxWidth: .infinity, maxHeight: .infinity)
                                Text(square).font(.system(size: 8)).foregroundStyle(.black).padding(2)
                            }.aspectRatio(1, contentMode: .fit)
                        }.buttonStyle(.plain).accessibilityLabel("\(square), \(squares[square] ?? "empty")")
                    }
                }
            }
        }
    }

    private var blackjackFields: some View {
        Section("Correct hand and rules") {
            TextField("All player cards: A 7", text: field(\.player)).autocorrectionDisabled()
            TextField("One dealer upcard: 6", text: field(\.dealer)).autocorrectionDisabled()
            Text(GamePracticeStore.shared.session.blackjackRules.summary).font(.caption)
            Toggle("Hand is after a split", isOn: $afterSplit)
                .onChange(of: afterSplit) { _, split in if !split { splitAces = false } }
            Toggle(splitAces ? "Resplitting aces is available" : "Splitting is available", isOn: $canSplit)
            Toggle("Doubling is available", isOn: $canDouble)
            if afterSplit { Toggle("Split ace: one card only", isOn: $splitAces) }
            Text("Table rules come from Games, not the photograph. Discard this draft to change them first.").font(.caption)
        }
    }

    private func editPiece(_ piece: String?) {
        do { try draft.setChessPiece(piece, at: selectedSquare); reviewed = false }
        catch { validationError = error.localizedDescription }
    }
    private func apply() {
        guard reviewed else { return }
        do {
            var session = GamePracticeStore.shared.session
            session.game = photo.game
            switch photo.game {
            case .chess:
                guard let half = Int(halfmove), let full = Int(fullmove) else { throw PracticeError.invalid("Enter valid move counters.") }
                session.chessFEN = try draft.chessFEN(side: side, castling: castling, enPassant: enPassant, halfmove: half, fullmove: full, metadataConfirmed: metadataConfirmed)
                session.chessHistory = []
            case .poker:
                let cards = try draft.pokerCards()
                session.pokerHero = cards.hero; session.pokerBoard = cards.board
                session.pokerOpponents = opponents; session.pokerPot = ""; session.pokerCall = ""
            case .blackjack:
                let cards = try draft.blackjackCards()
                _ = try BlackjackCoach.analyze(player: cards.player, dealer: cards.dealer, rules: session.blackjackRules,
                    afterSplit: afterSplit, canSplit: canSplit, canDouble: canDouble, splitAces: afterSplit && splitAces)
                session.blackjackPlayer = cards.player; session.blackjackDealer = cards.dealer
                session.afterSplit = afterSplit; session.canSplit = canSplit; session.canDouble = canDouble
                session.splitAces = afterSplit && splitAces
            }
            GamePracticeStore.shared.session = session
            GameScanController.shared.discardReview()
            GameScanController.shared.showGames = true
            dismiss()
            Task {
                let answer = await GamePracticeStore.shared.analyze()
                TTSService.shared.speak(answer)
            }
        } catch { validationError = error.localizedDescription }
    }
}
