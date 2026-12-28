import SwiftUI
import UIKit
import WidgetKit

private let widgetKind = "CodaNowPlayingWidget"

struct CodaNowPlayingEntry: TimelineEntry {
    let date: Date
    let snapshot: CodaWidgetSnapshot?
    let coverData: Data?
}

struct CodaNowPlayingProvider: TimelineProvider {
    func placeholder(in context: Context) -> CodaNowPlayingEntry {
        sampleEntry
    }

    func getSnapshot(in context: Context, completion: @escaping (CodaNowPlayingEntry) -> Void) {
        completion(context.isPreview ? sampleEntry : makeEntry())
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<CodaNowPlayingEntry>) -> Void) {
        let entry = makeEntry()
        let next = Date().addingTimeInterval(15 * 60)
        completion(Timeline(entries: [entry], policy: .after(next)))
    }

    private var sampleEntry: CodaNowPlayingEntry {
        CodaNowPlayingEntry(
            date: Date(),
            snapshot: CodaWidgetSnapshot(
                trackID: 1, title: "正在播放的歌曲", artist: "歌手 · Coda", album: "",
                isPlaying: true, isLiked: false, duration: 210, elapsed: 42,
                capturedAt: Date().timeIntervalSince1970, artworkURL: nil,
                coverTrackID: 0, coverVersion: 0
            ),
            coverData: nil
        )
    }

    private func makeEntry() -> CodaNowPlayingEntry {
        let snap = CodaWidgetSnapshotReader.loadSnapshot()
        let hasTrack = snap?.hasTrack ?? false
        return CodaNowPlayingEntry(
            date: Date(),
            snapshot: hasTrack ? snap : nil,
            coverData: CodaWidgetSnapshotReader.loadCoverData(for: snap)
        )
    }
}

struct CodaNowPlayingWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: CodaNowPlayingEntry

    private var isPlaying: Bool { entry.snapshot?.isPlaying ?? false }
    private var isLiked: Bool { entry.snapshot?.isLiked ?? false }
    private var title: String { entry.snapshot?.title ?? "还没有播放音乐" }
    private var artist: String {
        if let artist = entry.snapshot?.artist, !artist.isEmpty { return artist }
        return entry.snapshot == nil ? "在 Coda 中播放任意歌曲" : "未知歌手"
    }

    var body: some View {
        Group {
            switch family {
            case .systemSmall:
                smallView
            default:
                mediumView
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
    }

    private var smallView: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top) {
                artworkView(size: 54, corner: 10)
                Spacer(minLength: 4)
                likeButton(font: .system(size: 18, weight: .semibold), padding: 8)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Text(artist)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            HStack(spacing: 32) {
                Spacer(minLength: 0)
                playPauseButton(font: .system(size: 20, weight: .semibold), padding: 6)
                nextButton(font: .system(size: 20, weight: .semibold), padding: 6)
                Spacer(minLength: 0)
            }
        }
    }

    private var mediumView: some View {
        HStack(spacing: 14) {
            artworkView(size: 112, corner: 12)
            VStack(alignment: .leading, spacing: 6) {
                Spacer(minLength: 0)
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(title)
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Text(artist)
                            .font(.system(size: 13))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    likeButton(font: .system(size: 19, weight: .semibold), padding: 6)
                }
                progressBar
                HStack(spacing: 28) {
                    playPauseButton(font: .system(size: 22, weight: .semibold), padding: 6)
                    nextButton(font: .system(size: 22, weight: .semibold), padding: 6)
                    Spacer(minLength: 0)
                    Text("Coda")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .fixedSize()
                }
                .padding(.bottom, 2)
            }
        }
    }

    @ViewBuilder
    private func artworkView(size: CGFloat, corner: CGFloat) -> some View {
        if let data = entry.coverData, let image = UIImage(data: data) {
            Image(uiImage: image)
                .resizable()
                .scaledToFill()
                .frame(width: size, height: size)
                .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
        } else if let urlString = entry.snapshot?.artworkURL, let url = URL(string: urlString) {
            AsyncImage(url: url) { phase in
                switch phase {
                case .success(let image):
                    image.resizable().scaledToFill()
                default:
                    placeholderArt
                }
            }
            .frame(width: size, height: size)
            .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
        } else {
            placeholderArt
                .frame(width: size, height: size)
                .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
        }
    }

    private var placeholderArt: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.secondary.opacity(0.15))
            Image(systemName: "music.note")
                .font(.system(size: 24, weight: .medium))
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private var progressBar: some View {
        let snap = entry.snapshot
        let duration = snap?.duration ?? 0
        let now = Date()
        if duration > 0, isPlaying {
            let elapsed = (snap?.elapsed ?? 0) + max(0, now.timeIntervalSince1970 - (snap?.capturedAt ?? now.timeIntervalSince1970))
            let start = now.addingTimeInterval(-min(elapsed, duration))
            let end = start.addingTimeInterval(duration)
            if end > now, duration - elapsed > 1 {
                ProgressView(timerInterval: start...end, countsDown: false)
                    .tint(Color(red: 0.02, green: 0.79, blue: 0.58))
            } else {
                ProgressView(value: 1)
                    .tint(Color(red: 0.02, green: 0.79, blue: 0.58))
            }
        } else {
            let fraction = duration > 0 ? min(1, max(0, (snap?.elapsed ?? 0) / duration)) : 0
            ProgressView(value: fraction)
                .tint(isPlaying ? Color(red: 0.02, green: 0.79, blue: 0.58) : Color.secondary)
        }
    }

    private func playPauseButton(font: Font, padding: CGFloat) -> some View {
        Button(intent: CodaWidgetPlayPauseIntent()) {
            Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                .font(font)
                .foregroundStyle(.primary)
                .padding(padding)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isPlaying ? "暂停" : "继续播放")
    }

    private func nextButton(font: Font, padding: CGFloat) -> some View {
        Button(intent: CodaWidgetNextTrackIntent()) {
            Image(systemName: "forward.fill")
                .font(font)
                .foregroundStyle(.primary)
                .padding(padding)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("下一首")
    }

    private func likeButton(font: Font, padding: CGFloat) -> some View {
        Button(intent: CodaWidgetToggleLikeIntent()) {
            Image(systemName: isLiked ? "heart.fill" : "heart")
                .font(font)
                .foregroundStyle(isLiked ? Color.red : Color.secondary)
                .padding(padding)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isLiked ? "取消收藏" : "收藏歌曲")
    }
}

struct CodaNowPlayingWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: widgetKind, provider: CodaNowPlayingProvider()) { entry in
            CodaNowPlayingWidgetView(entry: entry)
                .containerBackground(Color(uiColor: .secondarySystemGroupedBackground), for: .widget)
        }
        .configurationDisplayName("Coda 正在播放")
        .description("显示当前播放歌曲信息，支持暂停/继续、下一首和收藏。")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

@main
struct CodaWidgetsBundle: WidgetBundle {
    @WidgetBundleBuilder
    var body: some Widget {
        if #available(iOS 17.0, *) {
            CodaNowPlayingWidget()
        }
    }
}
