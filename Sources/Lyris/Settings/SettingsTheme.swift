import AppKit
import SwiftUI

/// The settings window backdrop: follows the user's chosen skin (cover gradient,
/// brand light, translucent dark glass, or solid dark) seamlessly edge-to-edge
/// behind both the traffic lights and the tabs.
struct SettingsBackdrop: View {
    let model: AppModel

    var body: some View {
        let style = model.preferences.settingsStyle
        let strength = model.preferences.settingsBackdrop
        ZStack {
            switch style {
            case .artwork:
                SettingsGlassLayer()
                Color.black.opacity(0.28)
                Group {
                    if model.player.artwork != nil {
                        ArtworkBackdrop(artwork: model.player.artwork, shade: 0.16)
                    } else {
                        BrandBackdrop()
                    }
                }
                .opacity(strength)
            case .brand:
                SettingsGlassLayer()
                Color.black.opacity(0.28)
                BrandBackdrop()
                    .opacity(strength)
            case .glass:
                SettingsGlassLayer()
                Color.black.opacity(0.24)
            case .solid:
                Color(red: 0.08, green: 0.075, blue: 0.09)
            }
        }
        .animation(.easeInOut(duration: 0.45), value: style)
        .animation(.easeInOut(duration: 0.6), value: model.player.artwork != nil)
    }
}

/// Behind-window dark glass blur for translucent Settings skins.
private struct SettingsGlassLayer: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .hudWindow
        view.blendingMode = .behindWindow
        view.state = .active
        view.appearance = NSAppearance(named: .darkAqua)
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}

extension View {
    /// Puts the chosen skin backdrop behind the settings pages edge-to-edge.
    func settingsTheme(model: AppModel) -> some View {
        modifier(SettingsTheme(model: model))
    }

    /// Links in a light coral instead of the system blue, which clashes
    /// with warm covers.
    func settingsLink() -> some View {
        foregroundStyle(Color(red: 1.0, green: 0.68, blue: 0.56))
    }

    /// A settings page: grouped rows over the window's skin instead of
    /// the system's grey page.
    func settingsPage() -> some View {
        formStyle(.grouped)
            .scrollContentBackground(.hidden)
    }
}

private struct SettingsTheme: ViewModifier {
    let model: AppModel

    func body(content: Content) -> some View {
        content
            .scrollContentBackground(.hidden)
            .tint(BrandBackdrop.coral)
            .environment(\.colorScheme, .dark)
            .preferredColorScheme(.dark)
            .background {
                SettingsBackdrop(model: model)
                    .ignoresSafeArea()
            }
    }
}
