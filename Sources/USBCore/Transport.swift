// NSwiftUSBLoader — native macOS port of ns-usbloader.
// Copyright (C) 2026 Feras Arabiat and contributors.
// Licensed under GPL-3.0-or-later. See LICENSE.
//
// Narrow abstraction between protocol code (TinFoil, GoldLeaf) and the
// underlying bulk I/O channel. Lives in USBCore so the real IOUSBHost-backed
// `USBDevice` can conform directly; the in-memory scripted fake used by tests
// lives in SwitchProtocols/Testing. Only bulk-IN reads and bulk-OUT writes
// with per-call timeouts — framing is entirely the protocol layer's job.

import Foundation

public protocol Transport: Sendable {
    /// Write exactly `data.count` bytes to the OUT endpoint as a single bulk
    /// transfer (matches upstream's `LibUsb.bulkTransfer`). On timeout throws
    /// `USBError.transferTimeout` so callers can retry.
    func write(_ data: Data, timeout: TimeInterval) async throws

    /// Read up to `maxBytes` from the IN endpoint in a single bulk transfer.
    /// Returns exactly what the device sent (may be shorter than `maxBytes`).
    /// On timeout throws `USBError.transferTimeout` so callers can retry.
    func read(maxBytes: Int, timeout: TimeInterval) async throws -> Data
}
