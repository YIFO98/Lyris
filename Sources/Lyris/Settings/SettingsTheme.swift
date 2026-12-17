import AppKit
import SwiftUI

/// The settings window backdrop: follows the user's chosen skin (cover gradient,
/// brand light, translucent dark glass, or solid dark) seamlessly edge-to-edge
/// behind both the traffic lights and the tabs, with adjustable translucency.
struct SettingsBackdrop: View {
    let model: AppModel

    var body: some View {
        let style = model.preferences.settingsStyle
        let strength = min(1, max(0.15, model.preferences.settingsBackdrop))
        ZStack {
            switch style {
            case .artwork:
                SettingsGlassLayer(alpha: max(0.22, 0.3 + 0.7 * strength))
                Color.black.opacity(0.10 + 0.22 * strength)
                Group {
                    if model.player.artwork != nil {
                        ArtworkBackdrop(artwork: model.player.artwork, shade: 0.16)
                    } else {
                        BrandBackdrop()
                    }
                }
                .opacity(strength)
            case .prism:
                SettingsGlassLayer(alpha: max(0.22, 0.3 + 0.7 * strength))
                Color.black.opacity(0.08 + 0.18 * strength)
                PrismGlassSurface(
                    mode: .refractiveBackdrop,
                    cornerRadius: 12,
                    level: max(0.14, 1.0 - strength * 0.72),
                    artwork: model.player.artwork
                )
                .opacity(strength)
            case .brand:
                SettingsGlassLayer(alpha: max(0.22, 0.3 + 0.7 * strength))
                Color.black.opacity(0.10 + 0.22 * strength)
                BrandBackdrop()
                    .opacity(strength)
            case .glass:
                SettingsGlassLayer(alpha: strength)
                Color.black.opacity(0.06 + 0.34 * strength)
            case .solid:
                Color(red: 0.08, green: 0.075, blue: 0.09)
            }
        }
        .animation(.easeInOut(duration: 0.35), value: style)
        .animation(.easeInOut(duration: 0.6), value: model.player.artwork != nil)
    }
}

/// Behind-window dark glass blur for translucent Settings skins.
private struct SettingsGlassLayer: NSViewRepresentable {
    let alpha: Double

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .hudWindow
        view.blendingMode = .behindWindow
        view.state = .active
        view.appearance = NSAppearance(named: .darkAqua)
        view.alphaValue = CGFloat(alpha)
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.alphaValue = CGFloat(alpha)
    }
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
