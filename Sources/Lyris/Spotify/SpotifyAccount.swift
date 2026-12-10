import AppKit
import CryptoKit
import LyrisKit
import Observation
import Security

/// Optional Spotify sign-in: Liked Songs, playlists, and (Premium) the
/// Spotify Connect controls: one-song repeat, devices, the queue.
///
/// The user brings their own Client ID (a Development Mode app in the
/// Spotify Developer Dashboard). The refresh token lives in the keychain;
/// Spotify ends it six months after sign-in, then the user signs in again.
/// Playback keeps coming from the local Spotify app either way.
@MainActor
@Observable
final class SpotifyAccount {
    enum State: Equatable {
        case signedOut
        case signingIn
        case signedIn
        /// Spotify ended the sign-in (six months passed or access removed).
        case expired
        case failed(String)
    }

    private(set) var state: State
    /// `nil` while unknown or not applicable.
    private(set) var isCurrentTrackSaved: Bool?
    private(set) var isUpdatingSaved = false
    /// Last problem with the library, shown as a tooltip.
    private(set) var libraryMessage: String?
    private(set) var currentURI: String?

    var isSignedIn: Bool { state == .signedIn }
    /// Why the last sign-in attempt did not finish, while the earlier
    /// sign-in stays in place.
    private(set) var signInMessage: String?

    enum PlaylistState: Equatable {
        case idle
        case loading
        case ready
        /// Signed in before round 6, without playlist permission.
        case needsSignIn
        case failed(String)
    }

    /// Playlists the user owns or collaborates on.
    private(set) var playlists: [SpotifyPlaylist] = []
    private(set) var playlistState: PlaylistState = .idle
    /// "已加入「…」" or why adding failed.
    private(set) var playlistMessage: String?
    /// Briefly true after a song was added, for a checkmark on the button.
    private(set) var justAddedToPlaylist = false
    /// Playlists each song was added to while Lyris ran.
    private(set) var addedPlaylists: [String: Set<String>] = [:]

    var canSaveCurrentTrack: Bool {
        isSignedIn && currentURI.map(SpotifyLibrary.canSave) == true
    }

    enum PlaybackAccess: Equatable {
        case unknown
        case granted
        /// Signed in before round 7, without the playback permission.
        case needsSignIn
    }

    /// Every playlist in the library, followed ones too, for playing.
    private(set) var allPlaylists: [SpotifyPlaylist] = []
    private(set) var userID: String?
    private(set) var playbackAccess: PlaybackAccess = .unknown
    /// From `GET /me/player`: one-song repeat, the device, the context.
    private(set) var playback: SpotifyPlaybackState?
    private(set) var devices: [SpotifyDevice] = []
    private(set) var queue: [SpotifyQueueItem] = []
    /// Which songs in the queue list are in Liked Songs, by URI. A song is
    /// missing until Spotify has answered for it.
    private(set) var likedByURI: [String: Bool] = [:]
    /// The earlier songs the list also shows, so their hearts are read
    /// with the queue's.
    @ObservationIgnored var earlierURIs: [String] = []
    /// Why the last playback command failed, or what it did.
    private(set) var playerMessage: String?

    var canControlPlayback: Bool { isSignedIn && playbackAccess != .needsSignIn }

    @ObservationIgnored private let preferences: Preferences
    @ObservationIgnored private let client = URLSessionHTTPClient()
    @ObservationIgnored private let library = SpotifyLibrary()
    @ObservationIgnored private let playlistAPI = SpotifyPlaylists()
    @ObservationIgnored private let playerAPI = SpotifyPlayer()
    @ObservationIgnored private var extrasLoadedAt: Date?
    @ObservationIgnored private var extrasTask: Task<Void, Never>?
    @ObservationIgnored private var likedCheckedAt: Date?
    @ObservationIgnored private var likedTask: Task<Void, Never>?
    @ObservationIgnored private var playlistsLoadedAt: Date?
    @ObservationIgnored private var playlistTask: Task<Void, Never>?
    @ObservationIgnored private var tokens: SpotifyTokens? {
        didSet {
            // The token says which permissions were granted, so Settings
            // can ask for a new sign-in before any menu is opened.
            guard let scope = tokens?.scope, !scope.isEmpty else { return }
            playbackAccess = SpotifyAuth.grantsPlayback(scope: scope) ? .granted : .needsSignIn
        }
    }
    @ObservationIgnored private var refreshTask: Task<SpotifyTokens, Error>?
    @ObservationIgnored private var signInTask: Task<Void, Never>?
    @ObservationIgnored private var checkTask: Task<Void, Never>?
    @ObservationIgnored private var server: LoopbackServer?

