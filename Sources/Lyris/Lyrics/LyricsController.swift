import AppKit
import LyrisKit
import Observation
import UniformTypeIdentifiers

/// Loads lyrics for the playing track and keeps imported lyrics.
@MainActor
@Observable
final class LyricsController {
    enum State: Equatable {
        case idle
        case loading
        case loaded(LyricsDocument)
        case notFound
        case failed(String)
    }

    private(set) var state: State = .idle
    private(set) var track: Track?

    var document: LyricsDocument? {
        if case .loaded(let document) = state { return document }
        return nil
    }

    @ObservationIgnored private let service: LyricsService
    @ObservationIgnored let store: LyricsStore
    @ObservationIgnored private var task: Task<Void, Never>?

    init(directory: URL, userAgent: String) {
        store = LyricsStore(rootDirectory: directory)
        service = LyricsService(
            provider: LRCLIBProvider(userAgent: userAgent),
            store: store
        )
    }

    /// Follows the playing track. Results for a previous track are dropped.
    func trackDidChange(_ newTrack: Track?) {
        guard newTrack?.lyricsKey != track?.lyricsKey || newTrack?.id != track?.id else { return }
        track = newTrack
        load(refresh: false)
    }

    func retry() {
        load(refresh: true)
    }

    private func load(refresh: Bool) {
        task?.cancel()
        guard let track else {
            state = .idle
            return
        }
        state = .loading
        let service = service
        task = Task {
            do {
                let result = try await service.lyrics(for: track, refresh: refresh)
                guard !Task.isCancelled, self.track == track else { return }
                switch result {
                case .found(let document): state = .loaded(document)
                case .notFound: state = .notFound
                }
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, self.track == track else { return }
                state = .failed(Self.message(for: error))
            }
        }
    }

    // MARK: Imported lyrics

    func importLRC() {
        guard let track else { return }
        let panel = NSOpenPanel()
        panel.title = "为「\(track.title)」导入歌词"
        panel.allowedContentTypes = [UTType(filenameExtension: "lrc") ?? .plainText, .plainText]
        panel.allowsMultipleSelection = false
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let text = try Self.readText(at: url)
            let parsed = LRCParser.parse(text, source: LyricsDocument.manualSource)
            guard !parsed.lines.isEmpty else {
                state = .failed("这个文件里没有可用的歌词")
                return
            }
            let key = track.lyricsKey
            let store = store
            Task {
                do {
                    try await store.saveManualLyrics(text, for: key)
                    if self.track?.lyricsKey == key { load(refresh: false) }
                } catch {
                    state = .failed("保存失败：\(error.localizedDescription)")
                }
            }
        } catch {
            state = .failed("读取失败：\(error.localizedDescription)")
        }
    }

    func exportLRC() {
        guard let track, let document else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "\(track.artist) - \(track.title).lrc"
            .replacingOccurrences(of: "/", with: "／")
        panel.allowedContentTypes = [UTType(filenameExtension: "lrc") ?? .plainText]
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        try? LRCParser.serialize(document).write(to: url, atomically: true, encoding: .utf8)
    }

    func removeImportedLyrics() {
        guard let track else { return }
        let key = track.lyricsKey
        let store = store
        Task {
            await store.removeManualLyrics(for: key)
            if self.track?.lyricsKey == key { load(refresh: false) }
        }
    }

    var isShowingImportedLyrics: Bool {
        document?.source == LyricsDocument.manualSource
    }

    // MARK: Helpers

    private static func readText(at url: URL) throws -> String {
        let data = try Data(contentsOf: url)
        if let text = String(data: data, encoding: .utf8) { return text }
        // Many Chinese LRC files are GB18030.
        let gb18030 = String.Encoding(
            rawValue: CFStringConvertEncodingToNSStringEncoding(
                CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)
            )
        )
        if let text = String(data: data, encoding: gb18030) { return text }
        if let text = String(data: data, encoding: .utf16) { return text }
        throw CocoaError(.fileReadInapplicableStringEncoding)
    }

    private static func message(for error: Error) -> String {
        if let providerError = error as? LyricsProviderError {
            switch providerError {
            case .server(let status) where status == 429:
                return "歌词服务太忙，稍后再试"
            case .server(let status):
                return "歌词服务暂时不可用（\(status)）"
            case .invalidResponse:
                return "歌词服务返回了无法识别的内容"
            }
        }
        if (error as? URLError)?.code == .notConnectedToInternet {
            return "没有网络连接"
        }
        return error.localizedDescription
    }
}
