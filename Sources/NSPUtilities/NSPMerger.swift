// NSwiftUSBLoader — native macOS port of ns-usbloader.
// Copyright (C) 2026 Feras Arabiat and contributors.
// Licensed under GPL-3.0-or-later. See LICENSE.

import Foundation

public struct NSPMerger: Sendable {
    public init() {}

    /// Merge a split directory (produced by `NSPSplitter` or any tool using
    /// the same `00`/`01`/… convention) back into a single file.
    ///
    /// The result is written into `destinationDirectory` as
    /// `!_<splitDirName>` (with `!_<n>_<splitDirName>` fallback).
    /// Returns the URL of the merged file.
    public func merge(
        splitDirectory: URL,
        destinationDirectory: URL,
        progress: ((NSPProgress) -> Void)? = nil
    ) async throws -> URL {
        let fm = FileManager.default

        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: splitDirectory.path, isDirectory: &isDir), isDir.boolValue else {
            throw NSPUtilityError.notADirectory(splitDirectory)
        }

        let chunkNames = try fm.contentsOfDirectory(atPath: splitDirectory.path)
            .filter(NSPFormat.isChunkName)
            .sorted()
        guard !chunkNames.isEmpty else {
            throw NSPUtilityError.noChunksFound(splitDirectory)
        }

        var totalBytes: Int64 = 0
        for name in chunkNames {
            totalBytes += try Int64(fileSize(of: splitDirectory.appendingPathComponent(name)))
        }

        let resultURL = try createUniqueOutputFile(
            for: splitDirectory.lastPathComponent,
            in: destinationDirectory
        )

        do {
            try await writeMerged(
                chunks: chunkNames.map { splitDirectory.appendingPathComponent($0) },
                into: resultURL,
                totalBytes: totalBytes,
                progress: progress
            )
            let finalSize = try Int64(fileSize(of: resultURL))
            if finalSize != totalBytes {
                throw NSPUtilityError.sizeMismatch(expected: totalBytes, actual: finalSize)
            }
            return resultURL
        } catch {
            try? fm.removeItem(at: resultURL)
            throw error
        }
    }

    private func writeMerged(
        chunks: [URL],
        into output: URL,
        totalBytes: Int64,
        progress: ((NSPProgress) -> Void)?
    ) async throws {
        guard FileManager.default.createFile(atPath: output.path, contents: nil) else {
            throw NSPUtilityError.destinationNotWritable(output)
        }
        let writer = try FileHandle(forWritingTo: output)
        defer { try? writer.close() }

        var completed: Int64 = 0
        progress?(NSPProgress(totalBytes: totalBytes, completedBytes: 0))

        for chunk in chunks {
            try Task.checkCancellation()
            let reader = try FileHandle(forReadingFrom: chunk)
            defer { try? reader.close() }

            while true {
                try Task.checkCancellation()
                guard let data = try reader.read(upToCount: NSPFormat.ioBufferSize), !data.isEmpty else {
                    break
                }
                try writer.write(contentsOf: data)
                completed += Int64(data.count)
                progress?(NSPProgress(totalBytes: totalBytes, completedBytes: completed))
            }
        }
        try writer.close()
    }

    private func createUniqueOutputFile(for splitDirName: String, in parent: URL) throws -> URL {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: parent.path, isDirectory: &isDir), isDir.boolValue else {
            throw NSPUtilityError.destinationNotWritable(parent)
        }

        let base = parent.appendingPathComponent("\(NSPFormat.resultPrefix)\(splitDirName)")
        if !fm.fileExists(atPath: base.path) {
            return base
        }
        for i in 0..<50 {
            let candidate = parent.appendingPathComponent("\(NSPFormat.resultPrefix)\(i)_\(splitDirName)")
            if !fm.fileExists(atPath: candidate.path) {
                return candidate
            }
        }
        throw NSPUtilityError.cannotCreateUniqueOutput(base)
    }
}
