# RoonKit test fixtures

These files are protocol fixtures used by `RoonKitTests` to verify MOO and SOOD encoding and decoding, and the queue subscription.

## Origin

The `subscribe_queue_live_*.json` bodies were **captured** from a real Core. Everything else is **synthesized**, built from the MOO/SOOD format in:

- `https://github.com/TheAppgineer/rust-roon-api`
- `https://github.com/pavoni/pyroon`
- `https://github.com/RoonLabs/node-roon-api`

The synthesis script is `scripts/synthesize-fixtures.py` in this package.

We did not capture from the Roon desktop app because it speaks an internal Sooloos/Broker binary RPC, not the public MOO API. To capture real MOO frames, run an extension client like `roon-tui` and tcpdump its traffic — but the synthesized fixtures are byte-perfect for the format and the integration test in `RoonClientTests` (gated on `ROON_CORE_HOST`) verifies the protocol against a real Core, which is the catch-all for any synthesis drift.

## Files

| File | Purpose |
|---|---|
| `subscribe_zones_request.bin` | A complete MOO/1 REQUEST frame for `com.roonlabs.transport:2/subscribe_zones`, request_id 5 |
| `subscribe_zones_continue.bin` | A MOO/1 CONTINUE response for the same request_id, body containing one playing zone with full now-playing metadata |
| `zone_sample.json` | One zone as `subscribe_zones` reports it (synthesized) |
| `subscribe_queue_subscribed.json`, `subscribe_queue_changed.json` | A `subscribe_queue` snapshot and an incremental change (synthesized) |
| `subscribe_queue_live_subscribed.json`, `subscribe_queue_live_changed.json` | The same two bodies as a real Core sent them |
| `sood_response.bin` | A complete SOOD response datagram payload from a Core named "Core" on `tcp_port: 9332` |
