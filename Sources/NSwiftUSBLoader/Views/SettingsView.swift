// NSwiftUSBLoader — native macOS port of ns-usbloader.
// Copyright (C) 2026 Feras Arabiat and contributors.
// Licensed under GPL-3.0-or-later. See LICENSE.

import SwiftUI

struct SettingsView: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("About").font(.headline)
            Text("NSwiftUSBLoader — a native macOS port of ns-usbloader.")
            Text("Licensed under GPL-3.0-or-later. See the repository LICENSE file for the full text.")
                .font(.caption)
                .foregroundStyle(.secondary)
            Text("Upstream: https://github.com/developersu/ns-usbloader")
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
        }
        .padding(20)
    }
}
