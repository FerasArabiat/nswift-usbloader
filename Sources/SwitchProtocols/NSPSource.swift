// NSwiftUSBLoader — native macOS port of ns-usbloader.
// Copyright (C) 2026 Feras Arabiat and contributors.
// Licensed under GPL-3.0-or-later. See LICENSE.
//
// NSPSource abstracts "a random-access view of an NSP", regardless of
// whether it's a single .nsp file or a split directory of `00`, `01`, …
// chunks (see NSPUtilities for the format). Protocol code only needs
// `size` and `read(offset:length:)` — the upstream Java code uses
// `NSSplitReader` for the same purpose.

import Foundation
import NSPUtilities

public protocol NSPSource: Sendable {
    var totalSize: Int64 { get }
    /// Read exactly `length` bytes starting at `offset`. Throws if the
    /// request would read past EOF.
    func read(offset: Int64, length: Int) throws -> Data
}

public enum NSPSourceError: Error, Equatable {
    case outOfRange(offset: Int64, length: Int, size: Int64)
    case ioError(String)
    case invalidPath(URL)
}

/// Builds an `NSPSource` from a URL. If the URL is a regular file, returns
/// a `SingleFileNSPSource`. If it's a directory of two-digit chunks, returns
/// a `SplitNSPSource`. Any other shape throws `invalidPath`.
public func makeNSPSource(at url: URL) throws -> any NSPSource {
    var isDir: ObjCBool = false
    guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else {
        throw NSPSourceError.invalidPath(url)
    }
    if isDir.boolValue {
        return try SplitNSPSource(directory: url)
    }
    return try SingleFileNSPSource(file: url)
}

// MARK: - Single file

public final class SingleFileNSPSource: NSPSource, @unchecked Sendable {
    private let handle: FileHandle
    public let totalSize: Int64

    public init(file: URL) throws {
        self.handle = try FileHandle(forReadingFrom: file)
        let attrs = try FileManager.default.attributesOfItem(atPath: file.path)
        self.totalSize = Int64((attrs[.size] as? NSNumber)?.int64Value ?? 0)
    }

    deinit { try? handle.close() }

    public func read(offset: Int64, length: Int) throws -> Data {
        guard offset >= 0, offset + Int64(length) <= totalSize else {
            throw NSPSourceError.outOfRange(offset: offset, length: length, size: totalSize)
        }
        try handle.seek(toOffset: UInt64(offset))
        guard let data = try handle.read(upToCount: length), data.count == length else {
            throw NSPSourceError.ioError("short read at offset \(offset)")
        }
        return data
    }
}

// MARK: - Split directory

/// Reads an NSP split by the `NSPUtilities.NSPSplitter` format:
/// a directory containing chunks named `00`, `01`, … each (except the last)
/// exactly `NSPFormat.chunkSize` bytes. Seek/read is performed across chunk
/// boundaries transparently.
public final class SplitNSPSource: NSPSource, @unchecked Sendable {
    private struct Chunk {
        let url: URL
        let offset: Int64
        let size: Int64
    }

    private let chunks: [Chunk]
    public let totalSize: Int64

    public init(directory: URL) throws {
        let names = try FileManager.default.contentsOfDirectory(atPath: directory.path)
            .filter(NSPFormat.isChunkName)
            .sorted()
        guard !names.isEmpty else {
            throw NSPSourceError.invalidPath(directory)
        }
        var running: Int64 = 0
        var built: [Chunk] = []
        for name in names {
            let url = directory.appendingPathComponent(name)
            let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
            let chunkSize = Int64((attrs[FileAttributeKey.size] as? NSNumber)?.int64Value ?? 0)
            built.append(Chunk(url: url, offset: running, size: chunkSize))
            running += chunkSize
        }
        self.chunks = built
        self.totalSize = running
    }

    public func read(offset: Int64, length: Int) throws -> Data {
        guard offset >= 0, offset + Int64(length) <= totalSize else {
            throw NSPSourceError.outOfRange(offset: offset, length: length, size: totalSize)
        }

        var result = Data(capacity: length)
        var remaining = length
        var cursor = offset

        for chunk in chunks where remaining > 0 {
            let chunkEnd = chunk.offset + chunk.size
            guard cursor < chunkEnd, cursor >= chunk.offset || (cursor < chunk.offset && false) else { continue }
            if cursor >= chunkEnd { continue }

            let localOffset = cursor - chunk.offset
            let available = chunk.size - localOffset
            let toRead = Int(min(Int64(remaining), available))

            let handle = try FileHandle(forReadingFrom: chunk.url)
            defer { try? handle.close() }
            try handle.seek(toOffset: UInt64(localOffset))
            guard let data = try handle.read(upToCount: toRead), data.count == toRead else {
                throw NSPSourceError.ioError("short read in chunk \(chunk.url.lastPathComponent)")
            }
            result.append(data)
            remaining -= toRead
            cursor += Int64(toRead)
        }
        return result
    }
}
