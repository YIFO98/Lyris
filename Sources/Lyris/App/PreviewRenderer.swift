import AppKit
import LyrisKit
import SwiftUI

/// Renders the overlays with sample data to PNG files, so CI can show how
/// a change looks without Spotify or a real display. Runs only when
/// `LYRIS_RENDER_PREVIEWS` names an output folder, then quits.
///
/// Glass and materials do not render off screen; their backgrounds come
/// out flat. Layout, type sizes and text fitting are accurate.
@MainActor
enum PreviewRenderer {
    static var outputFolder: URL? {
        guard let path = ProcessInfo.processInfo.environment["LYRIS_RENDER_PREVIEWS"], !path.isEmpty else { return nil }
        return URL(fileURLWithPath: path, isDirectory: true)
    }

    /// The "menubar" accessibility scenario clicks the real menu-bar icon.
    static var startsAfterLaunch: Bool {
        let environment = ProcessInfo.processInfo.environment
        return environment["LYRIS_PREVIEW_SET"] == "accessibility"
            && (environment["LYRIS_AX_SCENARIO"] ?? "").split(separator: "+").contains("menubar")
    }

    static func render(to folder: URL) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let model = AppModel.shared
        let track = Track(id: "spotify:track:preview", title: "Morning Light", artist: "Lyris Preview", album: "Sample", duration: 200)
        let document = LyricsDocument(kind: .synced, lines: [
            LyricLine(id: 0, time: 1, text: "Morning light is coming through", translation: "晨光正照进来"),
            LyricLine(id: 1, time: 6, text: "And every word I never said is finally singing back to me tonight", translation: "那些没说出口的话，今晚终于一句句唱回给我听"),
            LyricLine(id: 2, time: 14, text: "Hold on", translation: "坚持住"),
        ], source: "Preview")
        model.player.showPreview(track: track, position: 7, artwork: sampleArtwork())
        model.lyrics.showPreview(document, for: track)

        // `LYRIS_PREVIEW_SET=accessibility`: no pictures; the windows stay
        // up for CI to read their accessibility trees.
        if ProcessInfo.processInfo.environment["LYRIS_PREVIEW_SET"] == "accessibility" {
            holdForAccessibilityClient(track: track, document: document)
            return
        }

        // `LYRIS_PREVIEW_SET=english` (with `LYRIS_LANGUAGE=en`): only the
        // pages that are mostly text, saved with an "en-" prefix.
        if ProcessInfo.processInfo.environment["LYRIS_PREVIEW_SET"] == "english" {
            let scratch = folder.appendingPathComponent("en-scratch", isDirectory: true)
            try? FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
            renderPopup(to: scratch)
            renderRound7(to: scratch)
            renderSettings(to: scratch)
            checkSettingsWindow(to: scratch)
            let files = (try? FileManager.default.contentsOfDirectory(at: scratch, includingPropertiesForKeys: nil)) ?? []
            for file in files where file.pathExtension == "png" {
                let target = folder.appendingPathComponent("en-" + file.lastPathComponent)
                try? FileManager.default.removeItem(at: target)
                try? FileManager.default.moveItem(at: file, to: target)
            }
            try? FileManager.default.removeItem(at: scratch)
            print("ENGLISH-PREVIEWS language=\(L10n.language.rawValue) files=\(files.count)")
            return
        }

        let notched = DisplayDescriptor(
            id: 1, name: "Built-in", frame: CGRect(x: 0, y: 0, width: 1512, height: 982),
            visibleFrame: CGRect(x: 0, y: 0, width: 1512, height: 950), notch: CGSize(width: 185, height: 32),
            isBuiltIn: true, hasMenuBar: true
        )
        let external = DisplayDescriptor(
            id: 2, name: "External", frame: CGRect(x: 1512, y: 0, width: 1920, height: 1080),
            visibleFrame: CGRect(x: 1512, y: 0, width: 1920, height: 1055), notch: nil,
            isBuiltIn: false, hasMenuBar: false
        )

        for size in IslandSize.allCases {
            for (name, display) in [("notch", notched), ("external", external)] {
                for expanded in [false, true] where !(expanded && size == .large && name == "external") {
                    model.preferences.islandSize = size
                    let state = IslandState()
                    state.display = display
                    state.isExpanded = expanded
                    let frame = IslandLayout.panelFrame(on: display, metrics: size.metrics)
                    let view = IslandView(model: model, state: state)
                        .frame(width: frame.width, height: frame.height)
                        .background(menuBarBackdrop(height: IslandLayout.notchSize(on: display).height))
                    write(view, size: frame.size, to: folder.appendingPathComponent("island-\(name)-\(size.rawValue)-\(expanded ? "expanded" : "compact").png"))
                }
            }
        }
        model.preferences.islandSize = .standard

        // A short line: the collapsed island narrows to fit it.
        model.player.showPreview(track: track, position: 15, artwork: model.player.artwork)
        for (name, display) in [("notch", notched), ("external", external)] {
            let state = IslandState()
            state.display = display
            state.lyricWidth = TextWidth.islandLines("Hold on", "坚持住", metrics: .standard)
            let frame = IslandLayout.panelFrame(on: display, metrics: .standard)
            let view = IslandView(model: model, state: state)
                .frame(width: frame.width, height: frame.height)
                .background(menuBarBackdrop(height: IslandLayout.notchSize(on: display).height))
            write(view, size: frame.size, to: folder.appendingPathComponent("island-\(name)-standard-fit.png"))
        }
        model.player.showPreview(track: track, position: 7, artwork: model.player.artwork)

        for hovering in [false, true] {
            let hover = HoverState()
            hover.isHovering = hovering
            let view = CardView(model: model, hover: hover)
                .environment(\.switchOverlayStyle, { _ in })
                .frame(width: CardLayout.size.width, height: CardLayout.size.height)
                .background(wallpaper)
            write(view, size: CardLayout.size, to: folder.appendingPathComponent("card\(hovering ? "-hover" : "").png"))
        }
        // The card keeps its own background even when the desktop lyrics
        // have none.
        let savedDesktop = model.preferences.appearance
        var transparent = LyricsAppearance()
        transparent.background = .none
        model.preferences.appearance = transparent
        for background in CardAppearance.Background.allCases {
            var card = CardAppearance()
            card.background = background
            model.preferences.cardAppearance = card
            let view = CardView(model: model, hover: HoverState())
                .frame(width: CardLayout.size.width, height: CardLayout.size.height)
                .background(lightWindow)
            write(view, size: CardLayout.size, to: folder.appendingPathComponent("card-\(background.rawValue)-light.png"))
        }
        model.preferences.cardAppearance = CardAppearance()
        model.preferences.appearance = savedDesktop

