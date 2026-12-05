import SwiftUI

/// The hero card's weekly bar: an accent fill from the left over a track.
struct UsageBar: View {
    var fraction: Double

    static let height: CGFloat = 6
    static let cornerRadius: CGFloat = 3

    var body: some View {
        RoundedRectangle(cornerRadius: Self.cornerRadius)
            .fill(Theme.track)
            .overlay(alignment: .leading) {
                GeometryReader { proxy in
                    RoundedRectangle(cornerRadius: Self.cornerRadius)
                        .fill(Theme.accent)
                        .frame(width: proxy.size.width * min(max(fraction, 0), 1))
                }
            }
            .frame(height: Self.height)
    }
}

#Preview {
    UsageBar(fraction: 0.62)
        .frame(width: 192)
        .padding()
        .background(Theme.card)
}
