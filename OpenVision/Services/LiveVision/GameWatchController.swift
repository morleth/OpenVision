import Foundation
import SwiftUI
import Combine
import GamePracticeCore

/// An explicit, user-started camera/microphone session. Recognition runs serially,
/// no more than once per six seconds; advice requires two recent agreeing views.
@MainActor
final class GameWatchController: ObservableObject {
    static let shared = GameWatchController()
    @Published private(set) var isActive = false
    @Published private(set) var isStarting = false
    @Published private(set) var status = "Not watching"
    @Published private(set) var lastAdvice = ""
    @Published private(set) var game: PracticeGame = .blackjack
    private var loop: Task<Void, Never>?
    private var generation = UUID()
    private var observationEpoch = 0
    private var gate = GameWatchAgreement()
    private var configuration = PracticeSession()
    private var lastPlayer: [Int]?
    private var lastDealer: Int?
    private var lastBlackjackAction: String?
    private var awaitingSplitContext = false
    private var splitContextConfirmed = false
    private var splitPromptSpoken = false
    private var speakingToken: AnyCancellable?
    private var lastVoiceCommand = ""
    private var lastVoiceTime = Date.distantPast

    private init() {
        speakingToken = TTSService.shared.$isSpeaking.removeDuplicates().sink { [weak self] speaking in
            guard let self, self.isActive else { return }
            VoiceCommandService.shared.isBargeInPaused = speaking
            if speaking { VoiceCommandService.shared.state = .processing }
            else { VoiceCommandService.shared.exitConversationMode() }
        }
    }

    func start(game: PracticeGame) async -> String {
        guard !isActive else { return "Game watch is already active. Say stop game watch to end it." }
        guard SettingsManager.shared.settings.aiBackend == .openAI,
              SettingsManager.shared.settings.openAIAuthMode == .chatGPTSubscription,
              SettingsManager.shared.settings.isOpenAIConfigured else {
            return "Automatic watch currently needs your linked ChatGPT connection selected in Settings. It does not start metered API use."
        }
        guard SettingsManager.shared.settings.wakeWordEnabled else { return "Enable the wake word in Voice settings before starting hands-free watch." }
        guard !GameScanController.shared.busy, !GamePracticeStore.shared.busy else { return "Finish or cancel the current scan or calculation first." }
        guard !GlassesManager.shared.isStreaming, !GlassesManager.shared.isCapturingSnapshot else { return "Stop the current camera session first, then start game watch." }
        GameScanController.shared.discardReview()
        let id = UUID()
        generation = id
        self.game = game
        configuration = GamePracticeStore.shared.session
        configuration.game = game
        GamePracticeStore.shared.session.game = game
        gate.reset(); observationEpoch += 1
        lastVoiceCommand = ""; lastVoiceTime = .distantPast
        lastPlayer = nil; lastDealer = nil; lastBlackjackAction = nil
        awaitingSplitContext = false; splitContextConfirmed = false; splitPromptSpoken = false
        lastAdvice = ""
        isActive = true; isStarting = true
        status = "Starting camera and glasses voice controls…"
        do {
            VoiceCommandService.shared.stopListening()
            guard try AudioSessionManager.shared.configureForGlasses() else {
                throw PracticeError.invalid("Connect the glasses as a Bluetooth audio device before starting watch.")
            }
            try VoiceCommandService.shared.startListening()
            VoiceCommandService.shared.exitConversationMode()
            await GlassesManager.shared.startStreaming(profile: .gameWatch)
            guard generation == id, isActive else { throw CancellationError() }
            guard GlassesManager.shared.isStreaming else {
                throw PracticeError.invalid(GlassesManager.shared.errorMessage ?? "The glasses camera did not start.")
            }
            guard AudioSessionManager.shared.isGlassesMicrophoneActive else {
                throw PracticeError.invalid("The glasses microphone disconnected when video started. Stop control needs a working glasses microphone.")
            }
            let deadline = Date().addingTimeInterval(18)
            while GlassesManager.shared.lastFrame == nil {
                guard generation == id, isActive else { throw CancellationError() }
                guard Date() < deadline else { throw PracticeError.invalid("The camera connected but no decoded video arrived. Background decoding needs a device check.") }
                try await Task.sleep(nanoseconds: 150_000_000)
            }
            isStarting = false
            status = "Watching \(game.rawValue.lowercased()); waiting for two clear matching views"
            loop = Task { await self.watch(id: id) }
            return "Watching \(game.rawValue.lowercased()) automatically. Keep the board or cards in view."
        } catch is CancellationError { return "Watch cancelled." }
        catch {
            if generation == id { await stop(reason: error.localizedDescription) }
            return "I couldn't start watch. \(error.localizedDescription)"
        }
    }

