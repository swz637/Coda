#if os(iOS)
import Combine
import Foundation
import UIKit
import WidgetKit

/// Public entry points used by the App Intents compiled into the Coda iOS app target.
/// Lives inside CodaCore so it can reach internal `PlayerService` and `AccountStore`.
@MainActor
public enum CodaWidgetPlaybackBridge {
    public static func togglePlayPause() {
        NowPlayingWidgetBridge.shared.performTogglePlayPause()
    }

    public static func nextTrack() {
        NowPlayingWidgetBridge.shared.performNextTrack()
    }

    public static func toggleLike() async {
        await NowPlayingWidgetBridge.shared.performToggleLike()
    }

    public static func refreshWidgetNow() {
        NowPlayingWidgetBridge.shared.refresh(forceReload: true)
    }
}

/// Mirrors Coda's current playback state into the App Group container so the
/// Now Playing home-screen widget can render it without running the player engine.
@MainActor
final class NowPlayingWidgetBridge {
    static let shared = NowPlayingWidgetBridge()

    static let widgetKind = "CodaNowPlayingWidget"
    static let defaultAppGroup = "group.wow.caicai.coda"

    private weak var player: PlayerService?
    private var cancellables: Set<AnyCancellable> = []
    private var lifecycleObservers: [NSObjectProtocol] = []
    private var didAttachLifecycle = false

    private var lastSnapshotSignature = ""
    private var lastWrittenSignature = ""
    private var lastReloadDate = Date.distantPast
    private var lastProgressWrite = Date.distantPast
    private var artworkTrackID: Int?
    private var artworkTask: Task<Void, Never>?

    private struct Snapshot: Codable {
        var trackID: Int
        var title: String
        var artist: String
        var album: String
        var isPlaying: Bool
        var isLiked: Bool
        var duration: Double
        var elapsed: Double
        var capturedAt: TimeInterval
        var artworkURL: String?
        var coverTrackID: Int
        var coverVersion: Double
    }

    private init() {}

    func attach(to player: PlayerService) {
        self.player = player
        guard !didAttachLifecycle else { return }
        didAttachLifecycle = true

        // Keep widget heart state in sync when likes change anywhere in the app.
        AccountStore.shared.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                Task { @MainActor [weak self] in
                    try? await Task.sleep(nanoseconds: 80_000_000)
                    self?.refresh()
                }
            }
            .store(in: &cancellables)

