# RoonKit

[![CI](https://github.com/majorgreys/RoonKit/actions/workflows/ci.yml/badge.svg)](https://github.com/majorgreys/RoonKit/actions/workflows/ci.yml)

A Swift client for the [Roon](https://roon.app) extension API: SOOD discovery
(UDP 9003), the MOO protocol over WebSocket (TCP 9330), pairing, transport,
browse/search, queue and images. Pure Swift concurrency (actors and
`AsyncStream`). The library has no dependencies; the tests use swift-nio for a
local WebSocket server.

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
.package(url: "https://github.com/majorgreys/RoonKit.git", from: "0.1.0"),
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

Other calls on `RoonClient`: `control(_:in:)` (play, pause, next…), `seek`,
`setVolume` / `adjustVolume` / `setMute`, `changeSettings` (shuffle, repeat,
auto-radio), `queue(for:)` and `playFromQueue`, `search`, `browseLibrary`,
`playByItemKey`, `playAlbum`, `image(_:scale:)`, `groupOutputs` /
`transferZone`. Watch `connectionState` to show pairing and reconnect status.
Logging goes to `os.Logger` under `RoonKitLog.subsystem` (default `"RoonKit"`).

## Protocol notes

These cost real debugging time and aren't obvious from the docs:

- Roon Server sends heartbeat `com.roonlabs.ping:1/ping` requests. Declare
  `RoonService.ping` in `providedServices`; RoonKit answers them. Without it the
  Core closes the socket after about a minute of idle.
- MOO frames use LF line endings, not CRLF.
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
frames, which were captured from a real Core. Tests that need a real Core run
only with `ROON_CORE_HOST` set.

## Acknowledgements

The protocol details come from Roon Labs'
[node-roon-api](https://github.com/RoonLabs/node-roon-api),
[rust-roon-api](https://github.com/TheAppgineer/rust-roon-api) and
[pyroon](https://github.com/pavoni/pyroon). RoonKit is a from-scratch Swift
implementation and contains no code from them.

## License

MIT. See [LICENSE](LICENSE).
