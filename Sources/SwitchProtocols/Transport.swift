// NSwiftUSBLoader — native macOS port of ns-usbloader.
// Copyright (C) 2026 Feras Arabiat and contributors.
// Licensed under GPL-3.0-or-later. See LICENSE.
//
// `Transport` itself lives in USBCore so the real device implementation can
// conform without a cross-module adapter. This file re-exports USBCore (so
// protocol code keeps a single import) and defines transfer progress events,
// which are protocol-layer concerns and don't belong in USBCore.

@_exported import USBCore
import Foundation

public struct TransferProgress: Sendable, Equatable {
    public let fileName: String
    public let totalBytes: Int64
    public let completedBytes: Int64

    public var fraction: Double {
        totalBytes > 0 ? Double(completedBytes) / Double(totalBytes) : 0
    }

    public init(fileName: String, totalBytes: Int64, completedBytes: Int64) {
        self.fileName = fileName
        self.totalBytes = totalBytes
        self.completedBytes = completedBytes
    }
}
