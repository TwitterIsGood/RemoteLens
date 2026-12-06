# RemoteLens（远岚）

![RemoteLens](assets/readme/hero.png)

RemoteLens is an iOS, iPadOS and macOS client and server for Apple Screen Sharing, built on top of
[Open Screen Sharing](https://github.com/nekohasekai/open-screen-sharing). The interface is
Chinese-first, while keeping the upstream layout and interaction model.

RemoteLens 是 [Open Screen Sharing](https://github.com/nekohasekai/open-screen-sharing) 的分支，
面向 iOS / iPadOS / macOS，默认中文界面，保留上游的 UI 与操作方式，并针对 Apple VNC
高性能模式做了大量实际使用中的修正。

## Highlights

- **Apple VNC high performance** — HEVC video and AAC-ELD audio over the private UDP media
  protocol used by macOS Screen Sharing, including virtual displays that match the client window.
- **Full-bleed rotation** — the remote picture follows the device orientation; a portrait phone
  gets a portrait virtual display instead of a letterboxed landscape picture.
- **Floating toolbar** — a draggable tether ball that tucks into the screen edge without clipping
  its chevron.
- **Connection QR codes** — export and import computers (optionally with the password) through a
  `remotelens://` link.
- **Diagnostics export** — a one-tap archive with session state, capabilities and the media log.
- **Resilient local database** — automatic reconnect and reopen for transient SQLite I/O errors.
- **VPN detection** — when a system proxy blocks the UDP media stream and high performance falls
  back to standard pictures, the app explains why and offers a retry.

## Requirements

- Xcode 27 (Swift 6, iOS 15+ / macOS 14+)
- Go 1.26+ (to build the Apple library)

## Building

```sh
# Build Frameworks/Libsharing.xcframework (not committed)
make lib

# Build the app
xcodebuild -project OpenScreenSharing.xcodeproj -scheme OpenScreenSharing \
  -configuration Debug -destination 'generic/platform=iOS' \
  -skipMacroValidation build
```

`-skipMacroValidation` is required for the Swift macro packages used by the project.

Before signing, set your own Team and bundle identifier. The checked-in value
`com.example.remotelens` is a placeholder; `DEVELOPMENT_TEAM` is intentionally empty.

## High performance and networks

High performance picture and sound use a separate **UDP** media stream. TCP port forwarding is not
enough: both the video and audio UDP ports announced by the server must reach the client, and the
client's source ports must be preserved. A VPN or proxy that answers with fake IPs (for example a
Clash-style TUN interface using `198.18.0.0/15`) will silently block the stream. Turn it off, or
route the computer directly and allow UDP, then use **Retry High Performance** in the app.

## License

Distributed under the GNU General Public License v3.0, the same license as the upstream project.
See [LICENSE](LICENSE) for the full text and the upstream copyright notice.