    func stop(reason: String = "Watch stopped") async {
        guard isActive else { return }
        isActive = false; isStarting = false
        generation = UUID(); observationEpoch += 1
        loop?.cancel(); loop = nil
        status = reason
        TTSService.shared.stop()
        if GlassesManager.shared.activeProfile == .gameWatch { await GlassesManager.shared.stopStreaming() }
        VoiceCommandService.shared.stopListening()
        if (try? AudioSessionManager.shared.configureForGlasses()) != true { try? AudioSessionManager.shared.configureForPhone() }
        if SettingsManager.shared.settings.wakeWordEnabled {
            try? VoiceCommandService.shared.startListening()
            VoiceCommandService.shared.exitConversationMode()
        }
        VoiceCommandService.shared.isBargeInPaused = false
    }

    private func watch(id: UUID) async {
        var lastRequest = Date.distantPast
        var lastThumbnail: [UInt8]?
        var stableSince = Date()
        var noFramesSince: Date?
        var noMicSince: Date?
        var invalidReads = 0, networkFailures = 0
        var warnedUnclear = false
        while isActive, generation == id, !Task.isCancelled {
            do {
                try await Task.sleep(nanoseconds: 400_000_000)
                guard isActive, generation == id else { return }
                guard SettingsManager.shared.settings.aiBackend == .openAI,
                      SettingsManager.shared.settings.openAIAuthMode == .chatGPTSubscription else {
                    await stop(reason: "AI connection changed. Start watch again with ChatGPT selected."); return
                }
                if !AudioSessionManager.shared.isGlassesMicrophoneActive {
                    if noMicSince == nil { noMicSince = Date() }
                    if Date().timeIntervalSince(noMicSince!) > 5 {
                        await stop(reason: "Glasses microphone disconnected; watch stopped.")
                        TTSService.shared.speak("The glasses microphone disconnected. Game watch stopped.")
                        return
                    }
                    continue
                }
                noMicSince = nil
                if awaitingSplitContext {
                    if !splitPromptSpoken { splitPromptSpoken = say("Is this a split hand? Use your wake word and answer after split or new hand.") }
                    continue
                }
                guard GlassesManager.shared.isStreaming,
                      Date().timeIntervalSince(GlassesManager.shared.lastFrameTime) < 2,
                      let image = GlassesManager.shared.lastFrame, let thumbnail = Self.thumbnail(image) else {
                    if noFramesSince == nil { noFramesSince = Date() }
                    if Date().timeIntervalSince(noFramesSince!) > 18 {
                        await stop(reason: "No current camera frames. Watch stopped.")
                        TTSService.shared.speak("The camera stopped sending current images. Game watch stopped.")
                        return
                    }
                    continue
                }
                noFramesSince = nil
                if let previous = lastThumbnail, FrameChange.difference(previous, thumbnail) > 0.045 { stableSince = Date() }
                lastThumbnail = thumbnail
                guard Date().timeIntervalSince(stableSince) >= 1,
                      Date().timeIntervalSince(lastRequest) >= 6,
                      !TTSService.shared.isSpeaking, !NeuralSpeech.isAnySpeaking else { continue }
                let capturedAt = GlassesManager.shared.lastFrameTime
                let epoch = observationEpoch
                guard let jpeg = image.jpegData(compressionQuality: 0.85) else { continue }
                lastRequest = Date()
                status = "Reading a settled \(game.rawValue.lowercased()) view…"
                let reply: String
                do {
                    reply = try await OpenAIService.shared.inspectGameImage(jpeg,
                        instructions: GameScanObservation.instructions(for: game.rawValue.lowercased()))
                    networkFailures = 0
                } catch is CancellationError { return }
                catch {
                    networkFailures += 1
                    if networkFailures >= 3 {
                        await stop(reason: "Image reader unavailable: \(error.localizedDescription)")
                        TTSService.shared.speak("I couldn't reach the image reader. Game watch stopped.")
                        return
                    }
                    status = "Image reader unavailable; waiting before retry"
                    try await Task.sleep(nanoseconds: UInt64(networkFailures * 8) * 1_000_000_000)
                    continue
                }
                guard isActive, generation == id, observationEpoch == epoch else { continue }
                // Never speak about a view that changed while its cloud read was pending.
                guard Date().timeIntervalSince(capturedAt) <= 12,
                      Date().timeIntervalSince(GlassesManager.shared.lastFrameTime) < 2,
                      let current = GlassesManager.shared.lastFrame, let currentThumb = Self.thumbnail(current),
                      FrameChange.difference(thumbnail, currentThumb) <= 0.055 else {
                    _ = gate.observe(key: nil, capturedAt: capturedAt.timeIntervalSince1970, now: Date().timeIntervalSince1970)
                    status = "View changed; waiting for a settled hand or board"
                    continue
                }
                do {
                    let observation = try GameScanObservation.parse(reply, expectedGame: game.rawValue.lowercased())
                    let key = try observation.automaticKey()
                    invalidReads = 0
                    let ready = gate.observe(key: key, capturedAt: capturedAt.timeIntervalSince1970, now: Date().timeIntervalSince1970)
                    guard ready else { status = lastAdvice.isEmpty ? "Waiting for two clear matching views" : "Watching; no new confirmed change"; continue }
                    try await accept(observation, epoch: epoch, id: id, thumbnail: thumbnail, capturedAt: capturedAt)
                    warnedUnclear = false
                } catch is CancellationError { return }
                catch {
                    _ = gate.observe(key: nil, capturedAt: capturedAt.timeIntervalSince1970, now: Date().timeIntervalSince1970)
                    invalidReads += 1
                    status = "No advice: \(error.localizedDescription)"
                    if invalidReads >= 2 && !warnedUnclear {
                        warnedUnclear = say(game == .chess ? "I need a clear board matching the known game. Say new chess game if you are starting over." : "I need a clearer view of your hand and the dealer or board cards.")
                    }
                }
            } catch is CancellationError { return }
            catch { status = error.localizedDescription }
        }
    }

