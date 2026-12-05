import SwiftUI

/// The hero card's 5-hour ring: an accent arc from 12 o'clock, clockwise, over a track.
struct UsageRing<Center: View>: View {
    var fraction: Double
    @ViewBuilder var center: Center

    /// Diameter of the stroke's centre line.
    static var diameter: CGFloat { 96 }
    static var lineWidth: CGFloat { 10 }

    var body: some View {
        ZStack {
            Circle()
                .stroke(Theme.track, lineWidth: Self.lineWidth)
            Circle()
                .trim(from: 0, to: min(max(fraction, 0), 1))
                .stroke(Theme.accent, lineWidth: Self.lineWidth)
                .rotationEffect(.degrees(-90))
            center
        }
        .frame(width: Self.diameter, height: Self.diameter)
        // The stroke straddles the centre line, so half of it sits outside the frame.
        .padding(Self.lineWidth / 2)
    }
}

#Preview {
    UsageRing(fraction: 0.38) {
        Text("38%").font(Theme.ringValue).foregroundStyle(Theme.textStrong)
    }
    .padding()
    .background(Theme.card)
}
