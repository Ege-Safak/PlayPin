import Foundation

// Both MediaRemote APIs produce one complete list per line. The empty target
// is reserved for the single system player on older versions of macOS.
private struct Source: Decodable {
    let target: String
    let primary: Bool
    let selectable: Bool?
    let pid: Int32?
    let appID: String?
    let title: String?
    let artist: String?
    let artwork: Data?
    let artworkPending: Bool?
    let keepArtwork: Bool?
    let playing: Bool
    let isLoading: Bool?
    let duration: Double?
    let elapsed: Double?
    let timestamp: Double?
    let rate: Double?
    let commands: Set<Int>?
    let prohibitsSkip: Bool?

    func playback(at now: TimeInterval) -> Playback {
        let duration = duration ?? 0
        let epoch = timestamp ?? 0
        return Playback(
            target: target.isEmpty ? nil : target, primary: primary, selectable: selectable ?? false,
            title: title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
            artist: artist?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
            appID: appID, pid: pid, artwork: artwork, artworkPending: artworkPending ?? false,
            playing: playing, isLoading: isLoading ?? false,
            duration: duration > 0 && duration < 1_000_000_000 ? duration : 0,
            elapsed: elapsed ?? 0, timestamp: elapsed == nil ? 0 : (epoch > 0 ? epoch : now),
            rate: rate ?? 1, commands: commands, prohibitsSkip: prohibitsSkip ?? false
        )
    }
}

struct PlaybackStream {
    private let decoder = JSONDecoder()
    private var pending = Data()
    private var previous: [String: (state: Playback, elapsed: Double?, timestamp: Double?)] = [:]

    // Artwork can span many pipe reads. Scan each incoming byte only once.
    mutating func read(_ chunk: Data, at now: TimeInterval = Date().timeIntervalSince1970) -> [[Playback]] {
        var rest = chunk
        var values: [[Playback]] = []
        while let end = rest.firstIndex(of: 10) {
            pending.append(rest[..<end])
            rest = rest[rest.index(after: end)...]
            defer { pending.removeAll(keepingCapacity: false) }
            guard let sources = try? decoder.decode([Source].self, from: pending) else { continue }
            values.append(snapshot(sources, at: now))
        }
        pending.append(rest)
        return values
    }

    private mutating func snapshot(_ sources: [Source], at now: TimeInterval) -> [Playback] {
        let old = previous
        previous = [:]
        return sources.compactMap { source in
            let key = source.target
            guard previous[key] == nil, !key.isEmpty || (source.primary && sources.count == 1) else { return nil }
            let prior = old[key]
            var state = source.playback(at: now)
            if source.keepArtwork == true { state.artwork = prior?.state.artwork }
            state.appControl = AppControl.discover(for: state, previous: prior?.state)
            // Integrate the old rate only up to the transition. A repeated
            // source sample must never count a pause or buffering twice.
            if let prior, source.elapsed != nil, state.isSameTrack(as: prior.state),
               state.duration == prior.state.duration, source.timestamp == prior.timestamp {
                if source.elapsed == prior.elapsed {
                    state.elapsed = prior.state.position(at: now)
                }
                state.timestamp = now
            }
            previous[key] = (state, source.elapsed, source.timestamp)
            return state
        }
    }
}