    private func accept(_ observation: GameScanObservation, epoch: Int, id: UUID, thumbnail: [UInt8], capturedAt: Date) async throws {
        switch game {
        case .chess:
            guard let placement = observation.placement else { throw PracticeError.invalid("No complete board.") }
            let fen = configuration.chessFEN
            let transition = try await Task.detached(priority: .userInitiated) {
                try ChessCoach.followObservedBoard(fen: fen, placement: placement)
            }.value
            guard isActive, generation == id, observationEpoch == epoch else { throw CancellationError() }
            configuration.chessHistory += transition.priorPositions
            configuration.chessHistory = Array(configuration.chessHistory.suffix(300))
            configuration.chessFEN = transition.fen
        case .poker:
            let cards = try observation.pokerCards()
            configuration.pokerHero = cards.hero; configuration.pokerBoard = cards.board
            configuration.pokerPot = ""; configuration.pokerCall = ""
        case .blackjack:
            let cards = try observation.blackjackCards()
            let player = try BlackjackCoach.ranks(cards.player)
            let dealer = try BlackjackCoach.ranks(cards.dealer)[0]
            if GameWatchRules.needsSplitContext(previous: lastPlayer, previousDealer: lastDealer, hand: player, dealer: dealer,
                lastAction: lastBlackjackAction, afterSplit: configuration.afterSplit, confirmed: splitContextConfirmed) {
                awaitingSplitContext = true
                gate.retryCurrent()
                status = "Waiting for split-hand context by voice"
                splitPromptSpoken = say("Is this a split hand? Use your wake word and answer after split or new hand.")
                return
            }
            configuration.blackjackPlayer = cards.player; configuration.blackjackDealer = cards.dealer
            let advice = try BlackjackCoach.analyze(player: cards.player, dealer: cards.dealer,
                rules: configuration.blackjackRules, afterSplit: configuration.afterSplit,
                canSplit: configuration.canSplit, canDouble: configuration.canDouble, splitAces: configuration.splitAces)
            lastPlayer = player; lastDealer = dealer; lastBlackjackAction = advice.action; splitContextConfirmed = false
        }
        guard isActive, generation == id, observationEpoch == epoch else { throw CancellationError() }
        GamePracticeStore.shared.session = configuration
        let answer = await GamePracticeStore.shared.analyze()
        guard isActive, generation == id, observationEpoch == epoch else { return }
        guard Date().timeIntervalSince(capturedAt) <= 14,
              Date().timeIntervalSince(GlassesManager.shared.lastFrameTime) < 2,
              let current = GlassesManager.shared.lastFrame, let currentThumb = Self.thumbnail(current),
              FrameChange.difference(thumbnail, currentThumb) <= 0.055 else {
            gate.retryCurrent(); status = "View changed before advice; checking again"; return
        }
        lastAdvice = answer
        status = "Watching for the next change"
        if !say(answer) { gate.retryCurrent() }
    }

    @discardableResult private func say(_ text: String) -> Bool {
        guard isActive, !TTSService.shared.isSpeaking, !NeuralSpeech.isAnySpeaking else { return false }
        VoiceCommandService.shared.state = .processing
        VoiceCommandService.shared.isBargeInPaused = true
        TTSService.shared.speak(text)
        return true
    }

