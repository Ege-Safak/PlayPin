import SwiftUI

struct CardStack: View {
    let players: Players
    let showSettings: () -> Void
    let openPlayer: (Player) -> Void

    var body: some View {
        let cards = players.cards
        VStack(spacing: 0) {
            ForEach(cards) { player in
                PlayerCard(player: player, multiple: cards.count > 1,
                           showSettings: player === cards.first ? showSettings : nil) { openPlayer(player) }
                    .id(player.state.pid) // The legacy system card can switch apps.
            }
        }
        .defaultAppStorage(players.settings.defaults)
    }
}

struct PlayerCard: View {
    static let size = CGSize(width: 286, height: 158)
    private static let contentWidth = size.width - 32
    fileprivate static let secondaryText = Color.white.opacity(0.59)
    static let cornerRadius: CGFloat = 24
    static let settingsFrame = CGRect(x: size.width - 32, y: 3, width: 24, height: 24)
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let player: Player
    let multiple: Bool
    let showSettings: (() -> Void)?
    let openPlayer: () -> Void

    private var title: String {
        if player.unavailable { return Players.failureTitle }
        let track = player.details
        if !track.title.isEmpty { return track.title }
        if !track.hasPlayer { return "Not Playing" }
        return player.source?.localizedName ?? (track.playing ? "Now Playing" : "Not Playing")
    }

    private var artist: String {
        let track = player.details
        if !track.artist.isEmpty { return track.artist }
        return track.title.isEmpty ? "" : player.source?.localizedName ?? ""
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            details
                .frame(width: Self.contentWidth, height: 55)
                .position(x: Self.size.width / 2, y: 43.5)

            if let showSettings {
                let frame = Self.settingsFrame
                Button("PlayPin Settings", systemImage: "gearshape", action: showSettings)
                    .buttonStyle(CardButtonStyle(size: 10, hitSize: frame.size))
                    .foregroundStyle(.white.opacity(0.65))
                    .help("PlayPin Settings")
                    .position(x: frame.midX, y: frame.midY)
            }

            Scrubber(player: player)
                .id(player.trackRevision) // Cancel a drag when the source switches tracks.
                .frame(width: Self.contentWidth, height: 24)
                .position(x: Self.size.width / 2, y: 89.5)

            HStack(spacing: 26) {
                transport(player.state.skipButton(forward: false))
                transport(player.controls.toggleButton, size: 32.5)
                transport(player.state.skipButton(forward: true))
            }
            .position(x: Self.size.width / 2, y: 126.5)
        }
        .frame(width: Self.size.width, height: Self.size.height)
        // Mute bright backdrops while keeping the dark HUD near its original shade.
        .background(Color(white: 0.06).opacity(0.45))
        .overlay(alignment: .top) {
            if showSettings == nil {
                Rectangle().fill(.white.opacity(0.13)).frame(height: 1).padding(.horizontal, 12)
            }
        }
        .foregroundStyle(.white.opacity(0.85))
        .environment(\.colorScheme, .dark)
    }

    private var details: some View {
        HStack(spacing: 10) {
            artwork
            VStack(alignment: .leading, spacing: 0) {
                Text(verbatim: title).bold()
                if player.unavailable {
                    Text("Tried \(Players.attemptLimit) times.").foregroundStyle(Self.secondaryText)
                    Text(Players.retryHint).foregroundStyle(Self.secondaryText)
                } else if !artist.isEmpty {
                    Text(verbatim: artist)
                        .foregroundStyle(Self.secondaryText)
                }
            }
            .font(.system(size: 13))
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
        }
    }

    private var artwork: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        let paused = player.artworkPaused
        let cover = player.cover
        return ZStack {
            if let cover {
                Image(nsImage: cover).resizable().interpolation(.high).scaledToFill()
                    .contentTransition(.opacity)
                    .transition(.opacity)
            } else if player.unavailable {
                Image(systemName: "exclamationmark.triangle").font(.title2)
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.12), value: cover.map(ObjectIdentifier.init))
        .frame(width: 55, height: 55)
        .background(Color(white: 0.23))
        .clipShape(shape)
        .contentShape(shape)
        .onTapGesture(perform: openPlayer)
        // Scale the cover and its hit area together, keeping the badge and text fixed.
        .scaleEffect(paused ? 45.0 / 55.0 : 1)
        .opacity(paused ? 0.60 : (player.state.hasPlayer ? 0.92 : 1))
        .animation(reduceMotion ? nil : .smooth(duration: 0.30), value: paused)
        .overlay(alignment: .bottomTrailing) {
            if multiple, let icon = player.source?.icon {
                Image(nsImage: icon).resizable().frame(width: 18, height: 18)
                    .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 5))
                    .shadow(color: .black.opacity(0.3), radius: 1, y: 1)
                    .allowsHitTesting(false)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Show \(player.source?.localizedName ?? "player")")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { openPlayer() }
        .accessibilityHidden(player.source == nil)
    }

    private func transport(_ control: Playback.Control, size: CGFloat = 20.5) -> some View {
        Button(control.label, systemImage: control.symbol) { player.send(control.command) }
            .buttonStyle(CardButtonStyle(size: size))
            .disabled(player.unavailable || control.command == nil)
    }
}

