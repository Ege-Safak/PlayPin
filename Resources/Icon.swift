import SwiftUI

// Finder icon. The status item uses a monochrome system symbol instead.
struct PlayMark: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        p.addEllipse(in: CGRect(x: 26, y: 26, width: 76, height: 76))
        p.move(to: CGPoint(x: 54, y: 49))
        p.addQuadCurve(to: CGPoint(x: 59, y: 46), control: CGPoint(x: 54, y: 43))
        p.addLine(to: CGPoint(x: 84, y: 61))
        p.addQuadCurve(to: CGPoint(x: 84, y: 67), control: CGPoint(x: 89, y: 64))
        p.addLine(to: CGPoint(x: 59, y: 82))
        p.addQuadCurve(to: CGPoint(x: 54, y: 79), control: CGPoint(x: 54, y: 85))
        p.closeSubpath()
        return p
    }
}

@MainActor func renderIcon() throws {
    let plate = RoundedRectangle(cornerRadius: 23, style: .continuous)
    let icon = ZStack {
        plate.fill(LinearGradient(colors: [
            Color(red: 0.38, green: 0.39, blue: 0.53),
            Color(red: 0.16, green: 0.17, blue: 0.26),
            Color(red: 0.07, green: 0.08, blue: 0.13)
        ], startPoint: .topLeading, endPoint: .bottomTrailing))
        .overlay(plate.strokeBorder(.white.opacity(0.22), lineWidth: 1.3))
        .frame(width: 104, height: 104)
        .shadow(color: .black.opacity(0.25), radius: 2, y: 2)
        PlayMark().fill(
            LinearGradient(colors: [.white, Color(red: 0.82, green: 0.85, blue: 0.98)],
                           startPoint: .top, endPoint: .bottom),
            style: FillStyle(eoFill: true)
        )
        .shadow(color: .black.opacity(0.3), radius: 2, y: 2)
    }
    .frame(width: 128, height: 128)
    for size in [16, 32, 128, 256, 512] {
        for scale in 1...2 {
            let renderer = ImageRenderer(content: icon)
            renderer.scale = CGFloat(size * scale) / 128
            let image = NSBitmapImageRep(cgImage: renderer.cgImage!)
            let path = "icon_\(size)x\(size)\(scale == 2 ? "@2x" : "").png"
            try image.representation(using: .png, properties: [:])!
                .write(to: URL(fileURLWithPath: ".build/PlayPin.iconset/\(path)"))
        }
    }
}

try renderIcon()