        let saved = model.preferences.appearance
        var variants: [(String, LyricsAppearance)] = []
        for background in LyricsAppearance.Background.allCases {
            var appearance = LyricsAppearance()
            appearance.background = background
            variants.append(("desktop-\(background.rawValue)", appearance))
        }
        var big = LyricsAppearance()
        big.fontSize = 44
        big.alignment = .leading
        variants.append(("desktop-large-karaoke", big))
        var withArtwork = LyricsAppearance()
        withArtwork.showsArtwork = true
        variants.append(("desktop-artwork-centered", withArtwork))
        for (name, appearance) in variants {
            model.preferences.appearance = appearance
            let size = CGSize(width: LyricsAppearance.defaultWidth, height: appearance.desktopHeight)
            let view = DesktopLyricsView(model: model, hover: HoverState())
                .frame(width: size.width, height: size.height)
                .background(wallpaper)
            write(view, size: size, to: folder.appendingPathComponent("\(name).png"))
        }

        // A short line: the bar fits it instead of the full width.
        model.player.showPreview(track: track, position: 15, artwork: model.player.artwork)
        for (name, background) in [("artwork", LyricsAppearance.Background.artwork), ("glass", .glass)] {
            var appearance = LyricsAppearance()
            appearance.background = background
            appearance.showsArtwork = name == "artwork"
            model.preferences.appearance = appearance
            let size = CGSize(width: LyricsAppearance.defaultWidth, height: appearance.desktopHeight)
            let view = DesktopLyricsView(model: model, hover: HoverState())
                .frame(width: size.width, height: size.height)
                .background(wallpaper)
            write(view, size: size, to: folder.appendingPathComponent("desktop-fit-\(name).png"))
        }

        // A lyric font other than the system one; the fitted width has to
        // measure that font, not the system one.
        print("FONTS-CHECK " + LyricFont.presets.map { "\($0.title)=\(LyricFont.isInstalled($0.name))" }.joined(separator: " "))
        let savedFont = model.preferences.lyricFontName
        for (name, family) in [("songti", "Songti SC"), ("menlo", "Menlo")] {
            model.preferences.lyricFontName = family
            model.preferences.appearance = LyricsAppearance()
            let size = CGSize(width: LyricsAppearance.defaultWidth, height: LyricsAppearance().desktopHeight)
            let view = DesktopLyricsView(model: model, hover: HoverState())
                .frame(width: size.width, height: size.height)
                .background(wallpaper)
            write(view, size: size, to: folder.appendingPathComponent("desktop-font-\(name).png"))
        }
        model.preferences.lyricFontName = savedFont
        model.player.showPreview(track: track, position: 7, artwork: model.player.artwork)

        // Readability over a white window, which is where plain white text
        // with a shadow failed.
        for legibility in [LyricsAppearance.Legibility.automatic, .backing, .shadow] {
            for weight in [LyricsAppearance.FontWeight.light, .medium, .bold] where legibility == .automatic || weight == .medium {
                var appearance = LyricsAppearance()
                appearance.background = .none
                appearance.legibility = legibility
                appearance.fontWeight = weight
                model.preferences.appearance = appearance
                let size = CGSize(width: LyricsAppearance.defaultWidth, height: appearance.desktopHeight)
                let view = DesktopLyricsView(model: model, hover: HoverState())
                    .frame(width: size.width, height: size.height)
                    .background(lightWindow)
                write(view, size: size, to: folder.appendingPathComponent("desktop-light-\(legibility.rawValue)-\(weight.rawValue).png"))
            }
        }
        // No background, unlocked, under the pointer: the faint grab area
        // and the regrouped controls.
        var bare = LyricsAppearance()
        bare.background = .none
        model.preferences.appearance = bare
        let lockedBefore = model.preferences.desktopLyricsLocked
        model.preferences.desktopLyricsLocked = false
        for hovering in [false, true] {
            let hover = HoverState()
            hover.isHovering = hovering
            let size = CGSize(width: LyricsAppearance.defaultWidth, height: bare.desktopHeight)
            let view = DesktopLyricsView(model: model, hover: hover)
                .environment(\.switchOverlayStyle, { _ in })
                .frame(width: size.width, height: size.height)
                .background(wallpaper)
            write(view, size: size, to: folder.appendingPathComponent("desktop-none-unlocked\(hovering ? "-hover" : "").png"))
        }
        model.preferences.desktopLyricsLocked = lockedBefore
        model.preferences.appearance = saved

        let windowSize = CGSize(width: 920, height: 600)
        let backdrop = ArtworkBackdrop(artwork: model.player.artwork)
            .overlay(alignment: .leading) {
                VStack(alignment: .leading, spacing: 22) {
                    Text("Morning light is coming through").font(.system(size: 28, weight: .bold))
                    Text("晨光正照进来").font(.system(size: 18, weight: .medium)).opacity(0.8)
                    Text("Hold on").font(.system(size: 28, weight: .bold)).opacity(0.4)
                }
                .foregroundStyle(.white)
                .padding(.leading, 360)
            }
        write(backdrop, size: windowSize, to: folder.appendingPathComponent("lyrics-window-backdrop.png"))

        // Explaining a line: the card under the lyrics.
        let explained = ArtworkBackdrop(artwork: model.player.artwork)
            .overlay(alignment: .bottom) {
                ExplanationCard(
                    explanation: LyricsController.LineExplanation(
                        lineID: 1,
                        line: document.lines[1].text,
                        phase: .done(
                            text: "歌手在说那些一直没敢说出口的心里话，到了夜里像回声一样一句句回到自己耳边。“singing back to me” 不是真的有人在唱，而是把回忆比作歌声。",
                            source: "本地存档（0 消耗）· DeepSeek · deepseek-flash"
                        )
                    ),
                    onClose: {}
                )
                .padding(.horizontal, 28)
                .padding(.bottom, 24)
                .padding(.leading, 340)
            }
            .environment(\.colorScheme, .dark)
        write(explained, size: windowSize, to: folder.appendingPathComponent("lyrics-window-explanation.png"))