    init(preferences: Preferences) {
        self.preferences = preferences
        state = KeychainStore.read(.spotify) == nil ? .signedOut : .signedIn
    }

    private var clientID: String {
        preferences.spotifyClientID.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: Sign-in

    func signIn() {
        let clientID = self.clientID
        guard !clientID.isEmpty else {
            state = .failed(tr("先填 Client ID", "Enter a Client ID first"))
            return
        }
        cancelSignIn()
        // Signing in again (for a new permission) keeps the old sign-in
        // when this attempt does not finish.
        let hadSignIn = state == .signedIn || state == .expired || KeychainStore.read(.spotify)?.isEmpty == false
        let previousState = state
        signInMessage = nil
        state = .signingIn
        let verifier = Self.randomToken(bytes: 64)
        let challenge = SpotifyAuth.base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
        let expectedState = Self.randomToken(bytes: 16)
        let server = LoopbackServer(port: SpotifyAuth.callbackPort)
        self.server = server
        let client = self.client

        /// The old sign-in stays usable after a failed attempt; the reason
        /// shows under it.
        func fail(_ reason: String) {
            if hadSignIn, KeychainStore.read(.spotify)?.isEmpty == false {
                state = previousState == .expired ? .expired : .signedIn
                signInMessage = tr("这次重新登录没完成：\(reason)", "Signing in again did not finish: \(reason)")
            } else {
                state = .failed(reason)
            }
        }

        signInTask = Task {
            defer { server.stop() }
            do {
                try await server.start()
                NSWorkspace.shared.open(SpotifyAuth.authorizationURL(
                    clientID: clientID,
                    codeChallenge: challenge,
                    state: expectedState
                ))
                let callback = try await server.waitForCallback(timeout: 300)
                switch callback {
                case .success(let code, let returnedState) where returnedState == expectedState:
                    let response = try await client.send(SpotifyAuth.tokenRequest(
                        code: code,
                        codeVerifier: verifier,
                        clientID: clientID
                    ))
                    let tokens = try SpotifyAuth.parseTokens(response.data)
                    guard KeychainStore.save(tokens.refreshToken, for: .spotify) else {
                        fail(tr("登录成功，但没能存进钥匙串", "Signed in, but could not save to the Keychain"))
                        return
                    }
                    self.tokens = tokens
                    state = .signedIn
                    signInMessage = nil
                    NSApp.activate(ignoringOtherApps: true)
                    refreshSavedState()
                    playlistsLoadedAt = nil
                    extrasLoadedAt = nil
                    loadPlaylists()
                case .failure(let error, _):
                    fail(error == "access_denied" ? tr("你在 Spotify 页面上点了取消", "You clicked Cancel on the Spotify page") : tr("Spotify 返回：\(error)", "Spotify returned: \(error)"))
                default:
                    fail(tr("登录回传对不上（可能是上一次登录的页面），请再试一次", "The sign-in callback does not match (it may be a page from an earlier attempt). Please try again"))
                }
            } catch is CancellationError {
                if state == .signingIn { state = hadSignIn ? (previousState == .expired ? .expired : .signedIn) : .signedOut }
            } catch LoopbackServer.Failure.portUnavailable(let reason) {
                fail(tr("本机端口 \(SpotifyAuth.callbackPort) 打不开（\(reason)），关掉占用它的程序后再试", "Could not open local port \(SpotifyAuth.callbackPort) (\(reason)). Quit the program using it and try again"))
            } catch LoopbackServer.Failure.timedOut(let diagnosis) {
                fail(tr("5 分钟内没收到登录回传：\(diagnosis)。下次可以把浏览器地址栏里的地址粘贴进来完成登录", "No sign-in callback within 5 minutes: \(diagnosis). Next time you can paste the address from the browser’s address bar to finish signing in"))
            } catch {
                fail(Self.message(for: error))
            }
        }
    }

    /// Finishes a sign-in with the address the browser ended on, when it
    /// could not reach Lyris by itself. False when the text is not that
    /// address.
    @discardableResult
    func completeSignIn(pastedAddress: String) -> Bool {
        let callback = SpotifyAuth.parseCallback(address: pastedAddress)
        guard state == .signingIn, let server, callback != .other else { return false }
        server.deliver(callback)
        return true
    }

    func cancelSignIn() {
        signInTask?.cancel()
        signInTask = nil
        server?.stop()
        server = nil
        if state == .signingIn {
            state = KeychainStore.read(.spotify)?.isEmpty == false ? .signedIn : .signedOut
        }
    }

    func signOut() {
        cancelSignIn()
        signInMessage = nil
        KeychainStore.save("", for: .spotify)
        tokens = nil
        refreshTask = nil
        isCurrentTrackSaved = nil
        libraryMessage = nil
        playlistTask?.cancel()
        playlists = []
        allPlaylists = []
        userID = nil
        playlistState = .idle
        playlistMessage = nil
        playlistsLoadedAt = nil
        extrasTask?.cancel()
        extrasLoadedAt = nil
        playbackAccess = .unknown
        playback = nil
        devices = []
        queue = []
        likedTask?.cancel()
        likedCheckedAt = nil
        likedByURI = [:]
        playerMessage = nil
        state = .signedOut
    }

    // MARK: Library

    func trackDidChange(_ track: Track?) {
        guard track?.id != currentURI else { return }
        currentURI = track?.id
        isCurrentTrackSaved = nil
        libraryMessage = nil
        // The queue and context move with the song; read again when shown.
        extrasLoadedAt = nil
        refreshSavedState()
    }

    func refreshSavedState() {
        checkTask?.cancel()
        guard isSignedIn, let uri = currentURI, SpotifyLibrary.canSave(uri: uri) else { return }
        checkTask = Task {
            do {
                let saved = try await withAccessToken { token in
                    try await self.library.isSaved(uri: uri, accessToken: token)
                }
                guard !Task.isCancelled, currentURI == uri else { return }
                isCurrentTrackSaved = saved
                likedByURI[uri] = saved
            } catch {
                guard !Task.isCancelled, currentURI == uri else { return }
                libraryMessage = Self.message(for: error)
            }
        }
    }

    func toggleCurrentTrackSaved() {
        guard let uri = currentURI, let saved = isCurrentTrackSaved, !isUpdatingSaved else { return }
        let target = !saved
        isUpdatingSaved = true
        isCurrentTrackSaved = target
        Task {
            defer { isUpdatingSaved = false }
            do {
                try await withAccessToken { token in
                    try await self.library.setSaved(target, uri: uri, accessToken: token)
                }
                likedByURI[uri] = target
                libraryMessage = nil
            } catch {
                if currentURI == uri { isCurrentTrackSaved = saved }
                libraryMessage = Self.message(for: error)
            }
        }
    }

    // MARK: Playlists

    /// Reads the playlists when the button first shows, then at most every
    /// ten minutes; "刷新歌单列表" reads them at once.
    func loadPlaylistsIfStale() {
        guard isSignedIn, playlistTask == nil else { return }
        if let playlistsLoadedAt, Date().timeIntervalSince(playlistsLoadedAt) < 600 { return }
        loadPlaylists()
    }

    func loadPlaylists() {
        guard isSignedIn else { return }
        playlistTask?.cancel()
        if playlists.isEmpty || playlistState == .needsSignIn { playlistState = .loading }
        playlistTask = Task {
            defer { playlistTask = nil }
            do {
                _ = try await accessToken(forceRefresh: false)
                if let scope = tokens?.scope, !scope.isEmpty, !SpotifyAuth.grantsPlaylists(scope: scope) {
                    playlistState = .needsSignIn
                    return
                }
                let library = try await withAccessToken { token in
                    try await self.playlistAPI.allPlaylists(accessToken: token)
                }
                guard !Task.isCancelled else { return }
                userID = library.userID
                allPlaylists = library.playlists
                playlists = SpotifyPlaylists.editable(library.playlists, userID: library.userID)
                playlistsLoadedAt = Date()
                playlistState = .ready
            } catch is CancellationError {
            } catch SpotifyError.forbidden(let reason) where reason.localizedCaseInsensitiveContains("scope") {
                playlistState = .needsSignIn
            } catch {
                guard !Task.isCancelled else { return }
                playlistState = .failed(Self.message(for: error))
            }
        }
    }

    func isCurrentTrack(in playlist: SpotifyPlaylist) -> Bool {
        currentURI.map { addedPlaylists[$0]?.contains(playlist.id) == true } ?? false
    }

    /// Appends the playing song to `playlist`.
    func addCurrentTrack(to playlist: SpotifyPlaylist) {
        guard let uri = currentURI, SpotifyLibrary.canSave(uri: uri) else { return }
        Task {
            do {
                try await withAccessToken { token in
                    try await self.playlistAPI.add(uri: uri, to: playlist.id, accessToken: token)
                }
                addedPlaylists[uri, default: []].insert(playlist.id)
                playlistMessage = tr("已加入「\(playlist.name)」", "Added to “\(playlist.name)”")
                justAddedToPlaylist = true
                try? await Task.sleep(nanoseconds: 2_500_000_000)
                justAddedToPlaylist = false
            } catch SpotifyError.forbidden(let reason) where reason.localizedCaseInsensitiveContains("scope") {
                playlistState = .needsSignIn
                playlistMessage = tr("要重新登录 Spotify 一次，才能加到歌单", "Sign in to Spotify again to add songs to playlists")
            } catch {
                playlistMessage = tr("没能加入「\(playlist.name)」：\(Self.message(for: error))", "Could not add to “\(playlist.name)”: \(Self.message(for: error))")
            }
        }
    }

    // MARK: Playback (Spotify Connect, Premium)

    /// Reads the session, devices and queue when a menu that shows them
    /// appears, at most every 15 seconds unless `force`.
    func refreshPlaybackExtras(force: Bool = false) {
        guard isSignedIn, extrasTask == nil || force else { return }
        if !force, let extrasLoadedAt, Date().timeIntervalSince(extrasLoadedAt) < 15 { return }
        extrasTask?.cancel()
        extrasTask = Task {
            defer { extrasTask = nil }
            do {
                _ = try await accessToken(forceRefresh: false)
                if let scope = tokens?.scope, !scope.isEmpty, !SpotifyAuth.grantsPlayback(scope: scope) {
                    playbackAccess = .needsSignIn
                    return
                }
                let session = try await withAccessToken { token in
                    try await self.playerAPI.playbackState(accessToken: token)
                }
                let list = try await withAccessToken { token in
                    try await self.playerAPI.devices(accessToken: token)
                }
                // Nothing playing anywhere: there is no queue to read.
                var upNext: [SpotifyQueueItem] = []
                if session != nil {
                    upNext = try await withAccessToken { token in
                        try await self.playerAPI.queue(accessToken: token)
                    }
                }
                guard !Task.isCancelled else { return }
                playbackAccess = .granted
                playback = session
                devices = list
                queue = upNext
                extrasLoadedAt = Date()
                refreshLikedMarks(for: upNext.map(\.uri) + earlierURIs)
                if allPlaylists.isEmpty { loadPlaylistsIfStale() }
            } catch is CancellationError {
            } catch SpotifyError.forbidden(let reason) where reason.localizedCaseInsensitiveContains("scope") {
                playbackAccess = .needsSignIn
            } catch {
                guard !Task.isCancelled else { return }
                playerMessage = Self.playerMessage(for: error)
            }
        }
    }

    /// Asks which of the listed songs are in Liked Songs: the ones not
    /// asked about yet, and all of them again every two minutes in case
    /// they were liked somewhere else. A failure only leaves hearts out.
    private func refreshLikedMarks(for uris: [String]) {
        let wanted = uris.filter(SpotifyLibrary.canSave(uri:))
        let isStale = likedCheckedAt.map { Date().timeIntervalSince($0) > 120 } ?? true
        let asking = isStale ? wanted : wanted.filter { likedByURI[$0] == nil }
        guard !asking.isEmpty else { return }
        likedTask?.cancel()
        likedTask = Task {
            do {
                let states = try await withAccessToken { token in
                    try await self.library.savedStates(uris: asking, accessToken: token)
                }
                guard !Task.isCancelled else { return }
                if isStale {
                    likedByURI = states
                    likedCheckedAt = Date()
                    if let uri = currentURI, let saved = isCurrentTrackSaved { likedByURI[uri] = saved }
                } else {
                    likedByURI.merge(states) { _, new in new }
                }
            } catch {
                // The list still works without hearts.
            }
        }
    }

    /// One-song repeat exists only here; the list repeat too, so both
    /// agree with what Spotify shows.
    func setRepeat(_ mode: RepeatMode) async -> Bool {
        await runPlayerCommand { token in
            try await self.playerAPI.setRepeat(mode, accessToken: token)
            // Kept even before the menu ever read the session, so the
            // button shows one-song repeat at once.
            if self.playback == nil {
                self.playback = SpotifyPlaybackState(repeatMode: mode, isShuffling: false)
            } else {
                self.playback?.repeatMode = mode
            }
        }
    }

    func transfer(to device: SpotifyDevice) {
        Task {
            let done = await runPlayerCommand { token in
                try await self.playerAPI.transfer(to: device.id, accessToken: token)
            }
            if done { playerMessage = tr("已换到「\(device.name)」播放", "Now playing on “\(device.name)”") }
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            refreshPlaybackExtras(force: true)
        }
    }

    func play(_ playlist: SpotifyPlaylist) {
        play(contextURI: "spotify:playlist:\(playlist.id)", name: playlist.name)
    }

    func playLikedSongs() {
        guard let userID else { return }
        play(contextURI: SpotifyPlayer.likedSongsURI(userID: userID), name: tr("喜欢的歌曲", "Liked Songs"))
    }

    /// Plays a queued track over the Web API so Spotify switches silently in
    /// the background without popping its desktop window to the front.
    /// `following` is what should play after it if Spotify cannot jump
    /// inside the playlist.
    func playTrack(_ trackURI: String, following: [String] = []) async -> Bool {
        let contextURI = playback?.contextURI
        return await runPlayerCommand { token in
            try await self.playerAPI.playTrack(trackURI, inContext: contextURI, following: following, accessToken: token)
        }
    }

    private func play(contextURI: String, name: String) {
        Task {
            let done = await runPlayerCommand { token in
                try await self.playerAPI.play(contextURI: contextURI, accessToken: token)
            }
            if done { playerMessage = tr("正在播放「\(name)」", "Playing “\(name)”") }
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            refreshPlaybackExtras(force: true)
        }
    }

    private func runPlayerCommand(_ body: (String) async throws -> Void) async -> Bool {
        do {
            try await withAccessToken(body)
            playerMessage = nil
            return true
        } catch SpotifyError.forbidden(let reason) where reason.localizedCaseInsensitiveContains("scope") {
            playbackAccess = .needsSignIn
            playerMessage = tr("要重新登录 Spotify 一次，才能用播放控制", "Sign in to Spotify again to use playback controls")
        } catch {
            playerMessage = Self.playerMessage(for: error)
        }
        return false
    }

    static func playerMessage(for error: Error) -> String {
        switch error {
        case SpotifyError.forbidden(let reason) where reason.localizedCaseInsensitiveContains("premium"):
            return tr("这个功能要 Spotify Premium", "This needs Spotify Premium")
        case SpotifyError.server(let status, _) where status == 404:
            return tr("没有找到正在用的播放设备：先在 Spotify 里放一首歌再试", "No active playback device found: play a song in Spotify first, then try again")
        default:
            return message(for: error)
        }
    }

    // MARK: Tokens

    /// Runs `body` with a fresh access token, refreshing once more if
    /// Spotify rejects the token.
    private func withAccessToken<T>(_ body: (String) async throws -> T) async throws -> T {
        let token = try await accessToken(forceRefresh: false)
        do {
            return try await body(token)
        } catch SpotifyError.unauthorized {
            let retry = try await accessToken(forceRefresh: true)
            return try await body(retry)
        }
    }

    private func accessToken(forceRefresh: Bool) async throws -> String {
        if !forceRefresh, let tokens, tokens.isFresh() { return tokens.accessToken }
        // One refresh at a time: Spotify may rotate the refresh token, and a
        // second request with the old one would be rejected.
        if let refreshTask { return try await refreshTask.value.accessToken }
        guard let refreshToken = tokens?.refreshToken ?? KeychainStore.read(.spotify) else {
            throw SpotifyError.notSignedIn
        }
        let clientID = self.clientID
        let client = self.client
        let task = Task<SpotifyTokens, Error> {
            let response = try await client.send(SpotifyAuth.refreshRequest(refreshToken: refreshToken, clientID: clientID))
            return try SpotifyAuth.parseTokens(response.data, previousRefreshToken: refreshToken)
        }
        refreshTask = task
        defer { refreshTask = nil }
        do {
            let fresh = try await task.value
            tokens = fresh
            if fresh.refreshToken != refreshToken {
                KeychainStore.save(fresh.refreshToken, for: .spotify)
            }
            return fresh.accessToken
        } catch SpotifyError.signInExpired {
            tokens = nil
            state = .expired
            throw SpotifyError.signInExpired
        }
    }

    // MARK: Helpers

    private static func randomToken(bytes count: Int) -> String {
        var bytes = [UInt8](repeating: 0, count: count)
        if SecRandomCopyBytes(kSecRandomDefault, count, &bytes) != errSecSuccess {
            bytes = (0..<count).map { _ in UInt8.random(in: .min ... .max) }
        }
        return SpotifyAuth.base64URL(Data(bytes))
    }

    static func message(for error: Error) -> String {
        if let spotifyError = error as? SpotifyError {
            switch spotifyError {
            case .notSignedIn: return tr("还没有登录 Spotify", "Not signed in to Spotify")
            case .signInExpired: return tr("Spotify 登录已过期，请在设置里重新登录", "The Spotify sign-in has expired. Sign in again in Settings")
            case .denied(let reason): return tr("Spotify 拒绝了登录：\(reason)", "Spotify refused the sign-in: \(reason)")
            case .unauthorized: return tr("Spotify 登录失效了，请重新登录", "The Spotify sign-in is no longer valid. Please sign in again")
            case .forbidden(let reason):
                return tr("Spotify 拒绝了请求（\(reason)）。开发模式的应用要求创建者有 Premium，登录的账号也要在应用的用户名单里。", "Spotify refused the request (\(reason)). An app in development mode needs a creator with Premium, and the account signing in must be on the app’s user list.")
            case .rateLimited: return tr("请求太频繁，稍后再试", "Too many requests. Try again later")
            case .server(let status, _): return tr("Spotify 暂时出错（\(status)）", "Spotify has a temporary problem (\(status))")
            case .invalidResponse: return tr("Spotify 返回了看不懂的内容", "Spotify returned something unreadable")
            }
        }
        if (error as? URLError)?.code == .notConnectedToInternet {
            return tr("没有网络连接", "No network connection")
        }
        return error.localizedDescription
    }
}
