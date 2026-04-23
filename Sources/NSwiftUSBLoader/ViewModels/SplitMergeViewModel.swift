// NSwiftUSBLoader — native macOS port of ns-usbloader.
// Copyright (C) 2026 Feras Arabiat and contributors.
// Licensed under GPL-3.0-or-later. See LICENSE.
//
// Drives the Split / Merge tab. The heavy file I/O runs on a detached task
// (splitter/merger are Sendable value types, safe to move off-actor) and the
// progress callback hops back to the main actor to update `@Published` state.

import Foundation
import SwiftUI
import NSPUtilities

@MainActor
final class SplitMergeViewModel: ObservableObject {

    enum Phase: Equatable {
        case idle
        case working(kind: Kind)
        case completed(URL)
        case failed(String)
    }

    enum Kind: String, Equatable {
        case split = "Splitting"
        case merge = "Merging"
    }

    @Published var sourceURL: URL? {
        didSet { persistURL(sourceURL, key: PreferenceKey.lastSplitMergeSource) }
    }
    @Published var destinationURL: URL? {
        didSet { persistURL(destinationURL, key: PreferenceKey.lastSplitMergeDestination) }
    }
    @Published private(set) var phase: Phase = .idle
    @Published private(set) var progress: NSPProgress?

    private var task: Task<Void, Never>?

    init() {
        // Restore previous URLs (if the user still has access — bookmarks are
        // not required since the app runs unsandboxed under Developer ID).
        let defaults = UserDefaults.standard
        if let path = defaults.string(forKey: PreferenceKey.lastSplitMergeSource) {
            self.sourceURL = URL(fileURLWithPath: path)
        }
        if let path = defaults.string(forKey: PreferenceKey.lastSplitMergeDestination) {
            self.destinationURL = URL(fileURLWithPath: path)
        }
    }

    private func persistURL(_ url: URL?, key: String) {
        let defaults = UserDefaults.standard
        if let url = url {
            defaults.set(url.path, forKey: key)
        } else {
            defaults.removeObject(forKey: key)
        }
    }

    var canSplit: Bool {
        guard case .idle = phase else { return false }
        guard let src = sourceURL, let _ = destinationURL else { return false }
        return !src.hasDirectoryPath
    }

    var canMerge: Bool {
        guard case .idle = phase else { return false }
        guard let src = sourceURL, let _ = destinationURL else { return false }
        return src.hasDirectoryPath
    }

    func split() {
        guard let src = sourceURL, let dest = destinationURL else { return }
        runOperation(kind: .split) { continuation in
            try await NSPSplitter().split(
                sourceFile: src,
                destinationDirectory: dest,
                progress: { continuation.yield($0) }
            )
        }
    }

    func merge() {
        guard let src = sourceURL, let dest = destinationURL else { return }
        runOperation(kind: .merge) { continuation in
            try await NSPMerger().merge(
                splitDirectory: src,
                destinationDirectory: dest,
                progress: { continuation.yield($0) }
            )
        }
    }

    func cancel() {
        task?.cancel()
    }

    /// Bridge off-actor progress callbacks through a Sendable AsyncStream so
    /// the inner closures don't need to re-capture `self` — that trips
    /// Swift 6's concurrent-capture diagnostic.
    private func runOperation(
        kind: Kind,
        _ body: @Sendable @escaping (AsyncStream<NSPProgress>.Continuation) async throws -> URL
    ) {
        phase = .working(kind: kind)
        progress = nil

        let (stream, continuation) = AsyncStream<NSPProgress>.makeStream()
        let consumer = Task { @MainActor [weak self] in
            for await p in stream {
                self?.progress = p
            }
        }

        task = Task { [weak self] in
            do {
                let result = try await body(continuation)
                continuation.finish()
                _ = await consumer.value
                await MainActor.run { self?.phase = .completed(result) }
            } catch {
                continuation.finish()
                _ = await consumer.value
                await MainActor.run {
                    if error is CancellationError {
                        self?.phase = .idle
                    } else {
                        self?.phase = .failed("\(error)")
                    }
                }
            }
        }
    }
}
