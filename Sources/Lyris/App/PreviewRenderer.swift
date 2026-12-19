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

    static func render(to folder: URL) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // Checks against the real system instead of pictures.
        switch ProcessInfo.processInfo.environment["LYRIS_PREVIEW_SET"] {
        case "fullscreen":
            SystemProbes.watchFullScreen()
            return
        case "events":
            SystemProbes.checkAppleEvents()
            return
        case "showcase":
            renderShowcase(to: folder)
            return
        default:
            break
        }
        let model = AppModel.shared
        let track = Track(id: "spotify:track:preview", title: "Morning Light", artist: "Lyris Preview", album: "Sample", duration: 200)
        let document = LyricsDocument(kind: .synced, lines: [
            LyricLine(id: 0, time: 1, text: "Morning light is coming through", translation: "晨光正照进来"),
            LyricLine(id: 1, time: 6, text: "And every word I never said is finally singing back to me tonight", translation: "那些没说出口的话，今晚终于一句句唱回给我听"),
            LyricLine(id: 2, time: 14, text: "Hold on", translation: "坚持住"),
        ], source: "Preview")
        model.player.showPreview(track: track, position: 7, artwork: sampleArtwork())
        model.lyrics.showPreview(document, for: track)
        seedPreviewHistory(on: model)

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
        for (name, background) in [("artwork", LyricsAppearance.Background.artwork), ("prism", .prism)] {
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

    private static func seedPreviewHistory(on model: AppModel) {
        let now = Date()
        func sampleEntry(
            title: String,
            artist: String,
            album: String,
            source: PlayerSource,
            plays: [(hoursAgo: Double, seconds: Double)]
        ) -> ListeningHistoryStore.StoredEntry {
            let key = ListeningTrackRecord.makeKey(title: title, artist: artist, source: source)
            let events = plays.map {
                ListeningPlayEvent(playedAt: now.addingTimeInterval(-$0.hoursAgo * 3600), listenedSeconds: $0.seconds)
            }
            let record = ListeningTrackRecord(
                key: key,
                title: title,
                artist: artist,
                album: album,
                source: source,
                durationSeconds: plays.first?.seconds ?? 210,
                plays: events
            )
            let fakeURL = URL(fileURLWithPath: "/tmp").appendingPathComponent(ListeningTrackRecord.fileName(for: record))
            return ListeningHistoryStore.StoredEntry(fileURL: fakeURL, record: record)
        }

        model.history.showPreview([
            sampleEntry(
                title: "晴天",
                artist: "周杰伦",
                album: "叶惠美",
                source: .appleMusic,
                plays: [(1.2, 269), (6.5, 269), (28, 269), (54, 269)]
            ),
            sampleEntry(
                title: "Morning Light",
                artist: "Lyris Preview",
                album: "Aurora",
                source: .spotify,
                plays: [(0.4, 200), (14, 200), (48, 200)]
            ),
            sampleEntry(
                title: "夜に駆ける",
                artist: "YOASOBI",
                album: "THE BOOK",
                source: .spotify,
                plays: [(3.0, 261), (36, 261)]
            ),
            sampleEntry(
                title: "七里香",
                artist: "周杰伦",
                album: "七里香",
                source: .appleMusic,
                plays: [(5.0, 299), (72, 299)]
            ),
        ])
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
            ("settings-window-history", "history", savedStyle),
            ("settings-window-controls", "controls", savedStyle),
            ("settings-window-prism", "history", .prism),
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
            .frame(width: 368)
            .fixedSize(horizontal: false, vertical: true)
            .frame(width: 368, height: 610, alignment: .top)
            .background(Color(white: 0.16))
        snapshot(popup, size: CGSize(width: 368, height: 610), to: folder.appendingPathComponent("popup-controls-window.png"))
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
        for background in [LyricsAppearance.Background.prism, .frosted] {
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
            look.background = .prism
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
        // Real WindowServer glass check for Dynamic Island in Prism Glass mode.
        let savedIslandBackdrop = model.preferences.islandBackdrop
        let savedIslandNotchMode = model.preferences.islandNotchMode
        model.preferences.islandBackdrop = .prism
        model.preferences.islandNotchMode = .automatic
        let extDisplay = DisplayDescriptor(
            id: 2, name: "External",
            frame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
            visibleFrame: CGRect(x: 0, y: 0, width: 1920, height: 1055),
            notch: nil, isBuiltIn: false, hasMenuBar: true
        )
        let islandState = IslandState()
        islandState.display = extDisplay
        islandState.isExpanded = false
        let islandPreview = IslandView(model: model, state: islandState)
            .frame(width: 440, height: 120, alignment: .top)
            .background(lightWindow)
        screenCapture(islandPreview, size: CGSize(width: 440, height: 120), dark: true, to: folder.appendingPathComponent("island-prism-external-screen.png"))
        model.preferences.islandBackdrop = savedIslandBackdrop
        model.preferences.islandNotchMode = savedIslandNotchMode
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
        // that has lyrics; "probe" for the known system hang. Unset,
        // everything but the probe shows at once.
        let scenario = environment["LYRIS_AX_SCENARIO"] ?? "all"
        let parts = Set(scenario.split(separator: "+").map(String.init))
        func wants(_ name: String) -> Bool { parts.contains("all") || parts.contains(name) }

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
        }
        RunLoop.current.add(timer, forMode: .common)
        RunLoop.current.run(until: Date().addingTimeInterval(seconds))
        timer.invalidate()
        say("AX-HOLD done")
    }

    /// Straight to the log: a hung run never flushes what `print` holds.
    nonisolated private static func say(_ text: String) {
        FileHandle.standardOutput.write(Data((text + "\n").utf8))
    }

    private static func menuBarBackdrop(height: CGFloat) -> some View {
        VStack(spacing: 0) {
            Color(white: 0.92).frame(height: height)
            Color(red: 0.55, green: 0.62, blue: 0.72)
        }
    }

    /// A cover with distinct corners, so the backdrop's color mesh shows.
    /// High-DPI `@2x` Retina product showcase compositions rendered completely
    /// off-screen from the real SwiftUI views (`IslandView`, `DesktopLyricsView`,
    /// `CardView`, `MenuBarGlyph`, `SettingsView`) without disturbing the desktop.
    private static func renderShowcase(to folder: URL) {
        let model = AppModel.shared
        let savedTab = UserDefaults.standard.string(forKey: "v2.settings.selectedTab")
        let savedHeart = model.preferences.islandCompactHeart
        let savedBackdrop = model.preferences.islandBackdrop
        let savedNotchMode = model.preferences.islandNotchMode
        let savedAppearance = model.preferences.appearance
        let savedCard = model.preferences.cardAppearance
        let savedSettingsStyle = model.preferences.settingsStyle
        let savedWidth = model.preferences.desktopLyricsWidth
        let savedLocked = model.preferences.desktopLyricsLocked

        let cover = showcaseArtwork()
        let track = Track(
            id: "appleMusic:showcase",
            title: "Morning Light",
            artist: "Aurora & The Echoes",
            album: "Midnight Horizon",
            duration: 218
        )
        let document = LyricsDocument(kind: .synced, lines: [
            LyricLine(id: 0, time: 1, text: "Every line arrives right on time", translation: "每一句都准时出现，恰如星光落入眼底"),
            LyricLine(id: 1, time: 6, text: "And every word I never said is finally singing back to me", translation: "那些未曾说出口的心事，今夜终于化作歌声回响"),
            LyricLine(id: 2, time: 14, text: "Hold on through the amber night", translation: "在琥珀色的夜风里紧紧相拥"),
        ], source: "LRCLIB")

        model.player.showPreview(
            track: track,
            position: 2.8,
            artwork: cover,
            volume: 72,
            isFavorite: true,
            source: .appleMusic
        )
        model.lyrics.showPreview(document, for: track)
        model.previewUpEarlier = [
            UpNextItem(id: "e1", title: "First Light over Harbor", artist: "Aurora & The Echoes", duration: 204, isEarlier: true, isLiked: true),
        ]
        model.previewUpNext = [
            UpNextItem(id: "q1", title: "海风与晚星", artist: "夏夜乐团", duration: 236, isLiked: true),
            UpNextItem(id: "q2", title: "Golden Hour Drive", artist: "The Midnight Wave", duration: 212),
            UpNextItem(id: "q3", title: "Paper Satellites", artist: "Velvet Coast", duration: 249, isLiked: true),
            UpNextItem(id: "q4", title: "夜航船", artist: "林间回声", duration: 228),
        ]
        model.sharedTranslations.showPreview(
            summary: SharedTranslationController.formatSummary(total: 154, imported: 154)
        )

        defer {
            model.previewUpNext = nil
            model.previewUpEarlier = []
            model.preferences.islandCompactHeart = savedHeart
            model.preferences.islandBackdrop = savedBackdrop
            model.preferences.islandNotchMode = savedNotchMode
            model.preferences.appearance = savedAppearance
            model.preferences.cardAppearance = savedCard
            model.preferences.settingsStyle = savedSettingsStyle
            model.preferences.desktopLyricsWidth = savedWidth
            model.preferences.desktopLyricsLocked = savedLocked
            if let savedTab {
                UserDefaults.standard.set(savedTab, forKey: "v2.settings.selectedTab")
            } else {
                UserDefaults.standard.removeObject(forKey: "v2.settings.selectedTab")
            }
        }

        let notched = DisplayDescriptor(
            id: 1, name: "Built-in Retina", frame: CGRect(x: 0, y: 0, width: 1512, height: 982),
            visibleFrame: CGRect(x: 0, y: 0, width: 1512, height: 950), notch: CGSize(width: 180, height: 32),
            isBuiltIn: true, hasMenuBar: true
        )
        let external = DisplayDescriptor(
            id: 2, name: "Studio Display", frame: CGRect(x: 1512, y: 0, width: 1920, height: 1080),
            visibleFrame: CGRect(x: 1512, y: 0, width: 1920, height: 1055), notch: nil,
            isBuiltIn: false, hasMenuBar: false
        )

        // 1) Dynamic Island Showcase: 3 compact heart variants + expanded island with queue
        model.preferences.islandBackdrop = .artwork
        model.preferences.islandNotchMode = .automatic
        model.preferences.islandSize = .standard

        func compactIslandSnapshot(heart: IslandCompactHeartStyle, display: DisplayDescriptor) -> NSImage {
            model.preferences.islandCompactHeart = heart
            let state = IslandState()
            state.display = display
            state.isExpanded = false
            let compactSize = IslandLayout.compactSize(on: display, metrics: .standard, lyricWidth: nil)
            let renderSize = CGSize(width: compactSize.width + 24, height: compactSize.height + 16)
            let view = IslandView(model: model, state: state)
                .frame(width: renderSize.width, height: renderSize.height, alignment: .top)
            return renderRetinaImage(view, size: renderSize)
        }

        let heartBeside = compactIslandSnapshot(heart: .besideBars, display: notched)
        let heartBadge = compactIslandSnapshot(heart: .coverBadge, display: notched)
        let heartDot = compactIslandSnapshot(heart: .titleDot, display: external)

        model.preferences.islandCompactHeart = .besideBars
        model.player.showPreview(track: track, position: 7.4, artwork: cover, volume: 72, isFavorite: true, source: .appleMusic)
        let expandedState = IslandState()
        expandedState.display = notched
        expandedState.isExpanded = true
        expandedState.showsQueue = true
        let expandedSize = IslandLayout.expandedSize(on: notched, metrics: .standard, showsQueue: true)

        let islandSceneSize = CGSize(width: 980, height: 640)
        let islandScene = ZStack(alignment: .top) {
            showcaseStageWallpaper
            VStack(spacing: 18) {
                // Top menu bar + 3 compact heart styles
                HStack(alignment: .top, spacing: 14) {
                    showcaseIslandBadgeCard(title: "收起红心 ① · 音柱旁", subtitle: "刘海屏与外接屏通用 · 可单点收藏", image: heartBeside)
                    showcaseIslandBadgeCard(title: "收起红心 ② · 封面角标", subtitle: "左上小封面右下微角标 · 零额外宽度", image: heartBadge)
                    showcaseIslandBadgeCard(title: "收起红心 ③ · 歌名标点", subtitle: "无刘海屏顶栏「歌名 ♥ 歌手」", image: heartDot)
                }
                .padding(.horizontal, 20)
                .padding(.top, 16)

                // Expanded Dynamic Island with black-top blend, controls & Up Next queue
                VStack(spacing: 0) {
                    HStack {
                        HStack(spacing: 12) {
                            Text("").font(.system(size: 13, weight: .bold))
                            Text("Lyris").font(.system(size: 12.5, weight: .semibold))
                            Text("展开态 · 黑顶无缝溶入专辑色彩 + 播放控制与待播队列")
                                .font(.system(size: 11.5))
                                .foregroundStyle(.white.opacity(0.65))
                        }
                        Spacer()
                        Text("22:08").font(.system(size: 12, weight: .medium).monospacedDigit())
                    }
                    .foregroundStyle(.white.opacity(0.88))
                    .padding(.horizontal, 18)
                    .frame(height: 30)
                    .background(Color.black.opacity(0.72))

                    IslandView(model: model, state: expandedState)
                        .frame(width: expandedSize.width + 24, height: min(expandedSize.height + 24, 446), alignment: .top)
                }
                .background(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .fill(Color.white.opacity(0.04))
                        .overlay(
                            RoundedRectangle(cornerRadius: 18, style: .continuous)
                                .strokeBorder(Color.white.opacity(0.12), lineWidth: 1)
                        )
                )
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                .padding(.horizontal, 24)
                Spacer(minLength: 0)
            }
        }
        .environment(\.colorScheme, .dark)
        snapshotRetina(islandScene, size: islandSceneSize, to: folder.appendingPathComponent("showcase-island.png"))

        // 2) Liquid Glass & Hover Capsule Controls Desktop Lyrics Showcase
        model.preferences.desktopLyricsLocked = false
        var glassLook = LyricsAppearance()
        glassLook.background = .frosted
        glassLook.frost = 0.28
        glassLook.showsArtwork = true
        glassLook.showsTrackInfo = true
        glassLook.fontSize = 27
        model.preferences.appearance = glassLook
        model.preferences.desktopLyricsWidth = 820
        let glassBarHeight = glassLook.desktopHeight
        let glassBarImg = renderRetinaImage(
            DesktopLyricsView(model: model, hover: HoverState())
                .environment(\.switchOverlayStyle, { _ in })
                .frame(width: 820, height: glassBarHeight),
            size: CGSize(width: 820, height: glassBarHeight)
        )

        var hoverLook = LyricsAppearance()
        hoverLook.background = .artwork
        hoverLook.showsArtwork = true
        hoverLook.fontSize = 25
        model.preferences.appearance = hoverLook
        let activeHover = HoverState()
        activeHover.isHovering = true

        let glassSceneSize = CGSize(width: 980, height: 600)
        let glassScene = ZStack {
            // Split backdrop showing crisp legibility over both light docs & vibrant dark wallpaper
            HStack(spacing: 0) {
                showcaseStudioWallpaper
                ZStack(alignment: .topLeading) {
                    LinearGradient(
                        colors: [Color(red: 0.96, green: 0.95, blue: 0.98), Color(red: 0.89, green: 0.91, blue: 0.96)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                    VStack(alignment: .leading, spacing: 11) {
                        HStack(spacing: 6) {
                            Circle().fill(Color(red: 1.0, green: 0.37, blue: 0.34)).frame(width: 10, height: 10)
                            Circle().fill(Color(red: 1.0, green: 0.74, blue: 0.18)).frame(width: 10, height: 10)
                            Circle().fill(Color(red: 0.16, green: 0.78, blue: 0.25)).frame(width: 10, height: 10)
                            Text("浅色网页 / 文档窗口上依然通透清晰")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(Color.black.opacity(0.48))
                                .padding(.leading, 6)
                        }
                        ForEach(0..<16, id: \.self) { idx in
                            RoundedRectangle(cornerRadius: 4)
                                .fill(Color.black.opacity(idx % 4 == 0 ? 0.13 : 0.07))
                                .frame(width: CGFloat(180 + (idx * 73) % 210), height: 8)
                        }
                    }
                    .padding(24)
                }
                .frame(width: 390)
            }

            VStack(spacing: 34) {
                VStack(alignment: .leading, spacing: 8) {
                    showcasePillTag("光学玻璃 / 通透毛玻璃材质 · 自动描边衬底防看不清 · 锁定后鼠标 100% 穿透")
                    Image(nsImage: glassBarImg)
                        .resizable()
                        .frame(width: 820, height: glassBarHeight)
                        .shadow(color: .black.opacity(0.32), radius: 22, y: 10)
                }

                VStack(alignment: .leading, spacing: 8) {
                    showcasePillTag("指针悬停即现胶囊控制栏 · 进度 / 音量 / 红心收藏 / 贴边磁吸 / 一键切形态")
                    DesktopLyricsView(model: model, hover: activeHover)
                        .environment(\.switchOverlayStyle, { _ in })
                        .frame(width: 820, height: hoverLook.desktopHeight)
                        .shadow(color: .black.opacity(0.45), radius: 26, y: 12)
                }
            }
        }
        .environment(\.colorScheme, .dark)
        snapshotRetina(glassScene, size: glassSceneSize, to: folder.appendingPathComponent("showcase-glass.png"))

        // 3) Four-Form Resizable Floating Cards + Top Menu Bar Live Bilingual Lyrics
        model.player.showPreview(track: track, position: 2.8, artwork: cover, volume: 72, isFavorite: true, source: .appleMusic)
        var cardLook = CardAppearance()
        cardLook.background = .artwork
        model.preferences.cardAppearance = cardLook

        let stripHover = HoverState()
        stripHover.cardSize = CGSize(width: 356, height: 76)

        let compactCardHover = HoverState()
        compactCardHover.cardSize = CGSize(width: 356, height: 132)

        let controlsCardHover = HoverState()
        controlsCardHover.cardSize = CGSize(width: 356, height: 198)
        controlsCardHover.isHovering = true

        let tallCoverHover = HoverState()
        tallCoverHover.cardSize = CGSize(width: 348, height: 516)
        tallCoverHover.showsQueue = true

        let cardsSceneSize = CGSize(width: 980, height: 620)
        let cardsScene = ZStack(alignment: .top) {
            showcaseStageWallpaper
            VStack(spacing: 0) {
                // Authentic macOS Menu Bar with Live Bilingual Scrolling Lyrics
                HStack(spacing: 14) {
                    Text("").font(.system(size: 14, weight: .bold))
                    Text("Finder").font(.system(size: 13, weight: .semibold))
                    Text("File   Edit   View   Window").font(.system(size: 13)).foregroundStyle(.white.opacity(0.76))
                    Spacer()
                    HStack(spacing: 7) {
                        Image(nsImage: MenuBarGlyph.image)
                            .renderingMode(.template)
                            .foregroundStyle(BrandBackdrop.coral)
                        Text("Every line arrives right on time  ·  每一句都准时出现")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 3)
                    .background(
                        Capsule()
                            .fill(BrandBackdrop.coral.opacity(0.22))
                            .overlay(Capsule().strokeBorder(BrandBackdrop.coral.opacity(0.65), lineWidth: 1))
                    )
                    Image(systemName: "wifi").font(.system(size: 12.5))
                    Text("周六 22:08").font(.system(size: 12.5, weight: .medium))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 18)
                .frame(height: 32)
                .background(Color.black.opacity(0.76))

                HStack(alignment: .center, spacing: 36) {
                    VStack(alignment: .leading, spacing: 14) {
                        showcasePillTag("拖边无级缩放 · 四种自适应排版 + 顶部菜单栏双语跟随歌词")
                        CardView(model: model, hover: stripHover)
                            .environment(\.switchOverlayStyle, { _ in })
                            .frame(width: 356, height: 76)
                            .shadow(color: .black.opacity(0.38), radius: 16, y: 8)

                        CardView(model: model, hover: compactCardHover)
                            .environment(\.switchOverlayStyle, { _ in })
                            .frame(width: 356, height: 132)
                            .shadow(color: .black.opacity(0.38), radius: 16, y: 8)

                        CardView(model: model, hover: controlsCardHover)
                            .environment(\.switchOverlayStyle, { _ in })
                            .frame(width: 356, height: 198)
                            .shadow(color: .black.opacity(0.44), radius: 20, y: 10)
                    }

                    VStack(alignment: .leading, spacing: 10) {
                        showcasePillTag("拉高或展开即现大封面 · 历史回看 + 待播队列")
                        CardView(model: model, hover: tallCoverHover)
                            .environment(\.switchOverlayStyle, { _ in })
                            .frame(width: 348, height: 516)
                            .shadow(color: .black.opacity(0.48), radius: 24, y: 12)
                    }
                }
                .padding(.horizontal, 36)
                .padding(.vertical, 16)
                Spacer(minLength: 0)
            }
        }
        .environment(\.colorScheme, .dark)
        snapshotRetina(cardsScene, size: cardsSceneSize, to: folder.appendingPathComponent("showcase-cards-menubar.png"))

        // 4) Bilingual AI Translation + 150+ Shared Translation Pack + Signed China-Direct Auto-Update
        model.preferences.settingsStyle = .brand
        UserDefaults.standard.set("translation", forKey: "v2.settings.selectedTab")
        let translationWindowImg = snapshotSettingsWindow(model: model, size: CGSize(width: 580, height: 620), scrollToFraction: 0.48)

        UserDefaults.standard.set("about", forKey: "v2.settings.selectedTab")
        let aboutWindowImg = snapshotSettingsWindow(model: model, size: CGSize(width: 580, height: 620), scrollToFraction: nil)

        // Also render Display Settings & General Settings for visual QA of 13pt SettingsAmberCallout!
        UserDefaults.standard.set("display", forKey: "v2.settings.selectedTab")
        let displayWindowImg = snapshotSettingsWindow(model: model, size: CGSize(width: 580, height: 640), scrollToFraction: 0.72)
        savePNG(displayWindowImg, to: folder.appendingPathComponent("qa-settings-display-heart.png"))

        UserDefaults.standard.set("general", forKey: "v2.settings.selectedTab")
        let generalWindowImg = snapshotSettingsWindow(model: model, size: CGSize(width: 580, height: 640), scrollToFraction: 0.58)
        savePNG(generalWindowImg, to: folder.appendingPathComponent("qa-settings-general-spotify.png"))

        let settingsSceneSize = CGSize(width: 1228, height: 676)
        let settingsScene = ZStack {
            showcaseStageWallpaper
            HStack(spacing: 24) {
                showcaseMacWindowFrame(image: translationWindowImg, size: CGSize(width: 580, height: 620))
                showcaseMacWindowFrame(image: aboutWindowImg, size: CGSize(width: 580, height: 620))
            }
            .padding(22)
        }
        .environment(\.colorScheme, .dark)
        snapshotRetina(settingsScene, size: settingsSceneSize, to: folder.appendingPathComponent("showcase-translation-update.png"))
    }

    private static func snapshotSettingsWindow(
        model: AppModel,
        size: CGSize,
        scrollToFraction: CGFloat?
    ) -> NSImage {
        let root = SettingsView(model: model)
            .frame(width: size.width, height: size.height)
            .environment(\.colorScheme, .dark)
        let hosting = NSHostingView(rootView: root)
        hosting.frame = CGRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: hosting.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = hosting
        window.setFrameOrigin(NSPoint(x: -20000, y: -20000))
        window.orderFront(nil)
        hosting.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.7))
        if let fraction = scrollToFraction, let scrollView = firstScrollView(in: hosting),
           let docView = scrollView.documentView {
            let maxY = max(0, docView.bounds.height - scrollView.contentView.bounds.height)
            let targetY = docView.isFlipped ? maxY * fraction : maxY * (1 - fraction)
            scrollView.contentView.scroll(to: NSPoint(x: 0, y: targetY))
            scrollView.reflectScrolledClipView(scrollView.contentView)
            hosting.layoutSubtreeIfNeeded()
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        }
        defer { window.orderOut(nil) }
        return captureHostingRetina(hosting, size: size)
    }

    private static func firstScrollView(in view: NSView) -> NSScrollView? {
        if let scroll = view as? NSScrollView { return scroll }
        for subview in view.subviews {
            if let found = firstScrollView(in: subview) { return found }
        }
        return nil
    }

    private static func snapshotRetina<V: View>(_ view: V, size: CGSize, to url: URL) {
        let image = renderHostedRetinaImage(view, size: size)
        savePNG(image, to: url)
        print("rendered \(url.lastPathComponent)")
    }

    private static func renderHostedRetinaImage<V: View>(_ view: V, size: CGSize) -> NSImage {
        let hosting = NSHostingView(rootView: view.frame(width: size.width, height: size.height))
        hosting.frame = CGRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: hosting.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = hosting
        window.setFrameOrigin(NSPoint(x: -20000, y: -20000))
        window.orderFront(nil)
        hosting.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.65))
        defer { window.orderOut(nil) }
        return captureHostingRetina(hosting, size: size)
    }

    private static func captureHostingRetina(_ hosting: NSView, size: CGSize) -> NSImage {
        let pixelW = max(1, Int((size.width * 2).rounded()))
        let pixelH = max(1, Int((size.height * 2).rounded()))
        if let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: pixelW,
            pixelsHigh: pixelH,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) {
            rep.size = size
            hosting.cacheDisplay(in: hosting.bounds, to: rep)
            let image = NSImage(size: size)
            image.addRepresentation(rep)
            return image
        }
        return NSImage(size: size)
    }

    private static func renderRetinaImage<V: View>(_ view: V, size: CGSize) -> NSImage {
        let renderer = ImageRenderer(content: view.frame(width: size.width, height: size.height).environment(\.rendersStatically, true))
        renderer.scale = 2
        return renderer.nsImage ?? NSImage(size: size)
    }

    private static func savePNG(_ image: NSImage, to url: URL) {
        guard let tiff = image.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff),
              let png = rep.representation(using: .png, properties: [:]) else { return }
        try? png.write(to: url)
    }

    private static var showcaseStageWallpaper: some View {
        ZStack {
            LinearGradient(
                colors: [
                    Color(red: 0.09, green: 0.07, blue: 0.13),
                    Color(red: 0.05, green: 0.05, blue: 0.09),
                    Color(red: 0.04, green: 0.04, blue: 0.06),
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            RadialGradient(
                colors: [Color(red: 1.0, green: 0.45, blue: 0.28).opacity(0.32), .clear],
                center: .topLeading,
                startRadius: 10,
                endRadius: 540
            )
            RadialGradient(
                colors: [Color(red: 0.65, green: 0.28, blue: 0.85).opacity(0.24), .clear],
                center: .top,
                startRadius: 20,
                endRadius: 500
            )
            RadialGradient(
                colors: [Color(red: 0.12, green: 0.72, blue: 0.68).opacity(0.20), .clear],
                center: .bottomTrailing,
                startRadius: 10,
                endRadius: 520
            )
        }
    }

    private static var showcaseStudioWallpaper: some View {
        ZStack {
            LinearGradient(
                colors: [
                    Color(red: 0.16, green: 0.11, blue: 0.22),
                    Color(red: 0.08, green: 0.10, blue: 0.18),
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            Circle()
                .fill(Color(red: 1.0, green: 0.48, blue: 0.30).opacity(0.45))
                .frame(width: 280, height: 280)
                .blur(radius: 50)
                .offset(x: -110, y: -90)
            Circle()
                .fill(Color(red: 0.15, green: 0.75, blue: 0.70).opacity(0.36))
                .frame(width: 260, height: 260)
                .blur(radius: 55)
                .offset(x: 90, y: 110)
        }
    }

    private static func showcasePillTag(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11.5, weight: .semibold))
            .foregroundStyle(Color(red: 1.0, green: 0.84, blue: 0.74))
            .padding(.horizontal, 11)
            .padding(.vertical, 4)
            .background(
                Capsule()
                    .fill(Color.black.opacity(0.46))
                    .overlay(Capsule().strokeBorder(BrandBackdrop.coral.opacity(0.42), lineWidth: 0.8))
            )
    }

    private static func showcaseIslandBadgeCard(title: String, subtitle: String, image: NSImage) -> some View {
        VStack(spacing: 6) {
            Image(nsImage: image)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(maxHeight: 82)
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.white.opacity(0.95))
            Text(subtitle)
                .font(.system(size: 10.5))
                .foregroundStyle(.white.opacity(0.62))
                .lineLimit(1)
        }
        .padding(.bottom, 10)
        .padding(.horizontal, 8)
        .frame(maxWidth: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color.white.opacity(0.045))
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.11), lineWidth: 0.8)
                )
        )
    }

    private static func showcaseMacWindowFrame(image: NSImage, size: CGSize) -> some View {
        ZStack(alignment: .topLeading) {
            Image(nsImage: image)
                .resizable()
                .interpolation(.high)
                .frame(width: size.width, height: size.height)
            HStack(spacing: 7) {
                Circle().fill(Color(red: 1.0, green: 0.37, blue: 0.34)).frame(width: 11, height: 11)
                Circle().fill(Color(red: 1.0, green: 0.74, blue: 0.18)).frame(width: 11, height: 11)
                Circle().fill(Color(red: 0.16, green: 0.78, blue: 0.25)).frame(width: 11, height: 11)
            }
            .padding(.leading, 14)
            .padding(.top, 11)
        }
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.white.opacity(0.18), lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.52), radius: 26, y: 12)
    }

    private static func showcaseArtwork() -> Artwork {
        let image = NSImage(size: NSSize(width: 240, height: 240), flipped: false) { rect in
            NSGradient(colors: [
                NSColor(calibratedRed: 0.98, green: 0.42, blue: 0.28, alpha: 1),
                NSColor(calibratedRed: 0.62, green: 0.22, blue: 0.76, alpha: 1),
                NSColor(calibratedRed: 0.08, green: 0.12, blue: 0.26, alpha: 1),
            ])?.draw(in: rect, angle: 132)
            NSColor(calibratedRed: 1.0, green: 0.74, blue: 0.36, alpha: 0.82).setFill()
            NSBezierPath(ovalIn: NSRect(x: 116, y: 118, width: 130, height: 130)).fill()
            NSColor(calibratedRed: 0.12, green: 0.78, blue: 0.74, alpha: 0.72).setFill()
            NSBezierPath(ovalIn: NSRect(x: -24, y: -18, width: 128, height: 128)).fill()
            return true
        }
        return Artwork(image: image, tint: NSColor(calibratedRed: 1.0, green: 0.48, blue: 0.32, alpha: 1))
    }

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
