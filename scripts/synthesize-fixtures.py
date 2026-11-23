#!/usr/bin/env python3
"""Generate synthesized MOO + SOOD fixtures for RoonKitTests.

Run from anywhere:

    python3 scripts/synthesize-fixtures.py

Writes three files under Tests/RoonKitTests/Fixtures/ (relative to the package):
  - subscribe_zones_request.bin   (MOO REQUEST)
  - subscribe_zones_continue.bin  (MOO CONTINUE response)
  - sood_response.bin             (SOOD response datagram payload)

Format references:
  https://github.com/TheAppgineer/rust-roon-api
  https://github.com/pavoni/pyroon
  https://github.com/RoonLabs/node-roon-api
"""

import json
from pathlib import Path

OUT = Path(__file__).resolve().parent.parent / "Tests" / "RoonKitTests" / "Fixtures"


def moo_request(path: str, request_id: int, body: dict) -> bytes:
    body_bytes = json.dumps(body, separators=(",", ":")).encode("utf-8")
    headers = "\r\n".join([
        f"MOO/1 REQUEST {path}",
        f"Request-Id: {request_id}",
        "Content-Type: application/json",
        f"Content-Length: {len(body_bytes)}",
    ]) + "\r\n\r\n"
    return headers.encode("utf-8") + body_bytes


def moo_response(verb: str, status: str, request_id: int, body: dict) -> bytes:
    body_bytes = json.dumps(body, separators=(",", ":")).encode("utf-8")
    headers = "\r\n".join([
        f"MOO/1 {verb} {status}",
        f"Request-Id: {request_id}",
        "Content-Type: application/json",
        f"Content-Length: {len(body_bytes)}",
    ]) + "\r\n\r\n"
    return headers.encode("utf-8") + body_bytes


def sood_response(fields: dict) -> bytes:
    out = b"SOOD" + bytes([0x02, 0x52])
    for k, v in fields.items():
        kb = k.encode("utf-8")
        vb = v.encode("utf-8")
        out += bytes([len(kb)]) + kb + len(vb).to_bytes(2, "big") + vb
    return out


def main() -> None:
    OUT.mkdir(parents=True, exist_ok=True)

    (OUT / "subscribe_zones_request.bin").write_bytes(
        moo_request(
            path="com.roonlabs.transport:2/subscribe_zones",
            request_id=5,
            body={"subscription_key": 1},
        )
    )

    zones_payload = {
        "zones": [
            {
                "zone_id": "1601a8c094efe6c8c3b8c84d1f3a6e2c1be1",
                "display_name": "Office",
                "outputs": [
                    {
                        "output_id": "17013e4a51f7a4c8de54a48f20eb7d1d9c9f",
                        "zone_id": "1601a8c094efe6c8c3b8c84d1f3a6e2c1be1",
                        "can_group_with_output_ids": [
                            "17013e4a51f7a4c8de54a48f20eb7d1d9c9f"
                        ],
                        "display_name": "Office Speakers",
                        "volume": {
                            "type": "number",
                            "min": 0,
                            "max": 100,
                            "value": 42,
                            "step": 1,
                            "is_muted": False,
                            "hard_limit_min": 0,
                            "hard_limit_max": 100,
                            "soft_limit": 100,
                        },
                    }
                ],
                "state": "playing",
                "is_next_allowed": True,
                "is_previous_allowed": True,
                "is_pause_allowed": True,
                "is_play_allowed": False,
                "is_seek_allowed": True,
                "queue_items_remaining": 12,
                "queue_time_remaining": 2710,
                "settings": {
                    "loop": "disabled",
                    "shuffle": False,
                    "auto_radio": True,
                },
                "now_playing": {
                    "seek_position": 84,
                    "length": 274,
                    "one_line": {"line1": "Roygbiv - Boards of Canada"},
                    "two_line": {
                        "line1": "Roygbiv",
                        "line2": "Boards of Canada",
                    },
                    "three_line": {
                        "line1": "Roygbiv",
                        "line2": "Boards of Canada",
                        "line3": "Music Has the Right to Children",
                    },
                    "image_key": "ce1d7c5acdcf9c9b3b4e2dffa3e7c66d",
                    "artist_image_keys": ["ce1d7c5acdcf9c9b3b4e2dffa3e7c66e"],
                },
            }
        ]
    }
    (OUT / "subscribe_zones_continue.bin").write_bytes(
        moo_response("CONTINUE", "Subscribed", 5, zones_payload)
    )

    (OUT / "sood_response.bin").write_bytes(
        sood_response(
            {
                "service_id": "00720724-5143-4a9b-abac-0e50cba674bb",
                "unique_id": "1f6a9c2e3f4d8b1a0e9c5b7d3a2f1e0d",
                "display_name": "Core",
                "display_version": "2.0 (build 1495)",
                "tcp_port": "9332",
                "http_port": "9100",
            }
        )
    )

    for f in sorted(OUT.glob("*.bin")):
        print(f"  {f}: {f.stat().st_size} bytes")


if __name__ == "__main__":
    main()
