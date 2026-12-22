import Foundation

/// The action titles Roon shows on a track's action list, read from a real
/// Core (see `Tests/RoonKitTests/Fixtures/album_track_actions_live.json`).
/// Lowercased whole titles; matching is case-insensitive and exact.
enum AlbumQueueLabels {
    /// Puts the track at the end of the queue.
    static let append: [String] = ["queue"]
    /// Puts the track right after the current one.
    static let addNext: [String] = ["add next"]
}

/// How `queueAlbumTracks` places an album's tracks in a zone's queue.
public enum AlbumQueueMode: Sendable, Equatable {
    /// `.appendInOrder` when nothing follows the current queue item,
    /// otherwise `.nextInReverse`. Resolved once, before anything is sent.
    case auto
    /// Appends each track to the end of the queue, first to last.
    case appendInOrder
    /// Adds each track right after the current one, last to first, so the
    /// tracks end up in album order right after the current track. That
    /// assumes Roon stacks each Add Next directly after the current track
    /// (unverified: not yet checked against a live Core).
    ///
    /// On an empty queue the first Add Next likely creates a current item,
    /// so the next check stops with `AlbumQueueError.currentTrackChanged`
    /// after one track. `.auto` never picks this mode for an empty queue.
    case nextInReverse
}

/// What `queueAlbumTracks` needs to know about a zone's queue.
public struct ZoneQueueState: Sendable, Equatable {
    /// The queue item playing (or about to play) now; nil when the queue is empty.
    public let currentQueueItemId: Int?
    /// Whether the queue holds anything after the current item.
    public let hasItemsAfterCurrent: Bool

    /// Creates a queue state.
    public init(currentQueueItemId: Int?, hasItemsAfterCurrent: Bool) {
        self.currentQueueItemId = currentQueueItemId
        self.hasItemsAfterCurrent = hasItemsAfterCurrent
    }
}

/// The outcome of a `queueAlbumTracks` call that queued every requested track.
public struct AlbumQueueResult: Sendable, Equatable {
    /// The album title as Roon lists it.
    public let album: String
    /// The mode that was used; never `.auto`.
    public let mode: AlbumQueueMode
    /// The tracks that were queued, in album order.
    public let queued: [AlbumTrack]

    /// Creates a result.
    public init(album: String, mode: AlbumQueueMode, queued: [AlbumTrack]) {
        self.album = album
        self.mode = mode
        self.queued = queued
    }
}

/// Why `queueAlbumTracks` stopped. Cases after the first press carry the
/// tracks already queued (album order); nothing is rolled back.
public enum AlbumQueueError: Error, Equatable {
    /// No album matched the title, artist and image key.
    case albumNotFound
    /// `from` is not a track position on the album (1-based).
    case startOutOfRange(from: Int, trackCount: Int)
    /// Re-opening the album between tracks found a different track list
    /// (or no album); stopped before pressing anything for the next track.
    case albumPageChanged(queued: [AlbumTrack])
    /// No action titled one of `wanted` (the lowercased labels for the mode)
    /// could be pressed for `track`. `available` lists the titles of the
    /// track's actions; it is empty when the track's row has no item key, is
    /// not an `action_list` row (such a row is never opened with a zone), or
    /// its action list would not open.
    case actionNotFound(track: AlbumTrack, wanted: [String], available: [String], queued: [AlbumTrack])
    /// Roon answered the press with an error, or with a list (the press
    /// opened something instead of running an action). `message` is the
    /// reply's message, if any.
    case actionRejected(track: AlbumTrack, message: String?, queued: [AlbumTrack])
    /// The zone's current queue item changed during an Add Next run (seen
    /// by the check before a press, or the one after the last press), so
    /// later tracks would land in the wrong place. Nothing more was pressed.
    /// `queued` may be empty: the track changed before any press.
    case currentTrackChanged(queued: [AlbumTrack])
    /// Something failed after at least one press was sent: a request
    /// (transport error, timeout, disconnect), the `queueState` check, or
    /// cancellation of the calling task (reported here too, not as
    /// `CancellationError`). `reason` describes the underlying error.
    /// `uncertain` is the track whose press was in flight when it failed, so
    /// it may or may not be queued; nil when the failure came while finding
    /// or opening a track or checking the queue. A failed final check (the
    /// one after the last Add Next press) means every press succeeded but
    /// their order is unconfirmed. Failures before any press propagate
    /// unwrapped instead.
    case interrupted(reason: String, queued: [AlbumTrack], uncertain: AlbumTrack?)

    /// The tracks queued before the error, in album order; empty for
    /// `albumNotFound` and `startOutOfRange`.
    public var queued: [AlbumTrack] {
        switch self {
        case .albumNotFound, .startOutOfRange:
            return []
        case .albumPageChanged(let queued),
             .actionNotFound(_, _, _, let queued),
             .actionRejected(_, _, let queued),
             .currentTrackChanged(let queued),
             .interrupted(_, let queued, _):
            return queued
        }
    }
}
