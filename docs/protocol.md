# Protocol v1

Shared by every host and viewer. Phase 2a implements discovery, pairing and the control channel. Video/audio channels arrive in Phase 2b.

## Discovery

Hosts listen on TCP **47800** and advertise Bonjour service `_remotedesk._tcp` with TXT records:

| Key | Value |
| --- | --- |
| `id` | Host ID: first 16 hex chars of the SHA-256 of the host certificate |
| `name` | Friendly name, e.g. "JAMES-PC" |
| `kind` | `windows` or `android` |
| `v` | Protocol version (`1`) |

The iPhone looks for the paired host's `id` for 2.5 s, then falls back to the last address it connected to.

## Transport

TLS 1.2+ over TCP. The host presents a self-signed certificate (RSA 2048, created on first run, stored DPAPI-encrypted in `%AppData%\RemoteDesk`). The iPhone accepts **only** the certificate whose SHA-256 fingerprint it pinned at pairing; anything else fails the connection.

Messages: 4-byte big-endian length, then UTF-8 JSON with a `type` field. Max 64 KB.

## Pairing

1. "Pair new device…" on the host shows a QR code:
   `remotedesk://pair?v=1&id=<hostId>&name=<name>&kind=windows&fp=<sha256 hex>&code=<6 digits>&addr=<lan ip>:47800`
   The code lasts 2 minutes, is single use, and is cancelled after 5 wrong attempts.
2. The iPhone connects to `addr`, pins `fp`, and sends:
   `{"type":"pair","v":1,"code":"123456","deviceId":"<uuid>","deviceName":"iPhone","token":"<32 random bytes, base64url>"}`
3. The host checks the code and stores the device ID with a SHA-256 hash of the token (`%AppData%\RemoteDesk\devices.json`). Reply:
   `{"type":"pairOk","v":1,"hostId":"…","hostName":"…","hostKind":"windows","hostVersion":"0.2.0"}`
4. The iPhone checks `hostId` matches the QR code and saves the token in the Keychain.

## Connecting (paired device)

`{"type":"hello","v":1,"deviceId":"…","token":"…"}` → `{"type":"welcome", …same fields as pairOk}`

Errors: `{"type":"error","reason":"wrong-code" | "pairing-closed" | "not-paired"}`, then the host closes.

Hardening on the host:
- First message must arrive within 10 s and be `pair` or `hello`; anything else is dropped.
- 5 failures from one IP blocks it for 1 minute (silent drop).
- Token checks are constant-time; only hashes are stored.
- Removing a device in "Paired devices…" revokes it and drops its live connection.

## Session messages

| Type | Direction | Fields |
| --- | --- | --- |
| `ping` | phone → host | `t` (ms, phone clock) |
| `pong` | host → phone | `t` echoed back, for round-trip time |
| `bye` | phone → host | — |

## Coming in Phase 2b

| Channel | Carries | Delivery |
| --- | --- | --- |
| Video | H.264 access units (Annex B), timestamp, keyframe flag | fast, loss-tolerant; viewer requests a keyframe after loss |
| Audio | Opus frames, 20 ms, 48 kHz stereo | fast, loss-tolerant |
| Input | keys, mouse, touch, controller (binary, below) | reliable, ordered |

| Byte 0 (type) | Payload |
| --- | --- |
| `0x01` key | u16 virtual-key, u8 down(1)/up(0), u8 modifiers |
| `0x02` mouse move | i16 dx, i16 dy (relative) or u16 x, u16 y (absolute, 0–65535) + u8 flag |
| `0x03` mouse button | u8 button, u8 down/up |
| `0x04` scroll | i16 dx, i16 dy |
| `0x05` controller | u16 buttons, i16 lx, ly, rx, ry, u8 lt, rt |
| `0x06` text | UTF-8 string (typed text from the iPhone keyboard) |

Key codes use Windows virtual-key codes as the common language; the Android host maps them to Android key codes.
