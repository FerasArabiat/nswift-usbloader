// NSwiftUSBLoader — native macOS port of ns-usbloader.
// Copyright (C) 2026 Feras Arabiat and contributors.
// Licensed under GPL-3.0-or-later. See LICENSE.

import Foundation

public enum USBError: Error, Sendable, Equatable {
    case ioKitFailure(kern_return_t, String)
    case deviceNotFound
    case deviceUnavailable
    case interfaceNotFound
    case endpointNotFound
    case transferFailed(Int32)
    case transferTimeout
    case transferCancelled
    case shortTransfer(expected: Int, actual: Int)
    case notOpen
}
