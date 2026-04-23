// NSwiftUSBLoader — native macOS port of ns-usbloader.
// Copyright (C) 2026 Feras Arabiat and contributors.
// Licensed under GPL-3.0-or-later. See LICENSE.

import SwiftUI

struct ContentView: View {
    var body: some View {
        TabView {
            InstallView()
                .tabItem { Label("Install", systemImage: "arrow.up.doc") }
            SplitMergeView()
                .tabItem { Label("Split / Merge", systemImage: "square.split.2x1") }
            SettingsView()
                .tabItem { Label("Settings", systemImage: "gear") }
        }
        .frame(minWidth: 640, minHeight: 420)
    }
}
