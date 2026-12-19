import SwiftUI

enum Render {
    @MainActor static func run() throws {
        let examples = [
            Playback(title: "#BrooklynBloodPop!", artist: "SyKo", playing: true, duration: 146, elapsed: 64),
            Playback(title: "A long title that should gracefully truncate before the edge",
                     artist: "An artist name that also needs the full row", duration: 8701, elapsed: 1288),
            Playback(),
            Playback(title: "Screen Recording", duration: 41, elapsed: 3)
        ]
        let second = Playback(target: "second", primary: true, title: "Black Out Days",
                              artist: "Phantogram", duration: 227, elapsed: 31)
        // Compare the same long metadata with and without the gear, paused and playing.
        var matching = examples[1]
        matching.target = "playing"
        matching.primary = true
        matching.playing = true
        for (index, state) in examples.enumerated() {
            let players = Players(remote: TestRemote())
            var cards = [state]
            if index == 1 { cards.append(matching) }
            if index == 3 { cards.append(second) }
            players.update(cards)
            if index == 3 { players.cards[1].toggleTime() }
            let content = CardStack(players: players, showSettings: {}, openPlayer: { _ in })
                .background(LinearGradient(
                    colors: [Color(red: 0.29, green: 0.23, blue: 0.25), Color(red: 0.25, green: 0.27, blue: 0.33)],
                    startPoint: .topLeading, endPoint: .bottomTrailing
                ))
                .clipShape(RoundedRectangle(cornerRadius: PlayerCard.cornerRadius, style: .continuous))
                .environment(\.displayScale, 2)
            let renderer = ImageRenderer(content: content)
            renderer.scale = 2
            guard let image = renderer.cgImage else { fatalError("Render failed") }
            precondition(image.width == Int(PlayerCard.size.width * 2))
            precondition(image.height == Int(PlayerCard.size.height * 2) * cards.count)
            guard let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
            else { fatalError("PNG encoding failed") }
            try data.write(to: URL(fileURLWithPath: ".build/card-\(index).png"))
        }
    }
}
