// NSwiftUSBLoader — native macOS port of ns-usbloader.
// Copyright (C) 2026 Feras Arabiat and contributors.
// Licensed under GPL-3.0-or-later. See LICENSE.

import Foundation

public enum USBCore {
    public static let nintendoSwitchVendorID: UInt16 = 0x057E
    public static let nintendoSwitchProductID: UInt16 = 0x3000

    /// Convenience predicate for `USBMonitor(filter:)`.
    public static let nintendoSwitchFilter: @Sendable (USBDeviceInfo) -> Bool = { info in
        info.isNintendoSwitch
    }
}
