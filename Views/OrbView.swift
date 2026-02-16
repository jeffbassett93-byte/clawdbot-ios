import SwiftUI

struct OrbView: View {
    let state: VoiceState
    let audioLevel: CGFloat
    let size: CGFloat

    private struct Blob {
        let hue: Double
        let sat: Double
        let relSize: CGFloat
        let aspect: CGFloat
        let xFreq: Double
        let yFreq: Double
        let phase: Double
        let amp: CGFloat
        let rotSpeed: Double
    }

    private static let blobs: [Blob] = [
        Blob(hue: 0.60, sat: 0.75, relSize: 0.85, aspect: 1.00, xFreq: 0.40, yFreq: 0.30, phase: 0.0, amp: 0.12, rotSpeed: 8),
        Blob(hue: 0.74, sat: 0.80, relSize: 0.70, aspect: 0.85, xFreq: 0.55, yFreq: 0.45, phase: 1.5, amp: 0.18, rotSpeed: -11),
        Blob(hue: 0.50, sat: 0.70, relSize: 0.65, aspect: 1.15, xFreq: 0.45, yFreq: 0.65, phase: 3.0, amp: 0.15, rotSpeed: 14),
        Blob(hue: 0.82, sat: 0.85, relSize: 0.50, aspect: 0.90, xFreq: 0.65, yFreq: 0.55, phase: 4.5, amp: 0.10, rotSpeed: -18),
        Blob(hue: 0.56, sat: 0.65, relSize: 0.78, aspect: 1.05, xFreq: 0.35, yFreq: 0.50, phase: 2.2, amp: 0.20, rotSpeed: 6),
        Blob(hue: 0.68, sat: 0.75, relSize: 0.58, aspect: 0.92, xFreq: 0.50, yFreq: 0.60, phase: 5.5, amp: 0.14, rotSpeed: -9),
    ]

    private var speedMultiplier: Double {
        switch state {
        case .idle:       return 1.0
        case .listening:  return 1.6
        case .processing: return 2.2
        case .speaking:   return 1.3
        }
    }

    private var glowColor: Color {
        switch state {
        case .idle:       return Color(hue: 0.60, saturation: 0.6, brightness: 0.8)
        case .listening:  return Color(hue: 0.52, saturation: 0.7, brightness: 0.9)
        case .processing: return Color(hue: 0.75, saturation: 0.7, brightness: 0.9)
        case .speaking:   return Color(hue: 0.68, saturation: 0.65, brightness: 0.85)
        }
    }

    var body: some View {
        TimelineView(.animation) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            let speed = speedMultiplier
            let level = effectiveLevel(at: t)

            ZStack {
                Circle()
                    .fill(Color(white: 0.04))
                    .frame(width: size, height: size)

                ForEach(0..<Self.blobs.count, id: \.self) { i in
                    blobView(Self.blobs[i], time: t, speed: speed, level: level)
                }
            }
            .compositingGroup()
            .blur(radius: size * 0.09)
            .clipShape(Circle())
            .overlay(highlight)
            .overlay(rimLight)
            .overlay(vignette)
        }
        .frame(width: size, height: size)
        .shadow(color: glowColor.opacity(0.35), radius: size * 0.15)
    }

    // MARK: - Blob

    private func blobView(_ b: Blob, time t: Double, speed: Double, level: Double) -> some View {
        let bSize = size * b.relSize
        let x = sin(t * b.xFreq * speed + b.phase) * Double(size * b.amp) * speed
        let y = cos(t * b.yFreq * speed + b.phase * 0.7) * Double(size * b.amp) * speed
        let sc = 1.0
            + sin(t * (b.xFreq + b.yFreq) * 0.5 * speed + b.phase * 1.3) * 0.12 * speed
            + level * 0.25
        let hueShift = sin(t * 0.08 + b.phase) * 0.04
        let h = b.hue + hueShift

        return Ellipse()
            .fill(
                RadialGradient(
                    colors: [
                        Color(hue: h, saturation: b.sat, brightness: 0.95),
                        Color(hue: h + 0.06, saturation: b.sat * 0.8, brightness: 0.45).opacity(0.6)
                    ],
                    center: .center,
                    startRadius: 0,
                    endRadius: bSize * 0.55
                )
            )
            .frame(width: bSize, height: bSize * b.aspect)
            .scaleEffect(sc)
            .offset(x: x, y: y)
            .rotationEffect(.degrees(t * b.rotSpeed))
    }

    // MARK: - Level

    private func effectiveLevel(at t: Double) -> Double {
        switch state {
        case .listening:
            return Double(audioLevel)
        case .speaking:
            return 0.25 + sin(t * 4.5) * 0.15 + sin(t * 7.2) * 0.08
        case .processing:
            return 0.4 + sin(t * 9) * 0.25
        case .idle:
            return 0.05 + sin(t * 0.8) * 0.05
        }
    }

    // MARK: - Overlays

    private var highlight: some View {
        Circle()
            .fill(
                RadialGradient(
                    colors: [.white.opacity(0.18), .clear],
                    center: UnitPoint(x: 0.35, y: 0.28),
                    startRadius: 0,
                    endRadius: size * 0.45
                )
            )
    }

    private var rimLight: some View {
        Circle()
            .strokeBorder(
                AngularGradient(
                    colors: [
                        .white.opacity(0.12), .clear, .clear,
                        .white.opacity(0.06), .clear, .clear,
                        .white.opacity(0.12)
                    ],
                    center: .center
                ),
                lineWidth: 1
            )
    }

    private var vignette: some View {
        Circle()
            .fill(
                RadialGradient(
                    colors: [.clear, .clear, Color.black.opacity(0.25)],
                    center: .center,
                    startRadius: size * 0.28,
                    endRadius: size * 0.5
                )
            )
    }
}