    /// Called before ordinary assistant routing so wake controls also work when Games
    /// started the session without opening a conversational AI session.
    func handleVoice(_ command: String) -> Bool {
        guard isActive else { return false }
        let text = Self.normalized(command)
        if text == lastVoiceCommand, Date().timeIntervalSince(lastVoiceTime) < 4 { return true }
        lastVoiceCommand = text; lastVoiceTime = Date()
        if ["stop", "stop watching", "stop game watch", "pause game watch", "stop blackjack watch", "stop poker watch", "stop chess watch"].contains(text) {
            Task { await stop(); TTSService.shared.speak("Game watch stopped.") }
        } else if ["repeat", "repeat hint", "repeat advice"].contains(text) {
            _ = say(lastAdvice.isEmpty ? "I'm still waiting for a clear, matching game state." : "Last hint: \(lastAdvice)")
        } else if text == "new hand" || text == "after split" || text == "split aces" {
            guard game == .blackjack else { _ = say("That command is for blackjack."); return true }
            configuration.afterSplit = text != "new hand"
            configuration.splitAces = text == "split aces"
            if text == "new hand" { configuration.canDouble = true; configuration.canSplit = true }
            awaitingSplitContext = false; splitContextConfirmed = true
            lastPlayer = nil; lastDealer = nil; lastBlackjackAction = nil; splitPromptSpoken = false
            observationEpoch += 1; gate.reset()
            _ = say(text == "new hand" ? "New hand. Watching." : "Split-hand context set. Watching.")
        } else if text == "new chess game" {
            guard game == .chess else { _ = say("That command is for chess."); return true }
            configuration.chessFEN = ChessCoach.startingFEN; configuration.chessHistory = []
            observationEpoch += 1; gate.reset()
            _ = say("New chess game. Show the starting board.")
        } else if text == "watch status" { _ = say("\(game.rawValue) watch is active. \(status)") }
        else if ["no more splits", "no double", "splitting allowed", "doubling allowed"].contains(text) {
            if text == "no more splits" || text == "splitting allowed" { configuration.canSplit = text == "splitting allowed" }
            else { configuration.canDouble = text == "doubling allowed" }
            observationEpoch += 1; gate.reset(); _ = say("Hand rule updated.")
        } else { _ = say("Game watch is active. Say repeat hint or stop game watch.") }
        if !TTSService.shared.isSpeaking { VoiceCommandService.shared.exitConversationMode() }
        return true
    }

    static func startGame(for command: String) -> PracticeGame? {
        let text = normalized(command)
        let commands: [String: PracticeGame] = ["start chess watch": .chess, "watch chess": .chess,
                "start poker watch": .poker, "watch poker": .poker,
                "start blackjack watch": .blackjack, "watch blackjack": .blackjack,
                "start black jack watch": .blackjack]
        return commands[text] ?? (["start game watch", "resume game watch"].contains(text) ? GamePracticeStore.shared.session.game : nil)
    }
    private static func normalized(_ text: String) -> String {
        text.lowercased().split(whereSeparator: { !$0.isLetter }).joined(separator: " ")
    }
    private static func thumbnail(_ image: UIImage) -> [UInt8]? {
        guard let cg = image.cgImage else { return nil }
        var pixels = [UInt8](repeating: 0, count: 24 * 24)
        let rendered = pixels.withUnsafeMutableBytes { bytes -> Bool in
            guard let context = CGContext(data: bytes.baseAddress, width: 24, height: 24, bitsPerComponent: 8,
                bytesPerRow: 24, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            context.draw(cg, in: CGRect(x: 0, y: 0, width: 24, height: 24))
            return true
        }
        return rendered ? pixels : nil
    }
}

struct GameWatchControls: View {
    @ObservedObject private var watch = GameWatchController.shared
    @ObservedObject private var store = GamePracticeStore.shared
    var body: some View {
        Section {
            if watch.isActive {
                Label(watch.isStarting ? "Starting watch…" : "Watching \(watch.game.rawValue)", systemImage: "eye.fill")
                Text(watch.status).font(.footnote)
                if !watch.lastAdvice.isEmpty { Text(watch.lastAdvice).font(.headline) }
                Button("Stop watching", role: .destructive) { Task { await watch.stop() } }
            } else {
                Button("Start watching automatically", systemImage: "eye") {
                    Task { let reply = await watch.start(game: store.session.game); TTSService.shared.speak(reply) }
                }.disabled(store.busy || GameScanController.shared.busy)
                if watch.status != "Not watching" { Text(watch.status).font(.footnote).foregroundStyle(.secondary) }
            }
        } header: { Text("Hands-free Watch mode") } footer: {
            Text("Start once with the phone unlocked, then try locking it. Periodically sends current images to your linked ChatGPT connection and uses its plan limits. Updates need two clear matching views and may take several seconds. Camera and microphone stay active until stopped. Say “Okay Vision, stop game watch” or “repeat hint”. Chess follows legal moves from the saved position; unknown positions need setup. Background operation needs verification on your device.")
        }
    }
}
