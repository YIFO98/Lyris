import AppKit
import SwiftUI

/// The settings window in the same look as the lyrics window and the card:
/// the playing cover's colors as a soft gradient with fine grain, dark
/// text styles on top, and the brand coral for switches and selections.
/// With nothing playing it falls back to the app icon's light.
struct SettingsBackdrop: View {
    let model: AppModel

    var body: some View {
        ZStack {
            if model.player.artwork != nil {
                ArtworkBackdrop(artwork: model.player.artwork, shade: 0.16)
                    .transition(.opacity)
            } else {
                BrandBackdrop()
                    .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.6), value: model.player.artwork != nil)
    }
}

extension View {
    /// Puts the cover gradient behind the whole settings window, under the
    /// tab bar too where the system allows it.
    func settingsTheme(model: AppModel) -> some View {
        modifier(SettingsTheme(model: model))
    }

    /// Links in a light coral instead of the system blue, which clashes
    /// with warm covers.
    func settingsLink() -> some View {
        foregroundStyle(Color(red: 1.0, green: 0.68, blue: 0.56))
    }

    /// A settings page: grouped rows over the window's gradient instead of
    /// the system's grey page.
    func settingsPage() -> some View {
        formStyle(.grouped)
            .scrollContentBackground(.hidden)
    }
}

private struct SettingsTheme: ViewModifier {
    let model: AppModel

    func body(content: Content) -> some View {
        let themed = content
            .scrollContentBackground(.hidden)
            .tint(BrandBackdrop.coral)
            .preferredColorScheme(.dark)
        if #available(macOS 15.0, *) {
            themed
                .containerBackground(for: .window) {
                    SettingsBackdrop(model: model)
                }
                .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        } else {
            themed
                .background {
                    SettingsBackdrop(model: model)
                        .ignoresSafeArea()
                }
        }
    }
}
