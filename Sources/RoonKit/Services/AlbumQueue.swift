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
