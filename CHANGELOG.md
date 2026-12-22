# Changelog

All notable changes to RoonKit are documented here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and the project uses
0.x [semantic versioning](https://semver.org/): the API can change between
minor versions.

## 0.2.1 - 2026-12-22

### Fixed

- `searchAndPlay` with `.addToQueue` or `.queueNext` on an artist played it
  now, replacing what was playing. It opened the artist's "Play Artist" list
  and pressed Play Now there instead of the requested action. It now presses
  Queue or Add Next, and a queue request never falls back to an action that
  replaces playback: when the requested action isn't offered it throws
  `BrowseError.actionNotAvailable` and presses nothing.
- `.queueNext` now matches Roon's "Add Next" label.
- `PlayResult.action` is the action pressed in an action list, not the item
  that opened the list.

## 0.2.0 - 2026-12-21

### Added

- `queueAlbumTracks` on `BrowseService` and `RoonClient`: queues an album's
  tracks from a position (1-based) through its last track, one track at a time,
  appending in order or adding next in reverse.
- `AlbumQueueMode` (`.auto`, `.appendInOrder`, `.nextInReverse`),
  `AlbumQueueResult` and `AlbumQueueError`.
- `AlbumQueueError.interrupted(reason:queued:uncertain:)`: a failure after the
  first press reports the tracks already queued plus the track whose press was
  in flight (`uncertain`), which may or may not be queued.
- `ZoneQueueState` and `TransportService.queueState(for:)`: the current queue
  item and whether anything follows it, read from one queue snapshot.
- `TransportService.QueueError.noSnapshot`, thrown by `queueState(for:)` when
  the queue subscription ends before Roon sends a snapshot.
- A captured album track-action fixture
  (`Tests/RoonKitTests/Fixtures/album_track_actions_live.json`) and the
  read-only capture test that writes it.

### Changed

- `TransportService.QueueError` has a new case, `noSnapshot`. It is a public
  enum, so an exhaustive `switch` over `TransportService.QueueError` needs
  updating.

### Notes

- Adding next in reverse assumes Roon stacks each Add Next directly after the
  current track, so the tracks end up in album order (unverified: not yet
  checked against a live Core).
- "Queue" on an idle or empty zone may start playback (unverified).

## 0.1.0

Initial public release.
