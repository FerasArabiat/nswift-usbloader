# NSwiftUSBLoader

Native macOS (SwiftUI) port of [ns-usbloader](https://github.com/developersu/ns-usbloader)'s
USB install and NSP split/merge features. Installs NSP files to a Nintendo Switch over
USB using the GoldLeaf and TinFoil/Awoo protocols, and splits/merges NSPs for FAT32
storage.

This is a derivative work of ns-usbloader, originally authored by Dmitry Isaenko
([@developersu](https://github.com/developersu)) and contributors. Upstream and
this port are both licensed under **GPL-3.0-or-later**. See [LICENSE](LICENSE)
and [NOTICE](NOTICE).

All credit for the original protocol work, reverse-engineering, and overall
design belongs to the upstream authors — this repository is a Mac-native
re-implementation, not a replacement for their work. Please star and support
the [upstream project](https://github.com/developersu/ns-usbloader).

### A note on how this port was built

This port was written as a direct, side-by-side conversion of the upstream
Java/JavaFX sources to Swift/SwiftUI, produced with heavy use of
[Claude Code](https://claude.com/claude-code) (Anthropic's CLI coding agent).
The upstream Java files were treated as the protocol ground-truth and ported
module-by-module; every new Swift file carries a GPL-3.0-or-later header and a
"derivative of ns-usbloader" attribution. If you spot a protocol mismatch with
upstream, that is a bug in this port, not a design choice — please open an
issue.

## Status

Early port. Working: USB device discovery + hotplug, TinFoil/Awoo and
GoldLeaf 0.10+ install flows, NSP split / merge. Not yet: notarized release
build, hardware-validated coverage of every firmware revision.

## Requirements

- macOS 14 (Sonoma) or later
- Xcode 15+ / Swift 6 toolchain

## Build

```sh
swift build
swift test
```

If `swift test` reports `no such module 'XCTest'`, your `xcode-select` is
pointing at Command Line Tools rather than a full Xcode install. Either:

```sh
sudo xcode-select -s /Applications/Xcode.app
```

or prefix commands with `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer`.

An Xcode project with USB entitlement and signing will be added when the USB
layer lands.

## Scope

- USB install: **GoldLeaf 0.10+** (VIRT:/ only) and **TinFoil / Awoo** USB modes
- File split / merge for NSPs on FAT32

Out of scope: network install (Awoo HTTP server), RCM payload injection, CLI,
older GoldLeaf versions (0.5 / 0.7 / 0.8).
