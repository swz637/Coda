import AppIntents

#if !CODA_WIDGET_EXTENSION
import CodaCore
#endif

/// Shared between the Coda app target and the widget extension.
/// Conforming to `AudioPlaybackIntent` routes execution to the host app in the
/// background without launching its UI (iOS 17+).
@available(iOS 17.0, *)
public struct CodaWidgetPlayPauseIntent: AudioPlaybackIntent {
    public static var title: LocalizedStringResource {
        LocalizedStringResource("Coda 暂停或继续播放")
    }
    public static var isDiscoverable: Bool { false }
    public static var openAppWhenRun: Bool { false }

    @available(iOS 27.0, *)
    public static var allowedExecutionTargets: IntentExecutionTargets { .main }

    public init() {}

    public func perform() async throws -> some IntentResult {
        #if CODA_WIDGET_EXTENSION
        return .result()
        #else
        await CodaWidgetPlaybackBridge.togglePlayPause()
        return .result()
        #endif
    }
}

@available(iOS 17.0, *)
public struct CodaWidgetNextTrackIntent: AudioPlaybackIntent {
    public static var title: LocalizedStringResource {
        LocalizedStringResource("Coda 下一首")
    }
    public static var isDiscoverable: Bool { false }
    public static var openAppWhenRun: Bool { false }

    @available(iOS 27.0, *)
    public static var allowedExecutionTargets: IntentExecutionTargets { .main }

    public init() {}

    public func perform() async throws -> some IntentResult {
        #if CODA_WIDGET_EXTENSION
        return .result()
        #else
        await CodaWidgetPlaybackBridge.nextTrack()
        return .result()
        #endif
    }
}

/// Also uses `AudioPlaybackIntent` so a tap while Coda is backgrounded still
/// executes inside Coda (where AccountStore holds the login session) rather
/// than in the isolated extension process.
@available(iOS 17.0, *)
public struct CodaWidgetToggleLikeIntent: AudioPlaybackIntent {
    public static var title: LocalizedStringResource {
        LocalizedStringResource("Coda 收藏当前歌曲")
    }
    public static var isDiscoverable: Bool { false }
    public static var openAppWhenRun: Bool { false }

    @available(iOS 27.0, *)
    public static var allowedExecutionTargets: IntentExecutionTargets { .main }

    public init() {}

    public func perform() async throws -> some IntentResult {
        #if CODA_WIDGET_EXTENSION
        return .result()
        #else
        await CodaWidgetPlaybackBridge.toggleLike()
        return .result()
        #endif
    }
}