        // Full-screen lyrics. The real view scrolls, which does not render
        // off screen, so the same pieces are laid out still here.
        for (name, screen) in [("immersive-laptop", CGSize(width: 1512, height: 982)), ("immersive-portrait", CGSize(width: 1080, height: 1600))] {
            let metrics = ImmersiveMetrics(screenWidth: screen.width, screenHeight: screen.height)
            let wide = screen.width > screen.height * 1.2
            let cover = min(screen.height * 0.42, screen.width * 0.26)
            let lines = document.lines + [LyricLine(id: 3, time: 18, text: "We are almost home", translation: "我们快到家了")]
            let view = ZStack {
                ArtworkBackdrop(artwork: model.player.artwork)
                Color.black.opacity(0.2)
                HStack(spacing: screen.width * 0.05) {
                    if wide {
                        ImmersiveNowPlaying(model: model, coverSize: cover, metrics: metrics)
                            .frame(width: cover)
                    }
                    VStack(alignment: wide ? .leading : .center, spacing: CGFloat(metrics.spacing)) {
                        ForEach(Array(lines.enumerated()), id: \.element.id) { index, line in
                            ImmersiveLine(line: line, distance: abs(index - 1), metrics: metrics, showsTranslation: true, centered: !wide, sweep: index == 1 ? { 0.55 } : nil)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: wide ? .leading : .center)
                }
                .padding(.horizontal, screen.width * 0.07)
            }
            .environment(\.colorScheme, .dark)
            write(view, size: screen, to: folder.appendingPathComponent("\(name).png"), scale: 1)
        }

        renderPopup(to: folder)
        renderRound7(to: folder)
        renderRound8(to: folder)
        renderBrand(to: folder)
        renderSettings(to: folder)
        checkSettingsWindow(to: folder)
    }

    /// Opens the real settings window and reports what the window server
    /// got: a title bar with its buttons, and the window's own tab bar
    /// drawn under them. Prints one SETTINGS-CHECK line and draws the whole
    /// window, title bar area included, on a few tabs and skins.
    static func checkSettingsWindow(to folder: URL) {
        let model = AppModel.shared
        let defaults = UserDefaults.standard
        let savedTab = defaults.string(forKey: "v2.settings.selectedTab")
        let savedStyle = model.preferences.settingsStyle
        defaults.set("general", forKey: "v2.settings.selectedTab")
        model.openSettings()
        RunLoop.current.run(until: Date().addingTimeInterval(1.5))
        guard let window = NSApp.windows.first(where: { $0.identifier?.rawValue == "lyris.settings" && $0.isVisible }) else {
            print("SETTINGS-CHECK FAIL no settings window opened")
            return
        }
        let close = window.standardWindowButton(.closeButton)
        let closeShown = close.map { !$0.isHidden } ?? false
        let healthy = window.styleMask.contains(.titled) && closeShown && window.contentView is NSHostingView<SettingsView>
        print("SETTINGS-CHECK \(healthy ? "OK" : "FAIL") titled=\(window.styleMask.contains(.titled)) closeButton=\(closeShown) transparentTitlebar=\(window.titlebarAppearsTransparent) hosting=\(window.contentView is NSHostingView<SettingsView>) frame=\(window.frame.size)")

        let shots: [(name: String, tab: String, style: PopupStyle)] = [
            ("settings-window", "general", savedStyle),
            ("settings-window-display", "display", savedStyle),
            ("settings-window-desktop", "desktopLyrics", savedStyle),
            ("settings-window-lyrics", "lyrics", savedStyle),
            ("settings-window-translation", "translation", savedStyle),
            ("settings-window-controls", "controls", savedStyle),
            ("settings-window-brand", "general", .brand),
            ("settings-window-solid", "general", .solid),
        ]
        for shot in shots {
            defaults.set(shot.tab, forKey: "v2.settings.selectedTab")
            model.preferences.settingsStyle = shot.style
            RunLoop.current.run(until: Date().addingTimeInterval(0.8))
            guard let frameView = window.contentView?.superview,
                  let rep = frameView.bitmapImageRepForCachingDisplay(in: frameView.bounds) else { continue }
            frameView.cacheDisplay(in: frameView.bounds, to: rep)
            if let png = rep.representation(using: .png, properties: [:]) {
                try? png.write(to: folder.appendingPathComponent("\(shot.name).png"))
                print("rendered \(shot.name).png")
            }
        }
        model.preferences.settingsStyle = savedStyle
        if let savedTab {
            defaults.set(savedTab, forKey: "v2.settings.selectedTab")
        } else {
            defaults.removeObject(forKey: "v2.settings.selectedTab")
        }
        window.close()
    }

    /// Settings pages over the cover gradient, with nothing playing too.
    /// Forms only draw in a real window, so these come from a hidden one
    /// instead of ImageRenderer; the tab bar is not included.
    static func renderSettings(to folder: URL) {
        let model = AppModel.shared
        let size = CGSize(width: 580, height: 540)
        let artwork = model.player.artwork
        for playing in [true, false] {
            if !playing {
                model.player.showPreview(track: model.player.track ?? Track(id: "spotify:track:none", title: "", artist: "", album: "", duration: 1), position: 0, artwork: nil)
            }
            for (name, page) in SettingsView.previewPages(model: model) where playing || name == "general" {
                let view = page
                    .frame(width: size.width, height: size.height)
                    .scrollContentBackground(.hidden)
                    .tint(BrandBackdrop.coral)
                    .environment(\.colorScheme, .dark)
                    .background(SettingsBackdrop(model: model))
                snapshot(view, size: size, to: folder.appendingPathComponent("settings-\(name)\(playing ? "" : "-idle").png"))
            }
        }
        if let track = model.player.track {
            model.player.showPreview(track: track, position: 7, artwork: artwork)
        }
    }

