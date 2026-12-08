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
