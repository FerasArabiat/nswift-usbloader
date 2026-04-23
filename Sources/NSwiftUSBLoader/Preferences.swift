// NSwiftUSBLoader — native macOS port of ns-usbloader.
// Copyright (C) 2026 Feras Arabiat and contributors.
// Licensed under GPL-3.0-or-later. See LICENSE.
//
// Centralized `@AppStorage` keys. Kept deliberately minimal — we don't port
// upstream's preferences plist because this app has no backwards-compat
// pressure and @AppStorage gives us type-safe bindings for free.

import Foundation

enum PreferenceKey {
    static let defaultProtocol = "NSwift.defaultProtocol"
    static let lastInstallFolder = "NSwift.lastInstallFolder"
    static let lastSplitMergeSource = "NSwift.lastSplitMergeSource"
    static let lastSplitMergeDestination = "NSwift.lastSplitMergeDestination"
}
