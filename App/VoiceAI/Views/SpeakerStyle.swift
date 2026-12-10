import SpeakerKit
import SwiftUI

/// Display helpers shared by the live and session screens.
enum SpeakerStyle {
    private static let palette: [Color] = [.blue, .orange, .green, .purple, .pink, .teal, .brown, .indigo, .mint, .red]

    /// Stable color per label ("S1" → first color, ...).
    static func color(_ label: String?) -> Color {
        guard let label else { return .gray }
        let digits = Int(label.filter(\.isNumber)) ?? abs(label.hashValue)
        return palette[(max(digits, 1) - 1) % palette.count]
    }

    /// "S2" → "Speaker 2"; other labels as they are.
    static func liveName(_ label: String?, names: [String: String]) -> String {
        guard let label else { return "…" }
        if let name = names[label] { return name }
        if label.hasPrefix("S"), let n = Int(label.dropFirst()) { return "Speaker \(n)" }
        return label
    }
}

/// A colored speaker name capsule.
struct SpeakerChip: View {
    let name: String
    let color: Color

    var body: some View {
        Text(name)
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(color.opacity(0.18), in: Capsule())
            .foregroundStyle(color)
    }
}

/// One speaker turn: chip + text.
struct TurnRow: View {
    let name: String
    let color: Color
    let start: Double
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                SpeakerChip(name: name, color: color)
                Spacer()
                Text(Duration.seconds(start), format: .time(pattern: .minuteSecond))
                    .font(.caption2).monospacedDigit().foregroundStyle(.secondary)
            }
            Text(text)
        }
        .padding(.vertical, 2)
    }
}
