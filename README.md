# RoonKit

[![CI](https://github.com/majorgreys/RoonKit/actions/workflows/ci.yml/badge.svg)](https://github.com/majorgreys/RoonKit/actions/workflows/ci.yml)

A Swift client for the [Roon](https://roon.app) extension API: SOOD discovery
(UDP 9003), the MOO protocol over WebSocket (TCP 9330), pairing, transport,
browse/search, queue and images. Pure Swift concurrency (actors and
`AsyncStream`). The library has no dependencies; the tests use swift-nio for a
local WebSocket server.

I wrote this for my own use, and I'm sharing it in case the Swift is useful
to someone else. It is what
[Centipede](https://github.com/majorgreys/centipede) runs on. It is 0.x, so the
API can change between minor versions. Issues and pull requests are welcome; I
work on it in my spare time.

RoonKit is an independent project, not affiliated with or endorsed by Roon Labs.
"Roon" is a trademark of Roon Labs LLC.

## Requirements

- macOS 14+
- Swift 5.10+
- A Roon Core on your network. Your app registers as a Roon extension, and the
  user enables it once in Roon → Settings → Extensions.

## Install

```swift
// Package.swift
.package(url: "https://github.com/majorgreys/RoonKit.git", from: "0.2.0"),
// target dependencies
.product(name: "RoonKit", package: "RoonKit"),
```

A Mac app reaching a Core on the local network needs `NSLocalNetworkUsageDescription`
(and `NSBonjourServices`) in its Info.plist, and a stable code signature, or
macOS silently drops the Local Network grant after a rebuild.

## Usage

```swift
import RoonKit

let info = ExtensionInfo(
    displayName: "my-extension",
    displayVersion: "0.1.0",
    publisher: "Example",
    email: "you@example.com",
    website: nil,
    extensionId: "com.example.my-extension",
    requiredServices: [RoonService.transport, RoonService.image, RoonService.browse],
    providedServices: [RoonService.ping]   // required: Roon drops extensions that don't answer pings
)

// Keeps the pairing token in a 0600 file. Implement `PairingPersistence` to store it elsewhere.
let tokens = FileTokenPersistence(path: URL(fileURLWithPath: "/path/to/roon-token"))
let roon = RoonClient(extension: info, persistence: tokens)

guard let core = await roon.discover().first else { fatalError("no Roon Core found") }
// Or connect by address: DiscoveredCore(host: "192.0.2.10", port: 9330, displayName: "Core", coreId: "")
try await roon.connect(core)          // waits until the user enables the extension in Roon

for await zones in roon.zones {
    for zone in zones {
        print(zone.displayName, zone.state, zone.nowPlaying?.twoLine?.line1 ?? "-")
    }
}
```

Other calls on `RoonClient`:

- **Transport:** `control(_:in:)` (play, pause, next…), `seek(toSeconds:in:)`,
  `setVolume` / `adjustVolume` / `setMute`, `changeSettings` (shuffle, repeat,
  auto-radio).
- **Queue:** `queue(for:)` (a stream that follows the queue), `getQueue(for:)`
  (one snapshot), `playFromQueue`.
- **Browse and search:** `search`, `searchAndPlay`, `browseLibrary`,
  `playByItemKey`, `albumTracks`, `playAlbum`, `walkLibrary`.
  `queueAlbumTracks` queues an album's tracks from a position, appending in
  order or adding next in reverse. When adding next it checks the playing track
  before each press and stops with `AlbumQueueError` if it changed; appending
  never reads the queue.
  `walkLibrary` walks Library → Artists → albums → tracks and hands a
  `LibraryWalkSink` names only (item keys are valid only inside the walk's
  browse session). Pass a `LibraryLookup` to `RoonClient` and `searchAndPlay`
  checks the query against your library first: an exact artist or album name
  opens the search's Artists or Albums category and plays that row.
  When you know what you want, pass `match: PlayMatch(kind: .track, artist:
  "Jefferson Airplane")`: `searchAndPlay` then plays only a track (or album,
  or artist) with that title by that artist, and throws
  `BrowseError.noMatchingItem` instead of playing anything else.
- **Images:** `image(_:scale:)` returns the image data.
- **Zones:** `groupOutputs`, `ungroupOutputs`, `transferZone`.

Watch `connectionState` to show pairing and reconnect status. Logging goes to
`os.Logger` under `RoonKitLog.subsystem` (default `"RoonKit"`). Set
`ROONKIT_VERBOSE=1` in the environment to print every MOO frame sent and
received.

## Protocol notes

These cost real debugging time and aren't obvious from the docs:

- Roon Server sends heartbeat `com.roonlabs.ping:1/ping` requests. Declare
  `RoonService.ping` in `providedServices`; RoonKit answers them. Without it the
  Core closes the socket after about a minute of idle.
- MOO frames use LF line endings, not CRLF. A Core drops the connection during
  the handshake if you send CRLF. RoonKit writes LF and accepts either.
- The extension port is 9330. 9332 is Roon's internal broker.
- A Core kicks the older of two connections that share an `extensionId`, so give
  each machine running your extension its own id.

## Used by

- [Centipede](https://github.com/majorgreys/centipede), a macOS menubar
  controller for Roon with a CLI and an MCP server. Its hub
  (`Packages/CentipedeKit/Sources/CentipedeHub`) is a full example of a
  long-running RoonKit client: pairing, reconnects, zones, queue and images.

## Tests

```bash
swift test
```

Fixtures under `Tests/RoonKitTests/Fixtures` are synthesized from the protocol
format (`scripts/synthesize-fixtures.py`), except the `subscribe_queue_live_*`
and `album_track_actions_live.json` fixtures, which were captured from a real
Core. Tests that need a real Core run only with `ROON_CORE_HOST` set.

The album capture (`AlbumActionsCaptureTests`) reads and navigates only; it
never presses an action. It runs only with `ROON_CORE_HOST` (`<ip>:9330`) and
`ROONKIT_CAPTURE_ALBUM` (the album title) set, and also needs
`ROONKIT_CAPTURE_ZONE` (a zone's display name). Optional:
`ROONKIT_CAPTURE_ARTIST` to pick among albums with the same title,
`ROONKIT_CAPTURE_TOKEN` (a token file path, so it doesn't re-pair each run) and
`ROONKIT_CAPTURE_OUT` (where to write the fixture).

## Sources

RoonKit is a from-scratch Swift implementation and contains no code from the
projects below, but what it knows about the protocol comes from reading them:

- [node-roon-api](https://github.com/RoonLabs/node-roon-api), Roon Labs' own
  JavaScript API, and its service packages such as
  [node-roon-api-transport](https://github.com/RoonLabs/node-roon-api-transport):
  the service names and the shapes of requests and responses, including the
  queue subscription and its incremental changes.
- [rust-roon-api](https://github.com/TheAppgineer/rust-roon-api) by The
  Appgineer: the MOO frame format (`src/moo.rs`, which settled the LF question)
  and the SOOD discovery query (`src/sood.rs`).
- [pyroon](https://github.com/pavoni/pyroon) by Greg Dowling: a second reading
  of the same protocol to check against.

Where the three left a question open, the answer came from a real Roon Core:
the notes under [Protocol notes](#protocol-notes) and the captured queue frames
in the test fixtures.

## Related projects

Other Swift libraries for the Roon API exist. I didn't know about them when I
started RoonKit and came across them later, so RoonKit doesn't build on them;
they may suit you better:

- [RoonAPI](https://github.com/PhilippeRigaux/RoonAPI) by PhilippeRigaux:
  a Swift 6 package with a sample app (MIT).
- [SwiftRoonAPI](https://github.com/Slorq/SwiftRoonAPI) by Alejandro Maya (Slorq): core and
  transport packages.
- [RoonKit](https://github.com/teancom/RoonKit) by David Bishop (teancom): a different
  package with the same name as this one.

## License

MIT. See [LICENSE](LICENSE).
