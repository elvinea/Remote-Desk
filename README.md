# Remote Desk

Stream a Windows PC or an Android box to an iPhone — screen, sound and input (keyboard, mouse, controller, custom overlay keyboards).

| Folder | What it is | Built by |
| --- | --- | --- |
| `windows-host/` | Windows tray app (C# / .NET 8) — the host | `.github/workflows/windows-host.yml` |
| `android-host/` | Android host (Kotlin) — settings app now, scrcpy-style server later | `.github/workflows/android-host.yml` |
| `ios-viewer/` | iPhone viewer (Swift / SwiftUI) | `.github/workflows/ios-viewer.yml` |
| `windows-viewer/` | PC viewer (C# / .NET 8) — connects to the Windows or Android hosts | `.github/workflows/windows-viewer.yml` |
| `docs/` | Protocol and design notes | — |

The full build plan lives in the "Remote Desktop App – Build Plan" doc. `CONTEXT.md` holds current status for picking up work between sessions.

## Getting the builds

Every push builds all three apps on GitHub's machines (no Mac needed).

1. Open the repo on GitHub → **Actions**.
2. Click the latest green run of the app you want.
3. Download the artifact at the bottom of the run page:
   - `RemoteDesk-unsigned-ipa` → the iPhone app
   - `RemoteDesk-Host-win-x64` → the Windows host `.exe`
   - `RemoteDesk-Android-debug-apk` → the Android `.apk`
   - `RemoteDesk-Viewer-win-x64` → the PC viewer `.exe`

You can also start a build by hand: Actions → pick the workflow → **Run workflow**.

## Installing on the iPhone (Sideloadly)

1. Unzip the artifact to get `RemoteDesk.ipa`.
2. Plug the iPhone into the PC, open Sideloadly, drag the `.ipa` in.
3. Enter your Apple ID and press **Start**.
4. On the iPhone: Settings → General → VPN & Device Management → trust your Apple ID.
5. First time only: Settings → Privacy & Security → **Developer Mode** → on (the phone restarts).

Free Apple ID: the app expires after 7 days — turn on Sideloadly's auto-refresh. Paid account: 1 year.

## Installing on Windows

Unzip and run `RemoteDesk.Host.exe`. It sits in the system tray (bottom right). Right-click it for the menu.

## PC viewer

Unzip `RemoteDesk-Viewer-win-x64` and run `RemoteDesk.Viewer.exe` (keep `ffmpeg.exe` next to it). Hosts on the same network appear in the list. To pair: on the host choose **Pair new device**, select the host in the viewer, click **Pair** and type the 6-digit code. After that, double-click to connect. F11 = fullscreen; the **Keys** menu sends Windows key, Alt+Tab etc. Data lives in `%AppData%\RemoteDeskViewer`.

## Controllers (optional, Windows)

Install the free **ViGEmBus** driver once: https://github.com/nefarius/ViGEmBus/releases (run the `.exe`, restart if asked). A controller paired with the iPhone then appears on the PC as an Xbox controller.

## Installing on Android

1. Copy the `.apk` to the box and open it (allow installs from unknown sources when asked), or from the PC: `adb install app-debug.apk`.
2. Open **Remote Desk Host** → **Start hosting** → allow sound recording and screen capture.
3. **Turn on control** → Accessibility → Remote Desk control → On (once).
4. **Pair new device** → scan the QR code with the iPhone.

Screen capture needs approving on the box each time hosting is started (Android rule); after that it keeps running in the background until stopped.
