# Protocol v2 (with input)

Shared by every host and viewer. v2 (Phase 2b) adds frame kinds and video.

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

Frames: 4-byte big-endian length (of everything after it), 1-byte kind, payload.

| Kind | Payload | Direction |
| --- | --- | --- |
| 0 | UTF-8 JSON with a `type` field (max 64 KB from the phone) | both |
| 1 | 1 flags byte (bit 0 = keyframe) + one H.264 access unit, Annex B, starting with an AUD | host → phone |
| 2 | 1 format byte (1 = 16-bit little-endian stereo PCM, 48 kHz) + about 10 ms of sound | host → phone |
| 3 | input message (table below) | phone → host |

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
| `startVideo` | phone → host | `maxHeight`, `fps`, `bitrateKbps`, `screen` (0-based monitor). (Re)starts the stream; always begins with a keyframe |
| `stopVideo` | phone → host | — |
| `videoStarted` | host → phone | `encoder` (h264_nvenc / h264_qsv / h264_amf / libx264), `capture` (ddagrab / gdigrab), `screen`, `screens` [{index, name, width, height, primary}] |
| `videoError` | host → phone | `reason` |
| `startAudio` / `stopAudio` | phone → host | — (mute button) |
| `audioError` | host → phone | `reason` |
| `controllerError` | host → phone | `reason` (e.g. ViGEmBus driver missing) |
| `notice` | host → phone | `reason` — general message shown as a banner (e.g. "turn on control on the box") |

## Video (Phase 2b)

- Host captures with the bundled `ffmpeg.exe` (Desktop Duplication via `ddagrab`, GDI fallback) and encodes H.264 with the GPU when available, else x264. No B-frames, keyframe every 2 s, SPS/PPS repeated on every keyframe.
- Video travels on the same TLS connection as control messages. The host keeps at most 4 frames queued per device; if the network falls behind it drops frames until the next keyframe rather than adding lag.
- The phone decodes with `AVSampleBufferDisplayLayer` and shows each frame immediately. If decoding fails, or the app returns from the background, it sends `startVideo` again to get a fresh keyframe.
- One device streams at a time; a new `startVideo` from another device stops the first.

## Sound (Phase 3)

- Host captures the default output device with WASAPI loopback (NAudio), converts to 48 kHz stereo 16-bit PCM (about 1.5 Mbit/s — fine on home Wi-Fi).
- Phone keeps a 30–150 ms cushion and drops audio if it builds up, so sound stays in sync with the picture. Plays with the silent switch on.

## Coming next

| Channel | Carries |
| --- | --- |
| Audio over the internet (Phase 8) | switch PCM to Opus to save bandwidth |

## Input (Phase 4) — frame kind 3, little-endian

| Byte 0 | Payload | Host action |
| --- | --- | --- |
| `0x01` key | u16 virtual-key, u8 down(1)/up(0) | SendInput with the hardware scan code (games see it) |
| `0x02` mouse move | i16 dx, i16 dy | relative move (trackpad mode) |
| `0x03` mouse position | u16 x, u16 y (0–65535 across the streamed screen) | absolute move (touch mode) |
| `0x04` button | u8 button (0 left, 1 right, 2 middle), u8 down/up | |
| `0x05` scroll | i16 dx, i16 dy (120 = one notch, +dy = up) | wheel / horizontal wheel |
| `0x06` text | UTF-8 | typed as Unicode characters (on-screen keyboard) |
| `0x07` controller | u8 index, u16 buttons (XInput bits), i16 lx, ly, rx, ry, u8 lt, rt | virtual Xbox 360 pad via ViGEmBus (Windows only) |

The host releases any keys or buttons still held when a device disconnects. Windows blocks input into windows running as administrator unless the host also runs as administrator.

Key codes use Windows virtual-key codes as the common language; the Android host maps them to Android key codes.

## Android host (Phase 7)

Same protocol, `hostKind: "android"`. Built as a normal app (Android 10+, no root, no PC needed):

| Part | How |
| --- | --- |
| Identity / TLS | EC key + self-signed cert in the Android Keystore; `SSLServerSocket` on 47800 |
| Discovery | `NsdManager`, same `_remotedesk._tcp` TXT records |
| Video | `MediaProjection` → virtual display → `MediaCodec` H.264 (low latency, SPS/PPS on keyframes) |
| Sound | `AudioPlaybackCapture` (apps that opt out, e.g. some streaming apps, stay silent) |
| Input | Accessibility service: on-screen cursor, tap, long press (right click), swipe (drag/scroll), Back/Home/Recents, text into focused fields, media/volume keys. Arbitrary key presses and controllers aren't possible without root |
| Permission prompts | Screen capture: once per "Start hosting" on the box. Control: turn on "Remote Desk control" in Accessibility settings once |


## TV relay (Android host 0.8.0+)

JSON from viewer: `tvInfo` → `{type:tvInfo, configured, ok, viaVpn, message}`; `tvList` → `{type:tvList, categories:[{id,name}], channels:[{id,name,cat,num,icon?}]}`;
`tvGet {rid, path}` → kind 4 frame `[u32 rid][u16 status][u8 typeLen][type][body]`; `tvStop`. Errors: `{type:tvError, reason}`.
Paths: `live/<id>/index.m3u8`, `live/<id>/<seq>.ts`, `icon?u=<url-encoded logo URL>` (only logos from the last channel list).
