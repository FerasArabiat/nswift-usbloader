// NSwiftUSBLoader — native macOS port of ns-usbloader.
// Copyright (C) 2026 Feras Arabiat and contributors.
// Licensed under GPL-3.0-or-later. See LICENSE.

import SwiftUI
import UniformTypeIdentifiers
import USBCore
import SwitchProtocols

struct InstallView: View {
    @StateObject private var vm = InstallViewModel()
    @State private var showingFileImporter = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            deviceSection
            Divider()
            filesSection
            Divider()
            protocolSection
            Spacer()
            statusSection
            controlBar
        }
        .padding(20)
        .onAppear { vm.startMonitoring() }
        .onDisappear { vm.stopMonitoring() }
        .fileImporter(
            isPresented: $showingFileImporter,
            allowedContentTypes: nspContentTypes,
            allowsMultipleSelection: true
        ) { result in
            if case .success(let urls) = result {
                vm.setFiles(urls)
            }
        }
        // Drag .nsp files directly onto the window. Providers resolve
        // asynchronously so we collect completed URLs on the main actor.
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in
            loadDroppedURLs(providers) { urls in
                vm.setFiles(urls)
            }
            return true
        }
    }

    // MARK: - Sections

    private var deviceSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Device").font(.headline)
                Spacer()
                if vm.devices.isEmpty {
                    Text("No Switch detected")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            if vm.devices.isEmpty {
                Text("Plug in your Switch with GoldLeaf or Tinfoil running in USB mode.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Picker("", selection: Binding(
                    get: { vm.selectedDeviceID ?? vm.devices.first?.locationID ?? 0 },
                    set: { vm.selectedDeviceID = $0 }
                )) {
                    ForEach(vm.devices, id: \.locationID) { device in
                        Text(deviceLabel(device)).tag(device.locationID)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
            }
        }
    }

    private var filesSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Files").font(.headline)
                Spacer()
                Button("Choose files…") { showingFileImporter = true }
                if !vm.files.isEmpty {
                    Button("Clear") { vm.clearFiles() }
                }
            }
            if vm.files.isEmpty {
                Text("No files selected.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                List(vm.files, id: \.self) { url in
                    Text(url.lastPathComponent).font(.system(.body, design: .monospaced))
                }
                .frame(minHeight: 80, maxHeight: 140)
                .listStyle(.bordered(alternatesRowBackgrounds: true))
            }
        }
    }

    private var protocolSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Protocol").font(.headline)
            Picker("", selection: $vm.selectedProtocol) {
                ForEach(InstallViewModel.InstallProtocol.allCases) { proto in
                    Text(proto.rawValue).tag(proto)
                }
            }
            .labelsHidden()
            .pickerStyle(.segmented)
        }
    }

    @ViewBuilder
    private var statusSection: some View {
        switch vm.phase {
        case .idle:
            EmptyView()
        case .installing:
            VStack(alignment: .leading, spacing: 4) {
                if let p = vm.progress {
                    Text("Sending \(p.fileName)").font(.caption)
                    ProgressView(value: p.fraction)
                    Text(formatted(bytes: p.completedBytes, of: p.totalBytes))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ProgressView().progressViewStyle(.linear)
                }
            }
        case .completed:
            Label("Install completed.", systemImage: "checkmark.circle.fill")
                .foregroundStyle(.green)
        case .failed(let message):
            Label(message, systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.red)
        }
    }

    private var controlBar: some View {
        HStack {
            Spacer()
            if case .installing = vm.phase {
                Button("Cancel", role: .destructive) { vm.cancel() }
                    .keyboardShortcut(.cancelAction)
            } else {
                Button("Install") { vm.install() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!vm.canInstall)
            }
        }
    }

    // MARK: - Helpers

    private var nspContentTypes: [UTType] {
        // None of these extensions have registered UTTypes; build them from the
        // filename extensions so the open panel filters to what the VM accepts.
        let types = InstallViewModel.acceptedExtensions.compactMap { UTType(filenameExtension: $0) }
        return types.isEmpty ? [.data] : types
    }

    private func deviceLabel(_ info: USBDeviceInfo) -> String {
        let name = info.productName ?? "USB Device"
        let loc = String(format: "%08X", info.locationID)
        if let serial = info.serialNumber { return "\(name) (SN \(serial), loc \(loc))" }
        return "\(name) (loc \(loc))"
    }

    private func formatted(bytes completed: Int64, of total: Int64) -> String {
        let bcf = ByteCountFormatter()
        bcf.countStyle = .binary
        return "\(bcf.string(fromByteCount: completed)) / \(bcf.string(fromByteCount: total))"
    }

    /// Bridge `NSItemProvider` → `URL` for dropped file providers. Each
    /// provider resolves asynchronously on an arbitrary queue; we serialize
    /// appends through a lock-protected box and hand the accumulated URLs to
    /// the caller on the main actor.
    private func loadDroppedURLs(_ providers: [NSItemProvider],
                                 completion: @escaping @MainActor ([URL]) -> Void) {
        let box = URLAccumulator()
        let group = DispatchGroup()
        for provider in providers {
            group.enter()
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                if let url = url { box.append(url) }
                group.leave()
            }
        }
        group.notify(queue: .main) {
            completion(box.snapshot())
        }
    }
}

/// Thread-safe accumulator for concurrently-resolving drop providers.
private final class URLAccumulator: @unchecked Sendable {
    private let lock = NSLock()
    private var urls: [URL] = []
    func append(_ url: URL) {
        lock.lock(); defer { lock.unlock() }
        urls.append(url)
    }
    func snapshot() -> [URL] {
        lock.lock(); defer { lock.unlock() }
        return urls
    }
}
