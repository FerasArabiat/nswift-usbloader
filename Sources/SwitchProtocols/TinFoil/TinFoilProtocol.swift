// NSwiftUSBLoader — native macOS port of ns-usbloader.
// Copyright (C) 2026 Feras Arabiat and contributors.
// Licensed under GPL-3.0-or-later. See LICENSE.
//
// On-wire constants for the TinFoil / Awoo USB installer protocol.
// Values match upstream ns-usbloader `com/usb/TinFoil.java` exactly —
// don't change without verifying against a device.

import Foundation

public enum TinFoilProtocol {
    /// Handshake magic sent by the PC to announce a transfer.
    public static let tul0 = Data("TUL0".utf8)
    /// Command frame magic sent by the console.
    public static let tuc0 = Data("TUC0".utf8)

    /// Fixed 12-byte "standard reply" the PC prepends when answering a file
    /// range request: `"TUC0" | CMD_TYPE_RESPONSE=1 (LE i32) | 1 (LE i32)`.
    public static let standardReply = Data([
        0x54, 0x55, 0x43, 0x30,    // 'TUC0'
        0x01, 0x00, 0x00, 0x00,    // CMD_TYPE_RESPONSE = 1 (LE)
        0x01, 0x00, 0x00, 0x00,    //                   + 1 (LE)
    ])

    public static let eightZeroBytes = Data(count: 8)
    public static let twelveZeroBytes = Data(count: 12)

    /// Maximum bulk read buffer size used for command framing. Could be as
    /// small as 32 bytes; upstream uses 512 to avoid libusb OVERFLOW.
    public static let readBufferSize = 512

    /// Chunk size used when streaming file contents back to the console.
    /// Matches upstream's `CHUNK_SIZE = 0x800000` (8 MiB).
    public static let fileChunkSize = 0x00800000

    /// Per-transfer timeouts, in seconds, matching upstream's libusb values.
    public static let writeTimeout: TimeInterval = 5.050
    public static let readTimeout: TimeInterval = 1.000

    public enum Command: UInt8 {
        case exit = 0x00
        case fileRangeDefault = 0x01
        case fileRangeAlternative = 0x02
    }
}

public enum TinFoilError: Error, Equatable {
    case deviceSentShortHeader(Int)
    case unknownFile(String)
    case rangeOutOfFile(fileName: String, size: Int64, offset: Int64, requested: Int64)
    case fileReadFailed(String)
}