    /// Draws a view the way it shows in a window, for controls that
    /// ImageRenderer leaves blank.
    private static func snapshot<V: View>(_ view: V, size: CGSize, to url: URL) {
        let hosting = NSHostingView(rootView: view)
        hosting.frame = CGRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: hosting.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = hosting
        window.setFrameOrigin(NSPoint(x: -20000, y: -20000))
        window.orderFront(nil)
        hosting.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.8))
        defer { window.orderOut(nil) }
        guard let rep = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else {
            FileHandle.standardError.write(Data("could not snapshot \(url.lastPathComponent)\n".utf8))
            return
        }
        hosting.cacheDisplay(in: hosting.bounds, to: rep)
        guard let png = rep.representation(using: .png, properties: [:]) else { return }
        try? png.write(to: url)
        print("rendered \(url.lastPathComponent)")
    }

    /// The app icon as macOS loads it from the bundle, at Dock, Finder and
    /// list sizes, and the menu-bar glyph on light and dark menu bars.
    static func renderBrand(to folder: URL) {
        let icon = NSApp.applicationIconImage ?? NSImage()
        let sizes: [CGFloat] = [128, 64, 32, 16]
        let icons = HStack(spacing: 0) {
            ForEach([false, true], id: \.self) { dark in
                HStack(alignment: .center, spacing: 18) {
                    ForEach(sizes, id: \.self) { size in
                        Image(nsImage: icon).resizable().interpolation(.high).frame(width: size, height: size)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(white: dark ? 0.13 : 0.95))
            }
        }
        write(icons, size: CGSize(width: 640, height: 170), to: folder.appendingPathComponent("brand-app-icon.png"))

        let bars = VStack(spacing: 0) {
            ForEach([false, true], id: \.self) { dark in
                HStack(spacing: 14) {
                    Text("12:08").font(.system(size: 13))
                    Image(systemName: "wifi").font(.system(size: 13))
                    Image(nsImage: MenuBarGlyph.image).renderingMode(.template)
                    Spacer()
                    Image(nsImage: MenuBarGlyph.image).renderingMode(.template).resizable().frame(width: 72, height: 72)
                }
                .foregroundStyle(dark ? Color.white : Color.black.opacity(0.85))
                .padding(.horizontal, 14)
                .frame(maxHeight: .infinity)
                .background(Color(white: dark ? 0.16 : 0.9))
            }
        }
        write(bars, size: CGSize(width: 260, height: 180), to: folder.appendingPathComponent("brand-menu-bar.png"))
    }

    /// The menu-bar window in each background.
    static func renderPopup(to folder: URL) {
        let model = AppModel.shared
        let saved = (model.preferences.popupStyle, model.preferences.popupBackdrop)
        model.preferences.popupBackdrop = 1
        for style in PopupStyle.allCases {
            model.preferences.popupStyle = style
            let view = MenuBarView(model: model)
                .background(Color(white: 0.16))
                .frame(maxHeight: .infinity, alignment: .top)
            write(view, size: CGSize(width: 340, height: 480), to: folder.appendingPathComponent("popup-\(style.rawValue).png"))
        }
        // Locked desktop lyrics: the unlock bar.
        let lockedBefore = model.preferences.desktopLyricsLocked
        model.preferences.popupStyle = .artwork
        model.preferences.desktopLyricsLocked = true
        write(
            MenuBarView(model: model).background(Color(white: 0.16)).frame(maxHeight: .infinity, alignment: .top),
            size: CGSize(width: 340, height: 520),
            to: folder.appendingPathComponent("popup-locked.png")
        )
        model.preferences.desktopLyricsLocked = lockedBefore
        model.preferences.popupStyle = saved.0
        model.preferences.popupBackdrop = saved.1
    }

    /// Round 7: whole-bar opacity, the volume and playback controls, and
    /// the menu-bar window drawn in a real window so the slider shows.
    static func renderRound7(to folder: URL) {
        let model = AppModel.shared
        let savedAppearance = model.preferences.appearance
        let lockedBefore = model.preferences.desktopLyricsLocked
        model.preferences.desktopLyricsLocked = false
        let size = CGSize(width: LyricsAppearance.defaultWidth, height: LyricsAppearance().desktopHeight)

        // Overall opacity takes the words down with the background; under
        // the pointer the bar comes back to full.
        for (name, opacity, hovering) in [("desktop-opacity-50", 0.5, false), ("desktop-opacity-50-hover", 0.5, true), ("desktop-opacity-25", 0.25, false)] {
            var appearance = LyricsAppearance()
            appearance.background = .artwork
            appearance.overallOpacity = opacity
            model.preferences.appearance = appearance
            let hover = HoverState()
            hover.isHovering = hovering
            let view = DesktopLyricsView(model: model, hover: hover)
                .environment(\.switchOverlayStyle, { _ in })
                .frame(width: size.width, height: size.height)
                .background(wallpaper)
            write(view, size: size, to: folder.appendingPathComponent("\(name).png"))
        }
        model.preferences.appearance = savedAppearance
        model.preferences.desktopLyricsLocked = lockedBefore

        // The level that shows after a scroll or a shortcut.
        let flash = ZStack(alignment: .bottomTrailing) {
            CardView(model: model, hover: HoverState())
                .environment(\.switchOverlayStyle, { _ in })
            VolumeFlash(model: model, pinned: true)
                .padding(8)
        }
        .frame(width: CardLayout.size.width, height: CardLayout.size.height)
        .background(wallpaper)
        write(flash, size: CardLayout.size, to: folder.appendingPathComponent("card-volume-flash.png"))

        // The menu-bar window with shuffle, repeat and the volume slider.
        // Sliders and menus only draw in a real window.
        let popup = MenuBarView(model: model)
            .frame(width: 340)
            .fixedSize(horizontal: false, vertical: true)
            .frame(width: 340, height: 560, alignment: .top)
            .background(Color(white: 0.16))
        snapshot(popup, size: CGSize(width: 340, height: 560), to: folder.appendingPathComponent("popup-controls-window.png"))
    }

    /// Round 8: the Spotify-style control bars, the queue list on the card
    /// and the desktop lyrics, and the one-slider glass levels. Menus and
    /// sliders only draw in a real window, so these use `snapshot`; glass
    /// itself is composited by the window server and still comes out flat.
    static func renderRound8(to folder: URL) {
        let model = AppModel.shared
        let savedAppearance = model.preferences.appearance
        let savedCard = model.preferences.cardAppearance
        let lockedBefore = model.preferences.desktopLyricsLocked
        let savedFits = model.preferences.desktopFitsLyrics
        model.preferences.desktopLyricsLocked = false
        model.previewUpNext = [
            UpNextItem(id: "p1", title: "Golden Hour Drive", artist: "Lyris Preview", duration: 214),
            UpNextItem(id: "p2", title: "海边的风", artist: "示例歌手", duration: 247, isLiked: true),
            UpNextItem(id: "p3", title: "Paper Planes and Satellites", artist: "The Long Name Band", duration: 301),
            UpNextItem(id: "p4", title: "Slow Morning", artist: "Lyris Preview", duration: 188),
            UpNextItem(id: "p5", title: "夜航", artist: "示例歌手", duration: 262, isLiked: true),
            UpNextItem(id: "p6", title: "Last Train Home", artist: "Lyris Preview", duration: 233),
            UpNextItem(id: "p7", title: "Afterglow", artist: "Lyris Preview", duration: 199),
        ]
        defer {
            model.previewUpNext = nil
            model.previewUpEarlier = []
            model.preferences.appearance = savedAppearance
            model.preferences.cardAppearance = savedCard
            model.preferences.desktopLyricsLocked = lockedBefore
        }

        // The card under the pointer: full transport, volume bar between
        // the times, then like, playlist, queue, devices and styles.
        for (name, showsQueue, above) in [("card-controls", false, false), ("card-queue-below", true, false), ("card-queue-above", true, true)] {
            let hover = HoverState()
            hover.isHovering = true
            hover.showsQueue = showsQueue
            hover.queueAbove = above
            let size = CGSize(width: CardLayout.size.width, height: CardLayout.size.height + (showsQueue ? CardLayout.queueHeight : 0))
            let view = CardView(model: model, hover: hover)
                .environment(\.switchOverlayStyle, { _ in })
                .frame(width: size.width, height: size.height)
                .background(wallpaper)
            snapshot(view, size: size, to: folder.appendingPathComponent("\(name).png"))
        }

        // The card dragged to other sizes: a low strip, a narrow card
        // under the pointer, two rows, a large cover, and the queue inside
        // a tall card or one with the queue switched on.
        let forms: [(String, CGSize, Bool, Bool)] = [
            ("card-form-strip-lowest", CardGeometry.minimumPanelSize, false, false),
            ("card-form-strip", CGSize(width: 320, height: 76), false, false),
            ("card-form-strip-tall", CGSize(width: 340, height: 104), false, false),
            ("card-form-narrow-hover", CGSize(width: 256, height: 136), true, false),
            ("card-form-stacked", CGSize(width: 376, height: 196), false, false),
            ("card-form-stacked-hover", CGSize(width: 376, height: 196), true, false),
            ("card-form-cover", CGSize(width: 332, height: 344), false, false),
            ("card-form-cover-hover", CGSize(width: 332, height: 344), true, false),
            ("card-form-cover-tall-queue", CGSize(width: 332, height: 620), false, false),
            ("card-form-cover-wide", CGSize(width: 612, height: 572), false, false),
            ("card-form-cover-wide-queue", CGSize(width: 612, height: 572), true, true),
        ]
        for (name, size, hovering, showsQueue) in forms {
            let hover = HoverState()
            hover.isHovering = hovering
            hover.showsQueue = showsQueue
            hover.cardSize = size
            let view = CardView(model: model, hover: hover)
                .environment(\.switchOverlayStyle, { _ in })
                .frame(width: size.width, height: size.height)
                .background(wallpaper)
            snapshot(view, size: size, to: folder.appendingPathComponent("\(name).png"))
        }

        // The edge or corner under the pointer lights up: the cursor
        // cannot change while another app is in front.
        let marks: [(String, CGSize, CardResizeEdges)] = [
            ("card-edge-right", CardLayout.size, [.right]),
            ("card-edge-top", CGSize(width: 376, height: 196), [.top]),
            ("card-edge-corner", CGSize(width: 332, height: 344), [.bottom, .right]),
        ]
        for (name, size, edges) in marks {
            let hover = HoverState()
            hover.isHovering = true
            hover.cardSize = size
            hover.resizeEdges = edges
            let view = CardView(model: model, hover: hover)
                .environment(\.switchOverlayStyle, { _ in })
                .frame(width: size.width, height: size.height)
                .background(wallpaper)
            snapshot(view, size: size, to: folder.appendingPathComponent("\(name).png"))
        }

        // No lyrics found: each surface offers the search by hand.
        if let track = model.player.track, let document = model.lyrics.document {
            model.lyrics.showPreviewNotFound(for: track)
            for (name, size) in [("card-notfound", CardLayout.size), ("card-notfound-cover", CGSize(width: 332, height: 344))] {
                let hover = HoverState()
                hover.cardSize = size
                let view = CardView(model: model, hover: hover)
                    .environment(\.switchOverlayStyle, { _ in })
                    .frame(width: size.width, height: size.height)
                    .background(wallpaper)
                snapshot(view, size: size, to: folder.appendingPathComponent("\(name).png"))
            }
            snapshot(
                MenuBarView(model: model).background(Color(white: 0.16)).frame(maxHeight: .infinity, alignment: .top),
                size: CGSize(width: 340, height: 480),
                to: folder.appendingPathComponent("popup-notfound.png")
            )
            model.lyrics.showPreview(document, for: track)
        }

        // The queue with the songs from before the playing one above the
        // next ones. On screen the list rests at the first next song and
        // these are a scroll up away; the snapshot may show them at the top.
        model.previewUpEarlier = [
            UpNextItem(id: "e1", title: "First Light", artist: "Lyris Preview", duration: 205, isEarlier: true),
            UpNextItem(id: "e2", title: "昨天的雨", artist: "示例歌手", duration: 231, isEarlier: true, isLiked: true),
            UpNextItem(id: "e3", title: "Before the Chorus", artist: "Lyris Preview", duration: 176, isEarlier: true),
        ]
        do {
            let size = CGSize(width: 332, height: 620)
            let hover = HoverState()
            hover.cardSize = size
            let view = CardView(model: model, hover: hover)
                .environment(\.switchOverlayStyle, { _ in })
                .frame(width: size.width, height: size.height)
                .background(wallpaper)
            snapshot(view, size: size, to: folder.appendingPathComponent("card-queue-earlier.png"))
        }
        model.previewUpEarlier = []

        // The sheet for searching LRCLIB by hand, with sample results.
        let hits = [
            LyricsSearchHit(id: 1, title: "Vampire", artist: "Lyris Preview", album: "Sample Album", duration: 285, isSynced: true, lrc: "[00:12.00]First line of the song\n[00:18.00]Second line follows"),
            LyricsSearchHit(id: 2, title: "Vampire (Live)", artist: "Lyris Preview", album: "Live at the Hall", duration: 301, isSynced: true, lrc: "[00:20.00]First line of the song\n[00:27.00]Second line follows"),
            LyricsSearchHit(id: 3, title: "ヴァンパイア", artist: "示例歌手", album: "", duration: 284, isSynced: false, lrc: "一行歌词\n第二行歌词"),
            LyricsSearchHit(id: 4, title: "Vampire", artist: "Another Band", album: "Other Songs", duration: 198, isSynced: true, lrc: "[00:05.00]A different song entirely"),
        ]
        let searchSize = CGSize(width: 540, height: 460)
        snapshot(
            ManualLyricsSearchView(model: model, previewQuery: "Vampire Lyris Preview", previewHits: hits)
                .background(Color(nsColor: .windowBackgroundColor)),
            size: searchSize,
            to: folder.appendingPathComponent("lyrics-manual-search.png")
        )

        // The desktop bar under the pointer, wide and at its narrowest,
        // then with the queue open under it.
        var appearance = LyricsAppearance()
        appearance.background = .artwork
        model.preferences.appearance = appearance
        let barHeight = appearance.desktopHeight
        let savedWidth = model.preferences.desktopLyricsWidth
        for (name, width, showsQueue) in [("desktop-controls", 760.0, false), ("desktop-controls-narrow", 440.0, false), ("desktop-queue", 760.0, true)] {
            model.preferences.desktopLyricsWidth = width
            let hover = HoverState()
            hover.isHovering = true
            hover.showsQueue = showsQueue
            let size = CGSize(width: width, height: barHeight + (showsQueue ? DesktopQueueLayout.height : 0))
            let view = DesktopLyricsView(model: model, hover: hover)
                .environment(\.switchOverlayStyle, { _ in })
                .frame(width: size.width, height: size.height)
                .background(wallpaper)
            snapshot(view, size: size, to: folder.appendingPathComponent("\(name).png"))
        }
        model.preferences.desktopLyricsWidth = savedWidth

        // One slider for glass and frost, from clear to solid, over a white
        // page in light and dark mode. Glass only draws through the window
        // server, so these are real screen captures.
        model.preferences.desktopFitsLyrics = false
        for background in [LyricsAppearance.Background.glass, .frosted] {
            for dark in [false, true] {
                for level in [0.0, 0.25, 0.5, 0.75, 1.0] {
                    var look = LyricsAppearance()
                    look.background = background
                    look.frost = level
                    model.preferences.appearance = look
                    let size = CGSize(width: 600, height: look.desktopHeight)
                    let view = DesktopLyricsView(model: model, hover: HoverState())
                        .environment(\.switchOverlayStyle, { _ in })
                        .environment(\.colorScheme, dark ? .dark : .light)
                        .frame(width: size.width, height: size.height)
                        .background(lightWindow)
                    let name = "desktop-\(background.rawValue)-\(dark ? "dark" : "light")-\(Int(level * 100))"
                    screenCapture(view, size: size, dark: dark, to: folder.appendingPathComponent("\(name)-screen.png"))
                }
            }
        }
        // Dark mode with the shade set to light: white glass again.
        for level in [0.0, 0.25, 0.5] {
            var look = LyricsAppearance()
            look.background = .glass
            look.frost = level
            look.shade = .light
            model.preferences.appearance = look
            let size = CGSize(width: 600, height: look.desktopHeight)
            let view = DesktopLyricsView(model: model, hover: HoverState())
                .environment(\.switchOverlayStyle, { _ in })
                .environment(\.colorScheme, .dark)
                .frame(width: size.width, height: size.height)
                .background(lightWindow)
            screenCapture(view, size: size, dark: true, to: folder.appendingPathComponent("desktop-glass-dark-shade-light-\(Int(level * 100))-screen.png"))
        }
        model.preferences.desktopFitsLyrics = savedFits
        glassProbe(to: folder)
    }

    /// Plain glass over a white page, light and dark, through the window
    /// server: which variants add a grey haze and which stay clean.
    private static func glassProbe(to folder: URL) {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            let variants: [(String, Glass, Double)] = [
                ("clear", .clear, 1),
                ("clear+white25", .clear.tint(.white.opacity(0.25)), 1),
                ("clear+white50", .clear.tint(.white.opacity(0.5)), 1),
                ("regular", .regular, 1),
                ("regular 50%", .regular, 0.5),
                ("regular 25%", .regular, 0.25),
            ]
            for dark in [false, true] {
                let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
                let view = ZStack {
                    lightWindow
                    VStack(spacing: 0) {
                        ForEach(0..<2, id: \.self) { row in
                            HStack(spacing: 0) {
                                ForEach(0..<3, id: \.self) { column in
                                    let variant = variants[row * 3 + column]
                                    ZStack {
                                        Color.clear
                                            .glassEffect(variant.1, in: shape)
                                            .opacity(variant.2)
                                        Text(variant.0)
                                            .font(.system(size: 15, weight: .semibold))
                                    }
                                    .padding(14)
                                    .frame(width: 300, height: 100)
                                }
                            }
                        }
                    }
                }
                .environment(\.colorScheme, dark ? .dark : .light)
                screenCapture(view, size: CGSize(width: 900, height: 200), dark: dark, to: folder.appendingPathComponent("probe-glass-\(dark ? "dark" : "light")-screen.png"))
            }
        }
        #endif
    }

    /// Shows a view in an on-screen window and grabs that part of the
    /// screen with `screencapture`, which goes through the window server,
    /// so glass looks as it really does. Needs screen recording access;
    /// prints one SCREEN-CAPTURE line saying whether it worked.
    private static func screenCapture<V: View>(_ view: V, size: CGSize, dark: Bool = false, to url: URL) {
        guard let screen = NSScreen.screens.first else { return }
        let topLeft = CGPoint(x: 80, y: 140)
        let hosting = NSHostingView(rootView: view)
        hosting.frame = CGRect(origin: .zero, size: size)
        let origin = CGPoint(x: screen.frame.minX + topLeft.x, y: screen.frame.maxY - topLeft.y - size.height)
        let window = NSWindow(contentRect: CGRect(origin: origin, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = hosting
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.level = .statusBar
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.orderFrontRegardless()
        RunLoop.current.run(until: Date().addingTimeInterval(1.2))
        defer { window.orderOut(nil) }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        process.arguments = ["-x", "-R", "\(Int(topLeft.x)),\(Int(topLeft.y)),\(Int(size.width)),\(Int(size.height))", url.path]
        do {
            try process.run()
            process.waitUntilExit()
        } catch {
            print("SCREEN-CAPTURE FAIL \(url.lastPathComponent) \(error.localizedDescription)")
            return
        }
        let bytes = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
        print("SCREEN-CAPTURE \(process.terminationStatus == 0 && bytes > 0 ? "OK" : "FAIL") \(url.lastPathComponent) status=\(process.terminationStatus) bytes=\(bytes)")
    }

    private static func write<V: View>(_ view: V, size: CGSize, to url: URL, scale: CGFloat = 2) {
        let renderer = ImageRenderer(content: view.frame(width: size.width, height: size.height).environment(\.rendersStatically, true))
        renderer.scale = scale
        guard let image = renderer.nsImage,
              let tiff = image.tiffRepresentation,
              let bitmap = NSBitmapImageRep(data: tiff),
              let png = bitmap.representation(using: .png, properties: [:]) else {
            FileHandle.standardError.write(Data("could not render \(url.lastPathComponent)\n".utf8))
            return
        }
        try? png.write(to: url)
        print("rendered \(url.lastPathComponent)")
    }

    private static var wallpaper: some View {
        LinearGradient(
            colors: [Color(red: 0.96, green: 0.58, blue: 0.36), Color(red: 0.42, green: 0.36, blue: 0.86)],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }

    /// A bright document window, the hardest background for white lyrics.
    private static var lightWindow: some View {
        ZStack(alignment: .topLeading) {
            Color(white: 0.97)
            VStack(alignment: .leading, spacing: 9) {
                ForEach(0..<14, id: \.self) { index in
                    Capsule()
                        .fill(Color(white: 0.78))
                        .frame(width: CGFloat(260 + (index * 97) % 420), height: 7)
                }
            }
            .padding(18)
        }
    }

    // MARK: Accessibility walk

    /// Puts every surface on screen in the state where a Mac hung on
    /// 2026-12-09 ("手动搜索…" had opened the lyrics window and its sheet,
    /// then an accessibility client read the windows and the main thread
    /// never came back), and keeps the app running so CI can read its
    /// windows from outside, the way VoiceOver or a window manager does.
    /// A heartbeat line twice a second shows the main thread is alive.
    static func holdForAccessibilityClient(track: Track, document: LyricsDocument) {
        let model = AppModel.shared
        let environment = ProcessInfo.processInfo.environment
        let seconds = environment["LYRIS_AX_HOLD"].flatMap(TimeInterval.init) ?? 200
        // `LYRIS_AX_SCENARIO` narrows it down to some surfaces, joined by
        // "+": card, popup, desktop, island, window (the lyrics window),
        // sheet (the window with the search sheet; "late" puts the sheet
        // up two seconds after the window), about; "loaded" for a song
        // that has lyrics; "probe" for the known system hang; "menubar"
        // for the real menu-bar window (see `MenuBarPopupWatch`). Unset,
        // every surface shows at once.
        let scenario = environment["LYRIS_AX_SCENARIO"] ?? "all"
        let parts = Set(scenario.split(separator: "+").map(String.init))
        func wants(_ name: String) -> Bool { parts.contains("all") || parts.contains(name) }
        let popupWatch = parts.contains("menubar") ? MenuBarPopupWatch(model: model, closesDirectly: parts.contains("oldclose"), clicksItself: parts.contains("selfclick")) : nil

        var hosted: [NSWindow] = []
        func host<V: View>(_ view: V, size: CGSize) {
            let hosting = NSHostingView(rootView: view)
            hosting.frame = CGRect(origin: .zero, size: size)
            let window = NSWindow(contentRect: hosting.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = hosting
            window.setFrameOrigin(NSPoint(x: 40 + hosted.count * 30, y: 40 + hosted.count * 30))
            window.orderFront(nil)
            hosting.layoutSubtreeIfNeeded()
            hosted.append(window)
        }

        if !parts.contains("loaded") {
            model.lyrics.showPreviewNotFound(for: track)
        }
        if wants("card") {
            let hover = HoverState()
            hover.onResize = { _ in }
            host(CardView(model: model, hover: hover).environment(\.switchOverlayStyle, { _ in }), size: CardLayout.size)
        }
        if wants("popup") {
            host(MenuBarView(model: model), size: CGSize(width: 340, height: 480))
        }
        if wants("desktop") {
            let hover = HoverState()
            hover.isHovering = true
            host(
                DesktopLyricsView(model: model, hover: hover).environment(\.switchOverlayStyle, { _ in }),
                size: CGSize(width: LyricsAppearance.defaultWidth, height: LyricsAppearance().desktopHeight)
            )
        }
        if wants("island") {
            let display = DisplayDescriptor(
                id: 1, name: "Built-in", frame: CGRect(x: 0, y: 0, width: 1512, height: 982),
                visibleFrame: CGRect(x: 0, y: 0, width: 1512, height: 950), notch: CGSize(width: 185, height: 32),
                isBuiltIn: true, hasMenuBar: true
            )
            let island = IslandState()
            island.display = display
            island.isExpanded = true
            let frame = IslandLayout.panelFrame(on: display, metrics: model.preferences.islandSize.metrics)
            host(IslandView(model: model, state: island), size: frame.size)
        }
        if parts.contains("probe") {
            // The search in SwiftUI's own `.sheet`: the arrangement that
            // hangs on macOS 27 (see `WindowSheet`). Not in the CI set;
            // run it to see whether a later macOS has fixed it.
            let root = Color.gray.sheet(isPresented: .constant(true)) { ManualLyricsSearchView(model: model) }
            let hosting = NSHostingView(rootView: root)
            hosting.frame = CGRect(x: 0, y: 0, width: 600, height: 520)
            let window = NSWindow(contentRect: hosting.frame, styleMask: [.titled, .closable], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = hosting
            window.center()
            window.makeKeyAndOrderFront(nil)
            hosted.append(window)
        }
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        if parts.contains("sheet"), parts.contains("late") {
            // The lyrics window's own menu: the window first, the sheet
            // two seconds later.
            model.openLyricsWindow()
            RunLoop.current.run(until: Date().addingTimeInterval(2))
            model.lyrics.showsManualSearch = true
        } else if wants("sheet") {
            // The hint: the lyrics window and the search sheet in one go.
            model.searchLyricsByHand()
        } else if wants("window") {
            model.openLyricsWindow()
        }
        if parts.contains("about") {
            UserDefaults.standard.set("about", forKey: "v2.settings.selectedTab")
            model.openSettings()
        }
        say("AX-HOLD ready scenario=\(scenario) windows=\(NSApp.windows.filter(\.isVisible).count)")
        if wants("sheet"), let folder = environment["LYRIS_RENDER_PREVIEWS"],
           let window = NSApp.windows.first(where: { $0.identifier?.rawValue == "lyris.lyrics" }),
           let screen = NSScreen.screens.first {
            // What the sheet looks like over the lyrics window.
            RunLoop.current.run(until: Date().addingTimeInterval(3))
            let frame = window.frame
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            process.arguments = [
                "-x", "-R",
                "\(Int(frame.minX - screen.frame.minX)),\(Int(screen.frame.maxY - frame.maxY)),\(Int(frame.width)),\(Int(frame.height))",
                URL(fileURLWithPath: folder).appendingPathComponent("ax-search-sheet.png").path,
            ]
            try? process.run()
            process.waitUntilExit()
            say("AX-HOLD captured status=\(process.terminationStatus) sheets=\(window.sheets.count)")
        }

        let started = Date()
        let timer = Timer(timeInterval: 0.5, repeats: true) { _ in
            say("AX-HEARTBEAT \(Int(Date().timeIntervalSince(started) * 2))")
            MainActor.assumeIsolated { popupWatch?.tick() }
        }
        RunLoop.current.add(timer, forMode: .common)
        RunLoop.current.run(until: Date().addingTimeInterval(seconds))
        timer.invalidate()
        say("AX-HOLD done")
    }

    /// For `scripts/menubar-check.sh`, which clicks the menu-bar icon from
    /// outside: logs when the window under the icon opens and closes, and
    /// the first time it is open does what its "手动搜索…" button does.
    @MainActor
    private final class MenuBarPopupWatch {
        private let model: AppModel
        /// The earlier way, `NSWindow.close()`, kept to show the check
        /// tells the two apart.
        private let closesDirectly: Bool
        /// Presses the status item's button from inside, at 3 and 10
        /// seconds, instead of waiting for clicks from outside.
        private let clicksItself: Bool
        private var wasOpen = false
        private var openTicks = 0
        private var ticks = 0
        private var hasActed = false
        private var lastWindows = ""

        init(model: AppModel, closesDirectly: Bool, clicksItself: Bool) {
            self.model = model
            self.closesDirectly = closesDirectly
            self.clicksItself = clicksItself
        }

        private var popup: NSWindow? {
            NSApp.windows.first { window in
                window.isVisible && !window.styleMask.contains(.titled)
                    && !window.className.contains("StatusBar")
                    && window.frame.width > 200 && window.frame.height > 100
            }
        }

        func tick() {
            ticks += 1
            let windows = NSApp.windows.map { window in
                "\(window.className)\(window.isVisible ? "+" : "-")\(window.styleMask.contains(.titled) ? "T" : "")\(Int(window.frame.width))x\(Int(window.frame.height))"
            }.joined(separator: " ")
            if windows != lastWindows {
                lastWindows = windows
                PreviewRenderer.say("AX-WINDOWS \(windows)")
            }
            if clicksItself, ticks == 6 || ticks == 20 {
                let button = MenuBarPopup.statusButton
                PreviewRenderer.say("AX-POPUP pressing button=\(button != nil)")
                button?.performClick(nil)
            }
            let popup = popup
            if (popup != nil) != wasOpen {
                wasOpen = popup != nil
                openTicks = 0
                PreviewRenderer.say("AX-POPUP \(wasOpen ? "open" : "closed") \(popup?.className ?? "")")
            }
            guard let popup, !hasActed else { return }
            openTicks += 1
            guard openTicks >= 3 else { return }
            hasActed = true
            if closesDirectly {
                model.searchLyricsByHand()
                popup.close()
            } else {
                MenuBarPopup.close(popup)
                model.searchLyricsByHand()
            }
            PreviewRenderer.say("AX-POPUP acted \(closesDirectly ? "close()" : "click")")
        }
    }

    /// Straight to the log: a hung run never flushes what `print` holds.
    nonisolated fileprivate static func say(_ text: String) {
        FileHandle.standardOutput.write(Data((text + "\n").utf8))
    }

    private static func menuBarBackdrop(height: CGFloat) -> some View {
        VStack(spacing: 0) {
            Color(white: 0.92).frame(height: height)
            Color(red: 0.55, green: 0.62, blue: 0.72)
        }
    }

    /// A cover with distinct corners, so the backdrop's color mesh shows.
    private static func sampleArtwork() -> Artwork {
        let image = NSImage(size: NSSize(width: 120, height: 120), flipped: false) { rect in
            NSGradient(colors: [.systemPink, .systemOrange])?.draw(in: rect, angle: 45)
            NSColor.systemTeal.setFill()
            NSBezierPath(ovalIn: NSRect(x: 64, y: 64, width: 70, height: 70)).fill()
            NSColor.systemIndigo.setFill()
            NSBezierPath(ovalIn: NSRect(x: -14, y: -14, width: 60, height: 60)).fill()
            return true
        }
        return Artwork(image: image, tint: .systemPink)
    }
}
