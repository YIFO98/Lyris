import LyrisKit
import SwiftUI

/// Section footer: one short, left-aligned line. A longer explanation, when
/// there is one, sits behind an ⓘ so the settings stay easy to scan.
struct SettingsNote: View {
    let text: String
    var details: String?

    init(_ text: String, details: String? = nil) {
        self.text = text
        self.details = details
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Text(text)
                .fixedSize(horizontal: false, vertical: true)
            if let details {
                InfoButton(text: details)
            }
            Spacer(minLength: 0)
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .multilineTextAlignment(.leading)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// ⓘ that opens a short explanation.
struct InfoButton: View {
    let text: String
    @State private var isShowing = false

    var body: some View {
        Button {
            isShowing.toggle()
        } label: {
            Image(systemName: "info.circle")
                .accessibilityLabel(tr("详细说明", "More details"))
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .help(tr("详细说明", "More details"))
        .popover(isPresented: $isShowing, arrowEdge: .bottom) {
            Text(text)
                .font(.callout)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .frame(width: 320, alignment: .leading)
                .padding(14)
                .textSelection(.enabled)
        }
    }
}

/// High-contrast 13pt warm-gold inline callout banner for important Settings
/// usage notes, membership distinctions, and privacy guarantees.
struct SettingsAmberCallout: View {
    static let textGold = Color(red: 0.99, green: 0.82, blue: 0.42)
    private static let fillGold = Color(red: 0.98, green: 0.76, blue: 0.30).opacity(0.13)
    private static let borderGold = Color(red: 0.98, green: 0.78, blue: 0.35).opacity(0.32)

    let icon: String
    let text: String

    init(icon: String = "info.circle.fill", text: String) {
        self.icon = icon
        self.text = text
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Self.textGold)
            Text(text)
                .font(.system(size: 13, weight: .medium))
                .lineSpacing(3)
                .foregroundStyle(Self.textGold)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.vertical, 10)
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            shape.fill(Self.fillGold)
            shape.strokeBorder(Self.borderGold, lineWidth: 1)
        }
    }
}
