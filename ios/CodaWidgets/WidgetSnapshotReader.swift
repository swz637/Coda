import Foundation
import Security

/// Codable mirror of the snapshot written by `NowPlayingWidgetBridge` in CodaCore.
/// Kept self-contained so the widget extension does not link the player core.
struct CodaWidgetSnapshot: Codable {
    let trackID: Int
    let title: String
    let artist: String
    let album: String
    let isPlaying: Bool
    let isLiked: Bool
    let duration: Double
    let elapsed: Double
    let capturedAt: TimeInterval
    let artworkURL: String?
    let coverTrackID: Int
    let coverVersion: Double

    var hasTrack: Bool { trackID > 0 }
}

enum CodaWidgetSnapshotReader {
    static let defaultAppGroup = "group.wow.caicai.coda"

    static func loadSnapshot() -> CodaWidgetSnapshot? {
        guard let container = sharedContainerURL(),
              let data = try? Data(contentsOf: container.appendingPathComponent("nowplaying.json")),
              let snapshot = try? JSONDecoder().decode(CodaWidgetSnapshot.self, from: data) else {
            return nil
        }
        return snapshot
    }

    static func loadCoverData(for snapshot: CodaWidgetSnapshot?) -> Data? {
        guard let snapshot, snapshot.coverTrackID == snapshot.trackID,
              let container = sharedContainerURL() else { return nil }
        return try? Data(contentsOf: container.appendingPathComponent("cover.jpg"))
    }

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

        let granted = grantedEntitlementGroups()
        for g in granted where g == defaultAppGroup { append(g) }
        for g in granted { append(g) }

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