private struct CardButtonStyle: ButtonStyle {
    let size: CGFloat
    var hitSize = CGSize(width: 48, height: 44)
    @Environment(\.isEnabled) private var enabled
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .labelStyle(.iconOnly)
            .font(.system(size: size, weight: .medium))
            .frame(width: hitSize.width, height: hitSize.height)
            .contentShape(Rectangle())
            .background(.white.opacity(hovering && enabled ? 0.09 : 0), in: Circle())
            .onHover { hovering = $0 }
            .animation(.easeOut(duration: 0.13), value: hovering)
            .scaleEffect(configuration.isPressed ? 0.87 : 1)
            .opacity(!enabled ? 0.35 : configuration.isPressed ? 0.68 : 1)
            .animation(.easeOut(duration: 0.1), value: configuration.isPressed)
    }
}

private struct Scrubber: View {
    let player: Player
    @AppStorage(Settings.scrubKey) private var scrubFromCurrent = true
    @GestureState private var drag: TimeInterval?
    @State private var scrubStart: TimeInterval = 0
    @State private var now = Date().timeIntervalSince1970
    @State private var hovering = false

    var body: some View {
        let state = player.state
        let width: CGFloat = state.duration >= 36_000 ? 42 : state.duration >= 3_600 ? 36 : state.duration >= 600 ? 29 : 23
        let running = state.clockAdvances && state.duration > 0
        let position = drag ?? state.position(at: now)
        let elapsed = state.duration > 0 ? Playback.clock(position) : "–:––"
        let label = state.endLabel(position: position, showTotal: player.showTotal)
        HStack(spacing: 8) {
            Text(verbatim: elapsed)
                .frame(width: width, alignment: .leading)
                .offset(y: 0.5)
                .accessibilityHidden(true)
            track(state: state, position: position)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Playback position")
                .accessibilityValue(state.duration > 0 ? "\(elapsed) of \(Playback.clock(state.duration))" : "Unavailable")
                .accessibilityAdjustableAction { direction in
                    player.send(player.state.seek(by: direction == .increment ? 5 : -5, from: drag))
                }
            Button(action: player.toggleTime) {
                Text(verbatim: label)
                    .frame(width: width + 7, height: 24, alignment: .trailing)
                    .offset(x: -0.5, y: 0.5)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(state.duration <= 0)
            .accessibilityLabel(player.showTotal ? "Total time" : "Remaining time")
            .accessibilityValue(label)
            .help(player.showTotal ? "Show remaining time" : "Show total time")
        }
        .font(.system(size: 10, weight: .semibold).monospacedDigit())
        .lineLimit(1)
        .minimumScaleFactor(0.85)
        .foregroundStyle(PlayerCard.secondaryText)
        // Refresh the display at 4 Hz. Gestures use the playback position at press time.
        .task(id: running) {
            while running && !Task.isCancelled {
                now = Date().timeIntervalSince1970
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
    }

    private func track(state: Playback, position: TimeInterval) -> some View {
        GeometryReader { geometry in
            let width = max(1, geometry.size.width)
            let fraction = state.duration > 0 ? position / state.duration : 0
            let target: (DragGesture.Value) -> TimeInterval = { event in
                let time = scrubFromCurrent
                    ? scrubStart + event.translation.width / width * state.duration
                    : event.location.x / width * state.duration
                return min(state.duration, max(0, time))
            }
            let active = state.canSeek && (hovering || drag != nil)
            ZStack(alignment: .leading) {
                Color.white.opacity(0.11)
                Color.white.opacity(active ? 0.70 : 0.48)
                    .frame(width: width * fraction)
            }
            .frame(height: active ? 12 : 10)
            .clipShape(Capsule())
            .animation(.easeOut(duration: 0.12), value: active)
            .frame(height: geometry.size.height)
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
            .gesture(
                DragGesture(minimumDistance: 0)
                    .updating($drag) { event, value, transaction in
                        transaction.disablesAnimations = true
                        // Keep the press time through mouse-up, even if GestureState resets first.
                        if value == nil && scrubFromCurrent {
                            scrubStart = player.state.position(at: Date().timeIntervalSince1970)
                        }
                        value = target(event)
                    }
                    .onEnded { event in
                        guard !scrubFromCurrent || event.translation.width != 0 else { return }
                        player.send(.seek(target(event)))
                    }
            )
            .allowsHitTesting(state.canSeek)
        }
    }
}