        // Play/pause changes must reach the widget immediately; otherwise the
        // widget's local timer-driven progress bar keeps running after pause.
        player.$isPlaying
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.refresh(forceReload: true)
                }
            }
            .store(in: &cancellables)

        // Flush a fresh snapshot right before the user returns to the Home Screen.
        let center = NotificationCenter.default
        let bgObserver = center.addObserver(
            forName: UIApplication.didEnterBackgroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refresh(forceReload: true)
            }
        }
        lifecycleObservers.append(bgObserver)

        #if DEBUG
        setupDebugDarwinObservers()
        #endif
    }

    #if DEBUG
    private func setupDebugDarwinObservers() {
        let center = CFNotificationCenterGetDarwinNotifyCenter()
        let mappings: [(String, String)] = [
            ("wow.coda.debug.play", "play"),
            ("wow.coda.debug.toggle", "toggle"),
            ("wow.coda.debug.next", "next"),
            ("wow.coda.debug.like", "like")
        ]
        for (name, _) in mappings {
            CFNotificationCenterAddObserver(
                center,
                nil,
                { _, _, name, _, _ in
                    let raw: String = name.map { $0.rawValue as String } ?? ""
                    guard !raw.isEmpty else { return }
                    NSLog("[CodaWidget] Darwin callback fired: \(raw)")
                    Task { @MainActor in
                        NSLog("[CodaWidget] Darwin action on MainActor: \(raw) queueCount=\(NowPlayingWidgetBridge.shared.player?.queue.count ?? -1)")
                        switch raw {
                        case "wow.coda.debug.play":
                            if let player = NowPlayingWidgetBridge.shared.player, !player.queue.isEmpty {
                                let idx = max(0, min(player.currentIndex, player.queue.count - 1))
                                player.playTrack(player.queue[idx])
                            }
                        case "wow.coda.debug.toggle":
                            CodaWidgetPlaybackBridge.togglePlayPause()
                        case "wow.coda.debug.next":
                            CodaWidgetPlaybackBridge.nextTrack()
                        case "wow.coda.debug.like":
                            await CodaWidgetPlaybackBridge.toggleLike()
                        default:
                            break
                        }
                    }
                } as CFNotificationCallback,
                name as CFString,
                nil,
                CFNotificationSuspensionBehavior.deliverImmediately
            )
        }
        NSLog("[CodaWidget] DEBUG Darwin observers registered")
    }
    #endif

    func refresh(
        player overridePlayer: PlayerService? = nil,
        forceReload: Bool = false,
        elapsedOverride: TimeInterval? = nil,
        isPlayingOverride: Bool? = nil
    ) {
        let activePlayer = overridePlayer ?? player
        guard let track = activePlayer?.currentTrack, track.id != 0 else {
            clear(forceReload: forceReload)
            return
        }
        let container = Self.sharedContainerURL()

        let duration = activePlayer?.duration ?? 0
        let elapsed = max(0, elapsedOverride ?? activePlayer?.progress ?? 0)
        let isPlaying = isPlayingOverride ?? activePlayer?.isPlaying ?? false
        let isLiked = AccountStore.shared.isLiked(track.id)
        let rawPic = track.album.picUrl ?? ""
        let coverURL: URL? = rawPic.isEmpty ? nil : (track.album.picUrl?.resizedImageURL(512) ?? URL(string: rawPic))
        let artworkURL = coverURL?.absoluteString

        let coverChangedTrack = artworkTrackID != track.id
        let coverVersion = coverChangedTrack ? 0 : lastCoverVersionForSameTrack()
        let hasCoverFile = hasStoredCover(in: container) && lastCoverTrackIDInJSON() == track.id

        let snapshot = Snapshot(
            trackID: track.id,
            title: track.name,
            artist: track.artistNames,
            album: track.album.name,
            isPlaying: isPlaying,
            isLiked: isLiked,
            duration: max(0, duration),
            elapsed: min(max(0, elapsed), max(0, duration)),
            capturedAt: Date().timeIntervalSince1970,
            artworkURL: artworkURL,
            coverTrackID: hasCoverFile ? track.id : 0,
            coverVersion: hasCoverFile ? max(coverVersion, 1) : 0
        )
        writeSnapshot(snapshot, in: container)

        let signature = "\(snapshot.trackID)|\(isPlaying)|\(isLiked)|\(snapshot.coverTrackID)"
        if forceReload || signature != lastSnapshotSignature {
            lastSnapshotSignature = signature
            scheduleReload(force: forceReload)
        }

        if coverChangedTrack || !hasCoverFile {
            loadArtwork(for: track.id, url: coverURL, into: container)
        }
    }

    func updateProgress(elapsed: TimeInterval, rate: Double) {
        let now = Date()
        guard now.timeIntervalSince(lastProgressWrite) >= 8 else { return }
        lastProgressWrite = now
        refresh(elapsedOverride: elapsed, isPlayingOverride: rate > 0)
    }

    func clear(forceReload: Bool = false) {
        let container = Self.sharedContainerURL()
        let snapshot = Snapshot(
            trackID: 0, title: "", artist: "", album: "",
            isPlaying: false, isLiked: false, duration: 0, elapsed: 0,
            capturedAt: Date().timeIntervalSince1970, artworkURL: nil,
            coverTrackID: 0, coverVersion: 0
        )
        writeSnapshot(snapshot, in: container)
        lastSnapshotSignature = ""
        if forceReload || lastReloadDate != .distantPast {
            scheduleReload(force: forceReload)
        }
    }

    // MARK: - Actions from widget buttons (running in the main app process)

    func performTogglePlayPause() {
        NSLog("[CodaWidget] intent: togglePlayPause in main app")
        guard let player, player.hasCurrentTrack else { return }
        player.togglePlayPause()
        refresh(player: player, forceReload: true)
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 450_000_000)
            guard !Task.isCancelled else { return }
            self?.refresh(forceReload: true)
        }
    }

    func performNextTrack() {
        NSLog("[CodaWidget] intent: nextTrack in main app")
        guard let player else { return }
        player.next()
        refresh(player: player, forceReload: true)
        Task { @MainActor [weak self] in
            for delay in [350_000_000, 1_200_000_000, 2_500_000_000] as [UInt64] {
                try? await Task.sleep(nanoseconds: delay)
                guard !Task.isCancelled else { return }
                self?.refresh(forceReload: true)
            }
        }
    }

    func performToggleLike() async {
        NSLog("[CodaWidget] intent: toggleLike in main app")
        guard let track = player?.currentTrack else { return }
        await AccountStore.shared.toggleLike(trackID: track.id)
        refresh(forceReload: true)
    }

    // MARK: - Snapshot & cover persistence

    private func hasStoredCover(in container: URL?) -> Bool {
        if let container {
            return FileManager.default.fileExists(
                atPath: container.appendingPathComponent("cover.jpg").path
            )
        }
        return CodaWidgetKeychain.read(account: "cover") != nil
    }

    private func lastCoverVersionForSameTrack() -> Double {
        guard let snap = readSnapshot(in: Self.sharedContainerURL()),
              snap.trackID == player?.currentTrack?.id else { return 0 }
        return snap.coverVersion
    }

    private func lastCoverTrackIDInJSON() -> Int {
        readSnapshot(in: Self.sharedContainerURL())?.coverTrackID ?? 0
    }

    private func writeSnapshot(_ snapshot: Snapshot, in container: URL?) {
        guard let data = try? JSONEncoder().encode(snapshot) else { return }
        if let container {
            try? data.write(to: container.appendingPathComponent("nowplaying.json"), options: .atomic)
        } else {
            let status = CodaWidgetKeychain.write(data, account: "snapshot")
            #if DEBUG
            NSLog("[CodaWidget] keychain write status=\(status)")
            #endif
        }
        #if DEBUG
        NSLog("[CodaWidget] snapshot saved track=\(snapshot.trackID) playing=\(snapshot.isPlaying) liked=\(snapshot.isLiked) storage=\(container != nil ? "group" : "keychain")")
        #endif
    }

    private func loadArtwork(for trackID: Int, url: URL?, into container: URL?) {
        guard let url, !url.absoluteString.isEmpty else {
            #if DEBUG
            NSLog("[CodaWidget] artwork skip: empty cover URL")
            #endif
            return
        }
        artworkTask?.cancel()
        artworkTask = Task { @MainActor [weak self] in
            guard let image = await ImageCache.shared.image(for: url, onCachedImage: { _ in }) else {
                #if DEBUG
                NSLog("[CodaWidget] artwork load failed url=\(url.absoluteString)")
                #endif
                return
            }
            guard let self, !Task.isCancelled else { return }
            guard self.player?.currentTrack?.id == trackID else { return }

            let side: CGFloat = container == nil ? 240 : 420
            let renderer = UIGraphicsImageRenderer(size: CGSize(width: side, height: side))
            let size = image.size
            let scale = max(side / max(size.width, 1), side / max(size.height, 1))
            let drawSize = CGSize(width: size.width * scale, height: size.height * scale)
            let origin = CGPoint(x: (side - drawSize.width) / 2, y: (side - drawSize.height) / 2)
            let rendered = renderer.image { _ in
                image.draw(in: CGRect(origin: origin, size: drawSize))
            }
            guard let jpeg = rendered.jpegData(compressionQuality: container == nil ? 0.7 : 0.78) else { return }
            if let container {
                try? jpeg.write(to: container.appendingPathComponent("cover.jpg"), options: .atomic)
            } else {
                _ = CodaWidgetKeychain.write(jpeg, account: "cover")
                #if DEBUG
                let back = CodaWidgetKeychain.read(account: "cover")?.count ?? -1
                NSLog("[CodaWidget] artwork cover saved bytes=\(jpeg.count) readBack=\(back)")
                #endif
            }

            self.artworkTrackID = trackID
            if var snap = self.readSnapshot(in: container), snap.trackID == trackID {
                snap.coverTrackID = trackID
                snap.coverVersion = Date().timeIntervalSince1970
                self.writeSnapshot(snap, in: container)
            }
            self.refresh(forceReload: true)
        }
    }

    private func readSnapshot(in container: URL?) -> Snapshot? {
        let data: Data?
        if let container {
            data = try? Data(contentsOf: container.appendingPathComponent("nowplaying.json"))
        } else {
            data = CodaWidgetKeychain.read(account: "snapshot")
        }
        guard let data else { return nil }
        return try? JSONDecoder().decode(Snapshot.self, from: data)
    }

    private func scheduleReload(force: Bool) {
        let now = Date()
        guard force || now.timeIntervalSince(lastReloadDate) >= 1.2 else { return }
        lastReloadDate = now
        #if DEBUG
        NSLog("[CodaWidget] reloadTimelines force=\(force)")
        #endif
        WidgetCenter.shared.reloadTimelines(ofKind: Self.widgetKind)
    }

    // MARK: - Sideload-friendly App Group resolution

    static func sharedContainerURL() -> URL? {
        for group in candidateAppGroups() {
            if let url = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) {
                return url
            }
        }
        return nil
    }

    private static func candidateAppGroups() -> [String] {
        var ordered: [String] = []
        var seen = Set<String>()
        func append(_ id: String?) {
            guard let id, !id.isEmpty, !seen.contains(id) else { return }
            seen.insert(id)
            ordered.append(id)
        }

        // AltStore / SideStore record rewritten groups in Info.plist (`ALTAppGroups`).
        if let raw = Bundle.main.object(forInfoDictionaryKey: "ALTAppGroups") {
            if let list = raw as? [String] {
                for g in list { append(g) }
            } else if let map = raw as? [String: String] {
                append(map[defaultAppGroup])
                for (_, v) in map.sorted(by: { $0.key < $1.key }) { append(v) }
            }
        }
        append(defaultAppGroup)

        // containerURL(forSecurityApplicationGroupIdentifier:) returns non-nil only
        // for groups actually granted by the current signature, so probing extra
        // bundle-derived candidates is safe and covers rewritten group names.
        let rawID = Bundle.main.bundleIdentifier ?? ""
        let baseID = rawID.hasSuffix(".widgets") ? String(rawID.dropLast(8)) : rawID
        if !baseID.isEmpty { append("group.\(baseID)") }
        return ordered
    }
}

