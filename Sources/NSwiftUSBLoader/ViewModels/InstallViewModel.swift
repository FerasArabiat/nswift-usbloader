// NSwiftUSBLoader — native macOS port of ns-usbloader.
// Copyright (C) 2026 Feras Arabiat and contributors.
// Licensed under GPL-3.0-or-later. See LICENSE.
//
// Drives the Install tab: a USBMonitor populates a list of attached Switches,
// the user picks NSPs + a protocol, and the view model runs the selected
// installer against the claimed device. All user-facing state is published on
// the main actor; the actual USB work runs on detached tasks since the
// installer actors + pipe I/O don't need main-thread isolation.

import Foundation
import SwiftUI
import USBCore
import SwitchProtocols

@MainActor
final class InstallViewModel: ObservableObject {

    enum InstallProtocol: String, CaseIterable, Identifiable {
        case tinfoil = "TinFoil / Awoo"
        case goldleaf = "GoldLeaf 0.10+"
        var id: String { rawValue }
    }

    enum Phase: Equatable {
        case idle
        case installing
        case completed
        case failed(String)
    }

    @Published private(set) var devices: [USBDeviceInfo] = []
    @Published var selectedDeviceID: UInt32?
    @Published private(set) var files: [URL] = []
    @Published var selectedProtocol: InstallProtocol {
        didSet {
            UserDefaults.standard.set(selectedProtocol.rawValue, forKey: PreferenceKey.defaultProtocol)
        }
    }
    @Published private(set) var phase: Phase = .idle
    @Published private(set) var progress: TransferProgress?

    init() {
        let stored = UserDefaults.standard.string(forKey: PreferenceKey.defaultProtocol)
        self.selectedProtocol = stored.flatMap(InstallProtocol.init(rawValue:)) ?? .tinfoil
    }

    private var monitor: USBMonitor?
    private var monitorTask: Task<Void, Never>?
    private var installTask: Task<Void, Never>?

    var canInstall: Bool {
        selectedDeviceID != nil && !files.isEmpty && phase != .installing
    }

    /// Begin observing attached Switches. Safe to call repeatedly; only the
    /// first call arms the monitor.
    func startMonitoring() {
        guard monitor == nil else { return }
        let m = USBMonitor(filter: USBCore.nintendoSwitchFilter)
        self.monitor = m
        let stream = m.events()
        monitorTask = Task { @MainActor [weak self] in
            for await event in stream {
                self?.apply(event: event)
            }
        }
    }

    func stopMonitoring() {
        monitor?.stop()
        monitor = nil
        monitorTask?.cancel()
        monitorTask = nil
        devices = []
        selectedDeviceID = nil
    }

    /// Extensions we'll forward to the Switch. TinFoil + GoldLeaf stream raw
    /// bytes — the console handles decompression and format parsing — so
    /// accepting compressed / cartridge variants is just a matter of not
    /// filtering them out here.
    static let acceptedExtensions: Set<String> = ["nsp", "nsz", "xci", "xcz"]

    func setFiles(_ urls: [URL]) {
        files = urls.filter {
            Self.acceptedExtensions.contains($0.pathExtension.lowercased()) || $0.hasDirectoryPath
        }
    }

    func clearFiles() {
        files = []
    }

    func install() {
        guard let locationID = selectedDeviceID, !files.isEmpty else { return }
        guard phase != .installing else { return }

        phase = .installing
        progress = nil

        let fileURLs = files
        let proto = selectedProtocol

        // Bridge the off-actor installer's progress callbacks back onto the
        // main actor via a stream. Using a stream (rather than nested Tasks
        // that re-capture `self`) sidesteps Swift 6's ban on re-capturing a
        // weakly-captured var in a concurrent child closure.
        let (progressStream, progressContinuation) = AsyncStream<TransferProgress>.makeStream()

        let consumer = Task { @MainActor [weak self] in
            for await p in progressStream {
                self?.progress = p
            }
        }

        installTask = Task { [weak self] in
            let result = await Self.runInstall(
                locationID: locationID,
                files: fileURLs,
                proto: proto,
                progress: { progressContinuation.yield($0) }
            )
            progressContinuation.finish()
            _ = await consumer.value
            await MainActor.run {
                guard let self = self else { return }
                switch result {
                case .success:
                    self.phase = .completed
                case .failure(let error):
                    if error is CancellationError {
                        self.phase = .idle
                    } else {
                        self.phase = .failed("\(error)")
                    }
                }
            }
        }
    }

    func cancel() {
        installTask?.cancel()
    }

    // MARK: - Private

    private func apply(event: USBEvent) {
        switch event {
        case .attached(let info):
            if !devices.contains(where: { $0.locationID == info.locationID }) {
                devices.append(info)
            }
            if selectedDeviceID == nil {
                selectedDeviceID = info.locationID
            }
        case .detached(let locationID):
            devices.removeAll { $0.locationID == locationID }
            if selectedDeviceID == locationID {
                selectedDeviceID = devices.first?.locationID
            }
        }
    }

    /// Runs the install off-actor so USB I/O doesn't block the main queue.
    /// Returns Result so the caller can branch on completion/failure without
    /// a second throwing context.
    private static func runInstall(
        locationID: UInt32,
        files: [URL],
        proto: InstallProtocol,
        progress: @Sendable @escaping (TransferProgress) -> Void
    ) async -> Result<Void, Error> {
        do {
            let device = try USBDevice.open(locationID: locationID)
            defer { device.close() }

            let sources: [(name: String, source: any NSPSource)] = try files.map {
                (name: $0.lastPathComponent, source: try makeNSPSource(at: $0))
            }

            // Without this handler, cancellation can only take effect at the
            // installer's `Task.checkCancellation()` points — meaning a blocked
            // `ReadPipeTO` would sit for up to its 1 s timeout before noticing.
            // Aborting the pipes makes cancel feel instant.
            try await withTaskCancellationHandler {
                switch proto {
                case .tinfoil:
                    let installer = TinFoilInstaller(transport: device, files: sources, progress: progress)
                    _ = try await installer.run()
                case .goldleaf:
                    let installer = GoldLeafV010Installer(transport: device, files: sources, progress: progress)
                    _ = try await installer.run()
                }
            } onCancel: {
                device.abortPipes()
            }
            return .success(())
        } catch {
            return .failure(error)
        }
    }
}
