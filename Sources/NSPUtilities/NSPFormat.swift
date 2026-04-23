// NSwiftUSBLoader — native macOS port of ns-usbloader.
// Copyright (C) 2026 Feras Arabiat and contributors.
// Licensed under GPL-3.0-or-later. See LICENSE.
//
// NSP FAT32 split format — matches ns-usbloader upstream exactly:
//   - Split output is a *directory* named "!_<originalName>".
//   - Inside, chunks are named "00", "01", … (two-digit, zero-padded).
//   - Each chunk is 0xFFFF_0000 bytes (4 GiB − 64 KiB); the last chunk is partial.

import Foundation

public enum NSPFormat {
    /// Bytes per chunk file (matches upstream `1024 * 4194240 == 0xFFFF_0000`).
    public static let chunkSize: Int64 = 0xFFFF_0000

    /// Read buffer used when streaming. Chosen to balance syscall overhead
    /// against memory; not part of the on-disk format.
    static let ioBufferSize: Int = 1 << 20 // 1 MiB

    /// Prefix upstream prepends to split folder / merged file names.
    public static let resultPrefix = "!_"

    /// Filename regex for chunk files: exactly two ASCII digits.
    public static func isChunkName(_ name: String) -> Bool {
        guard name.count == 2 else { return false }
        return name.allSatisfy { $0.isASCII && $0.isNumber }
    }

    public static func chunkName(index: Int) -> String {
        String(format: "%02d", index)
    }
}

public struct NSPProgress: Sendable, Equatable {
    public let totalBytes: Int64
    public let completedBytes: Int64
    public var fraction: Double {
        totalBytes > 0 ? Double(completedBytes) / Double(totalBytes) : 0
    }
}

public enum NSPUtilityError: Error, Equatable {
    case sourceNotFound(URL)
    case sourceNotReadable(URL)
    case destinationNotWritable(URL)
    case cannotCreateUniqueOutput(URL)
    case noChunksFound(URL)
    case sizeMismatch(expected: Int64, actual: Int64)
    case notADirectory(URL)
    case notARegularFile(URL)
}
