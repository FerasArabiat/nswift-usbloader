// NSwiftUSBLoader — native macOS port of ns-usbloader.
// Copyright (C) 2026 Feras Arabiat and contributors.
// Licensed under GPL-3.0-or-later. See LICENSE.

import Foundation

/// Immutable identity/metadata for a connected USB device.
///
/// `locationID` is the stable IOKit identifier used to disambiguate between
/// multiple devices with the same VID/PID. Serial number is optional — not
/// all devices expose one, and the Switch in particular reports one only in
/// certain modes.
public struct USBDeviceInfo: Sendable, Hashable, Identifiable {
    public let locationID: UInt32
    public let vendorID: UInt16
    public let productID: UInt16
    public let serialNumber: String?
    public let productName: String?
    public let vendorName: String?

    public var id: UInt32 { locationID }

    public init(
        locationID: UInt32,
        vendorID: UInt16,
        productID: UInt16,
        serialNumber: String?,
        productName: String?,
        vendorName: String?
    ) {
        self.locationID = locationID
        self.vendorID = vendorID
        self.productID = productID
        self.serialNumber = serialNumber
        self.productName = productName
        self.vendorName = vendorName
    }

    public var isNintendoSwitch: Bool {
        vendorID == USBCore.nintendoSwitchVendorID && productID == USBCore.nintendoSwitchProductID
    }
}

public enum USBEvent: Sendable {
    case attached(USBDeviceInfo)
    case detached(locationID: UInt32)
}
