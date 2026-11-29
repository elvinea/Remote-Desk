# Protocol (draft, for Phase 2)

Shared by every host and viewer. Draft — the Phase 2 spike confirms the transport.

## Discovery

Hosts advertise Bonjour service `_remotedesk._tcp` with TXT records:

| Key | Value |
| --- | --- |
| `id` | Host ID (first 16 hex chars of the SHA-256 of its public key) |
| `name` | Friendly name, e.g. "James-PC" |
| `kind` | `windows` or `android` |
| `v` | Protocol version, starting at `1` |

## Pairing (once per host)

1. Host generates a long-lived key pair on first run and stores it.
2. "Pair new device" on the host shows a QR code:
   `remotedesk://pair?id=<hostId>&fp=<sha256 of host cert>&code=<6 digits>&addr=<lan ip>:<port>`
   The code expires after 2 minutes.
3. iPhone scans it, connects to `addr`, checks the host's certificate matches `fp`, and sends `PairRequest{code, deviceName, deviceCertFp}`.
4. Host checks the code, stores the device fingerprint, replies `PairOk`.
5. From then on, the host accepts only stored device fingerprints, and the iPhone accepts only the stored host fingerprint.

## Session

Mutual TLS 1.3 with self-signed certificates, each pinned by fingerprint from pairing.

| Channel | Carries | Delivery |
| --- | --- | --- |
| Control | hello, settings, stats, clipboard, disconnect | reliable, ordered |
| Input | keys, mouse, touch, controller state | reliable, ordered, small messages |
| Video | H.264 access units (Annex B), timestamp, keyframe flag | unreliable datagrams; viewer requests a keyframe after loss |
| Audio | Opus frames, 20 ms, 48 kHz stereo | unreliable datagrams |

## Messages (control/input)

Length-prefixed (u32 big-endian) JSON for control messages in v1 (easy to debug); input uses a compact binary form:

| Byte 0 (type) | Payload |
| --- | --- |
| `0x01` key | u16 virtual-key, u8 down(1)/up(0), u8 modifiers |
| `0x02` mouse move | i16 dx, i16 dy (relative) or u16 x, u16 y (absolute, 0–65535) + u8 flag |
| `0x03` mouse button | u8 button, u8 down/up |
| `0x04` scroll | i16 dx, i16 dy |
| `0x05` controller | u16 buttons, i16 lx, ly, rx, ry, u8 lt, rt |
| `0x06` text | UTF-8 string (typed text from the iPhone keyboard) |

Key codes use Windows virtual-key codes as the common language; the Android host maps them to Android key codes.
