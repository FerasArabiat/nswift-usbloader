# NSwiftUSBLoader — project notes for Claude

Native Swift/SwiftUI macOS port of [developersu/ns-usbloader](https://github.com/developersu/ns-usbloader) (Java/JavaFX). Upstream is GPL-3.0; this port is GPL-3.0-or-later. Retain copyright + "modified from" attribution on every new file.

## Scope

In:
- USB install: **GoldLeaf 0.10+** (VIRT:/ only) and **TinFoil / Awoo** USB
- File split / merge for NSP on FAT32
- macOS 14+, SwiftUI, IOKit, Developer ID distribution (unsandboxed)

Out (do not add without asking):
- Network install / HTTP server, RCM payload injection, CLI
- Older GoldLeaf (0.5 / 0.7 / 0.8) — explicitly cut by user
- App Store / sandbox entitlements, CI

## Layout

SwiftPM workspace — no `.xcodeproj`.

```
Sources/
  USBCore/          IOKit (IOUSBLib legacy) wrappers. Only module importing IOKit.
    Transport.swift       protocol Transport { write/read with timeout }
    USBDevice.swift       final class : Transport, @unchecked Sendable
    USBMonitor.swift      hotplug via IOServiceAddMatchingNotification
    USBError.swift, USBDeviceInfo.swift
  SwitchProtocols/  Pure-Swift protocol logic, no IOKit. @_exported import USBCore.
    TinFoil*, GoldLeaf*, NSPSource, ScriptedTransport (test fake)
  NSPUtilities/     NSPSplitter, NSPMerger (pure file I/O)
  NSwiftUSBLoader/  SwiftUI app target
    NSwiftUSBLoaderApp.swift (AppDelegate flips activation policy)
    ContentView.swift (TabView)
    Views/, ViewModels/, Preferences.swift
Tests/
  USBCoreTests, SwitchProtocolsTests, NSPUtilitiesTests
reference/          upstream Java checkout for side-by-side protocol porting
```

## Build / run

- `swift build` — full build
- `swift test` — runs all tests, should stay green
- `swift run NSwiftUSBLoader` — launches the app. SwiftPM bare executables get no activation policy; `AppDelegate.applicationDidFinishLaunching` calls `NSApp.setActivationPolicy(.regular)` + `activate(ignoringOtherApps:)` so the window shows.

## Hard-won gotchas

- **IOUSBLib over IOUSBHost.** IOUSBHost bridges poorly to Swift. Legacy IOUSBLib has `ReadPipeTO`/`WritePipeTO`/`AbortPipe` that map 1:1 to the async `Transport` with cancellation. Call through the double-pointer function tables (`iface.pointee!.pointee.WritePipeTO(...)`).
- **CFUUID macros are unavailable in Swift.** `kIOCFPlugInInterfaceID`, `kIOUSBDeviceInterfaceID500`, etc. Reconstruct via `CFUUIDCreateWithBytes` with the byte sequences from the C headers. Store as computed vars on `USBUUID` (CFUUID isn't Sendable, so `static let` is rejected).
- **`kIOUSBTransactionTimeout` is unavailable.** Hardcode `IOReturn(bitPattern: 0xE0004051)`.
- **Swift 6 + nested `[weak self]` concurrent captures.** `Task { [weak self] { Task { @MainActor [weak self] } }` trips "reference to captured var 'self' in concurrently-executing code". Pattern: bridge progress via `AsyncStream.makeStream()` — outer task's progress closure captures only the `Continuation`; a separate `consumer` Task on `@MainActor` iterates the stream with its own `[weak self]`. See `InstallViewModel.install()` and `SplitMergeViewModel.runOperation`.
- **Snappy cancellation.** `withTaskCancellationHandler { ... } onCancel: { device.abortPipes() }` — without this, a blocked `ReadPipeTO` sits for up to its 1 s timeout before honoring cancellation. `abortPipes()` must be safe to call from any thread (documented in `USBDevice`: iface is only set in init, only nilled in `closeOnQueue`).
- **Concurrent provider callbacks.** `NSItemProvider.loadObject` fires on an arbitrary queue. Don't mutate a captured `var` — use a `@unchecked Sendable` class with `NSLock` (see `URLAccumulator` in InstallView).
- **Unsandboxed + Developer ID.** No security-scoped bookmarks — persist plain `url.path` strings. Entitlements plan is `com.apple.security.device.usb` *if* we ever revisit sandboxing.

## Conventions

- `Transport` lives in `USBCore` so `USBDevice` conforms directly; `SwitchProtocols/Transport.swift` re-exports + defines `TransferProgress`.
- View models are `@MainActor`. USB/file work runs on detached tasks; progress hops back via AsyncStream.
- Accepted install extensions: `nsp`, `nsz`, `xci`, `xcz`. Switch handles decompression — the protocol layer is format-agnostic. Source of truth: `InstallViewModel.acceptedExtensions`. If extending, also update `nspContentTypes` in `InstallView.swift`.
- Preference keys centralized in `Preferences.swift` (`PreferenceKey` enum). Persist via `@Published ... didSet` + `UserDefaults`.
- Byte-level protocol behavior must match upstream exactly. When porting, keep `reference/` open side-by-side.
- GPL-3.0-or-later header on every new Swift file.

## Verification before claiming done

- `swift build` clean
- `swift test` green (there are fixture-backed protocol tests — don't skip them)
- For UI changes: actually `swift run` and look. Type-check isn't UI correctness.
- Hardware smoke test (manual) is out-of-band; don't claim a protocol works without it.
