# Changelog

All notable changes to RoonKit are documented here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and the project uses
0.x [semantic versioning](https://semver.org/): the API can change between
minor versions.

## 0.5.0 - 2026-12-24

### Added

- `BrowseService.subtitleLeadsWithArtist(_:_:)`: true when a row's subtitle
  credits the artist first (the same credit splitting and `[[id|Name]]`
  stripping as the match rule; an artist whose name has a separator, such as
  "Simon & Garfunkel", must lead as the whole run). Hosts can use it to tell
  whether a match's lead artist is the one asked for.

### Fixed

- A `PlayMatch` with an artist prefers rows the artist leads. A track's
  subtitle lists performers before composers, so the search for "All I Want
  for Christmas Is You" by Mariah Carey played a cover that credits her only
  as songwriter ("Jonas Kaufmann, …, Mariah Carey, Walter Afanasieff") over
  her own "(Original Version)". `searchAndPlay` now tries, for each title in
  order, an exact then a suffixed title among rows whose credits start with
  the artist, and only when none matches falls back to rows that credit the
  artist anywhere, with the same order.
- Reconnecting after a dropped connection no longer gives up at once. The
  retry loop ran inside the session's pump task, which its own first attempt
  cancelled, so every later attempt failed with `CancellationError` and the
  client reported "reconnect attempts exhausted" about a second after the
  drop. The loop now runs in its own task, waits 1, 2, 4, 8 and 16 s between
  attempts, never counts an explicit disconnect as a failed try, and logs each
  recovery with its attempt number and how long the outage lasted. After a
  drop the client now reports `.failed` about 31 s later, once those attempts
  are spent, instead of about 1 s (#9).

## 0.4.0 - 2026-12-22

### Added

- `PlayMatch` (`kind`: track, album or artist; optional `artist`) and a
  `match:` parameter on `BrowseService.searchAndPlay` and
  `RoonClient.searchAndPlay`. With a match, `searchAndPlay` searches for the
  query plus the artist, opens only that kind's category, and plays the first
  row whose title is the query and whose subtitle credits the artist. A track
  or album title may add " (…)" or " - …"; an artist needs the exact name. A
  credit is one part of the subtitle split on ", ", " / ", " & ", " and ",
  " feat. ", " ft. " and " with ", and must equal the artist, so a tribute
  act whose name contains the artist's doesn't count. When the first search
  has no such row, it searches the query alone once, with the same filter. A
  blank artist counts as none. Only artist and album matches use the
  library-first step. The matched row's page may play its own action, open its
  own Albums bucket, or open a single row that is the same item again (Roon's
  intermediate album level), nothing else. With no such row, or nothing
  playable in it, it throws the new `BrowseError.noMatchingItem(kind:artist:)`
  and plays nothing. Without a match, `searchAndPlay` sends the same requests
  as before.
- With a match, the same-item level may be an `action_list` row (Roon's track
  rows open one), and rows labelled "0 Albums" count: Roon labels every
  streaming-only artist that way.

### Fixed

- After pressing a real action (Queue, Add Next), a `list` reply means Roon
  stepped back a level, and `searchAndPlay` now reports success. It used to
  look for sub-actions there and threw `actionNotAvailable` though the track
  was queued. Only an `action_list` row ("Play Artist") opens a sub-list.

- A caller that knows what it wants can now stop `searchAndPlay` from playing
  a row whose subtitle merely contains the query, such as an album by an
  artist named "White Rabbit" for Jefferson Airplane's "White Rabbit".

## 0.3.0 - 2026-12-22

### Changed (breaking)

- `LibraryWalkSink` takes names only: `upsertWalkArtist(name:imageKey:)`,
  `upsertWalkAlbum(title:artistName:year:imageKey:)` and
  `upsertWalkTrack(title:albumTitle:artistName:lengthSec:imageKey:)`. No Roon
  item key leaves the walk.
- `LibraryLookup` is `lookupArtistExact(name:) -> String?` and
  `lookupAlbumExact(title:) -> (title:, artistName:)?`. `artistHasAlbums` and
  `albumHasTracks` are gone.
- `LibraryWalkProgress` gains `failures`.

### Added

- `LibraryWalkError.everyDrillFailed(artists:)`, thrown by `walkLibrary` when
  Roon listed artists but none of them could be opened.

### Fixed

- `walkLibrary` reused item keys from lists it had left, so its drills
  failed. It now pops back and reads a fresh key before every drill, keeps
  real track rows, strips track numbers, and paces requests at 10 a second.
- A drill Roon refuses, or that opens a list under another title (compared
  trimmed and ignoring case), is counted in `failures` and skipped. A lost
  connection, a cancellation, or every artist failing ends the walk with an
  error and never calls `setWalkCompleted`.
- Library-first `searchAndPlay` sent stored item keys from an earlier session,
  which Roon answered with its top level. It now searches, opens the Artists
  or Albums category with that search's keys and picks the row with the
  library's exact name, so a track of the same name no longer wins. With no
  playable hit it falls through to the usual strategies.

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
