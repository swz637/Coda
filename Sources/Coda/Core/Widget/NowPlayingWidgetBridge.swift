#if os(iOS)
import Combine
import Foundation
import Security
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
    }

    func refresh(
        player overridePlayer: PlayerService? = nil,
        forceReload: Bool = false,
        elapsedOverride: TimeInterval? = nil,
        isPlayingOverride: Bool? = nil
    ) {
        let activePlayer = overridePlayer ?? player
        guard let track = activePlayer?.currentTrack, track.id > 0 else {
            clear(forceReload: forceReload)
            return
        }
        guard let container = Self.sharedContainerURL() else { return }

        let duration = activePlayer?.duration ?? 0
        let elapsed = max(0, elapsedOverride ?? activePlayer?.progress ?? 0)
        let isPlaying = isPlayingOverride ?? activePlayer?.isPlaying ?? false
        let isLiked = AccountStore.shared.isLiked(track.id)
        let artworkURL = (track.album.picUrl?.resizedImageURL(512) ?? track.album.picUrl)?.absoluteString

        let coverChangedTrack = artworkTrackID != track.id
        let coverVersion = coverChangedTrack ? 0 : lastCoverVersionForSameTrack()
        let hasCoverFile = FileManager.default.fileExists(
            atPath: container.appendingPathComponent("cover.jpg").path
        ) && lastCoverTrackIDInJSON() == track.id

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
            loadArtwork(for: track.id, url: track.album.picUrl?.resizedImageURL(512) ?? track.album.picUrl, into: container)
        }
    }

    func updateProgress(elapsed: TimeInterval, rate: Double) {
        let now = Date()
        guard now.timeIntervalSince(lastProgressWrite) >= 8 else { return }
        lastProgressWrite = now
        refresh(elapsedOverride: elapsed, isPlayingOverride: rate > 0)
    }

    func clear(forceReload: Bool = false) {
        guard let container = Self.sharedContainerURL() else { return }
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
        guard let track = player?.currentTrack else { return }
        await AccountStore.shared.toggleLike(trackID: track.id)
        refresh(forceReload: true)
    }

    // MARK: - Snapshot & cover persistence

    private func lastCoverVersionForSameTrack() -> Double {
        guard let container = Self.sharedContainerURL(),
              let data = try? Data(contentsOf: container.appendingPathComponent("nowplaying.json")),
              let snap = try? JSONDecoder().decode(Snapshot.self, from: data),
              snap.trackID == player?.currentTrack?.id else { return 0 }
        return snap.coverVersion
    }

    private func lastCoverTrackIDInJSON() -> Int {
        guard let container = Self.sharedContainerURL(),
              let data = try? Data(contentsOf: container.appendingPathComponent("nowplaying.json")),
              let snap = try? JSONDecoder().decode(Snapshot.self, from: data) else { return 0 }
        return snap.coverTrackID
    }

    private func writeSnapshot(_ snapshot: Snapshot, in container: URL) {
        guard let data = try? JSONEncoder().encode(snapshot) else { return }
        try? data.write(to: container.appendingPathComponent("nowplaying.json"), options: .atomic)
    }

    private func loadArtwork(for trackID: Int, url: URL?, into container: URL) {
        guard let url else { return }
        artworkTask?.cancel()
        artworkTask = Task { @MainActor [weak self] in
            guard let image = await ImageCache.shared.image(for: url, onCachedImage: { _ in }) else { return }
            guard let self, !Task.isCancelled else { return }
            guard self.player?.currentTrack?.id == trackID else { return }

            let side: CGFloat = 480
            let renderer = UIGraphicsImageRenderer(size: CGSize(width: side, height: side))
            let size = image.size
            let scale = max(side / max(size.width, 1), side / max(size.height, 1))
            let drawSize = CGSize(width: size.width * scale, height: size.height * scale)
            let origin = CGPoint(x: (side - drawSize.width) / 2, y: (side - drawSize.height) / 2)
            let rendered = renderer.image { _ in
                image.draw(in: CGRect(origin: origin, size: drawSize))
            }
            guard let jpeg = rendered.jpegData(compressionQuality: 0.84) else { return }
            try? jpeg.write(to: container.appendingPathComponent("cover.jpg"), options: .atomic)

            self.artworkTrackID = trackID
            if var snap = self.readSnapshot(in: container), snap.trackID == trackID {
                snap.coverTrackID = trackID
                snap.coverVersion = Date().timeIntervalSince1970
                self.writeSnapshot(snap, in: container)
            }
            self.refresh(forceReload: true)
        }
    }

    private func readSnapshot(in container: URL) -> Snapshot? {
        guard let data = try? Data(contentsOf: container.appendingPathComponent("nowplaying.json")) else { return nil }
        return try? JSONDecoder().decode(Snapshot.self, from: data)
    }

    private func scheduleReload(force: Bool) {
        let now = Date()
        guard force || now.timeIntervalSince(lastReloadDate) >= 1.2 else { return }
        lastReloadDate = now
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

        // Groups actually granted by the current code signature (survives Sideloadly rewriting).
        let granted = grantedEntitlementGroups()
        for g in granted where g == defaultAppGroup { append(g) }
        for g in granted { append(g) }

        // AltStore / SideStore record rewritten groups in Info.plist.
        if let raw = Bundle.main.object(forInfoDictionaryKey: "ALTAppGroups") {
            if let list = raw as? [String] {
                for g in list { append(g) }
            } else if let map = raw as? [String: String] {
                append(map[defaultAppGroup])
                for (_, v) in map.sorted(by: { $0.key < $1.key }) { append(v) }
            }
        }
        append(defaultAppGroup)
        return ordered
    }

    private static func grantedEntitlementGroups() -> [String] {
        guard let task = SecTaskCreateFromSelf(nil),
              let value = SecTaskCopyValueForEntitlement(
                task, "com.apple.developer.application-groups" as CFString, nil
              ) as? [Any] else { return [] }
        return value.compactMap { $0 as? String }
    }
}
#endif