/// Fallback shared store for free Personal Team builds that cannot provision App Groups.
/// Uses a keychain access group derived from the team ID in `embedded.mobileprovision`
/// (profile grants `TEAMID.*` to both the app and its widget extension).
enum CodaWidgetKeychain {
    private static let service = "wow.coda.nowplaying.bridge"

    static func read(account: String) -> Data? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess else { return nil }
        return item as? Data
    }

    @discardableResult
    static func write(_ data: Data, account: String) -> OSStatus {
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        var query = base
        if let group = accessGroup() { query[kSecAttrAccessGroup as String] = group }
        query[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock

        let updateAttrs: [String: Any] = [kSecValueData as String: data]
        var status = SecItemUpdate(baseWithGroup(query, groupKey: kSecAttrAccessGroup as String) as CFDictionary, updateAttrs as CFDictionary)
        if status != errSecSuccess {
            var addQuery = query
            addQuery[kSecValueData as String] = data
            status = SecItemAdd(addQuery as CFDictionary, nil)
        }
        if status == errSecMissingEntitlement, groupInDict(query) != nil {
            // Retry without explicit access group (falls back to default entitled group).
            status = writeWithoutExplicitGroup(base: base, data: data)
        }
        return status
    }

    private static func writeWithoutExplicitGroup(base: [String: Any], data: Data) -> OSStatus {
        let updateAttrs: [String: Any] = [kSecValueData as String: data]
        var status = SecItemUpdate(base as CFDictionary, updateAttrs as CFDictionary)
        if status != errSecSuccess {
            var addQuery = base
            addQuery[kSecValueData as String] = data
            addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
            status = SecItemAdd(addQuery as CFDictionary, nil)
        }
        return status
    }

    private static func groupInDict(_ dict: [String: Any]) -> Any? {
        dict[kSecAttrAccessGroup as String]
    }

    private static func baseWithGroup(_ query: [String: Any], groupKey: String) -> [String: Any] {
        var copy = query
        copy.removeValue(forKey: kSecValueData as String)
        copy.removeValue(forKey: kSecAttrAccessible as String)
        return copy
    }

    private static func accessGroup() -> String? {
        guard let path = Bundle.main.path(forResource: "embedded", ofType: "mobileprovision"),
              let raw = try? Data(contentsOf: URL(fileURLWithPath: path)) else { return nil }
        let text = String(decoding: raw, as: UTF8.self)
        if let id = extractAfterTag("<key>application-identifier</key>", in: text),
           let dot = id.firstIndex(of: ".") {
            return String(id[..<dot]) + ".coda.nowplaying.bridge"
        }
        return nil
    }

    private static func extractAfterTag(_ tag: String, in text: String) -> String? {
        guard let range = text.range(of: tag) else { return nil }
        let tail = text[range.upperBound...]
        guard let open = tail.range(of: "<string>"), let close = tail.range(of: "</string>") else { return nil }
        return String(tail[open.upperBound..<close.lowerBound])
    }
}
#endif
