// NSwiftUSBLoader — native macOS port of ns-usbloader.
// Copyright (C) 2026 Feras Arabiat and contributors.
// Licensed under GPL-3.0-or-later. See LICENSE.

import SwiftUI
import UniformTypeIdentifiers
import NSPUtilities

struct SplitMergeView: View {
    @StateObject private var vm = SplitMergeViewModel()
    @State private var showingSourcePicker = false
    @State private var showingDestinationPicker = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            sourceSection
            destinationSection
            Spacer()
            statusSection
            controlBar
        }
        .padding(20)
        .fileImporter(
            isPresented: $showingSourcePicker,
            allowedContentTypes: [.data, .folder],
            allowsMultipleSelection: false
        ) { result in
            if case .success(let urls) = result, let url = urls.first {
                vm.sourceURL = url
            }
        }
        .fileImporter(
            isPresented: $showingDestinationPicker,
            allowedContentTypes: [.folder],
            allowsMultipleSelection: false
        ) { result in
            if case .success(let urls) = result, let url = urls.first {
                vm.destinationURL = url
            }
        }
    }

    private var sourceSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Source").font(.headline)
                Spacer()
                Button("Choose…") { showingSourcePicker = true }
            }
            Text(vm.sourceURL?.path ?? "Pick an NSP file (to split) or a split directory (to merge).")
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .truncationMode(.middle)
        }
    }

    private var destinationSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Destination folder").font(.headline)
                Spacer()
                Button("Choose…") { showingDestinationPicker = true }
            }
            Text(vm.destinationURL?.path ?? "Pick where to put the output.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .truncationMode(.middle)
        }
    }

    @ViewBuilder
    private var statusSection: some View {
        switch vm.phase {
        case .idle:
            EmptyView()
        case .working(let kind):
            VStack(alignment: .leading, spacing: 4) {
                Text(kind.rawValue + "…").font(.caption)
                if let p = vm.progress {
                    ProgressView(value: p.fraction)
                    Text(formatted(bytes: p.completedBytes, of: p.totalBytes))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ProgressView().progressViewStyle(.linear)
                }
            }
        case .completed(let url):
            Label("Finished: \(url.lastPathComponent)", systemImage: "checkmark.circle.fill")
                .foregroundStyle(.green)
                .lineLimit(1)
                .truncationMode(.middle)
        case .failed(let message):
            Label(message, systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.red)
        }
    }

    private var controlBar: some View {
        HStack {
            Spacer()
            if case .working = vm.phase {
                Button("Cancel", role: .destructive) { vm.cancel() }
                    .keyboardShortcut(.cancelAction)
            } else {
                Button("Split") { vm.split() }.disabled(!vm.canSplit)
                Button("Merge") { vm.merge() }.disabled(!vm.canMerge)
                    .keyboardShortcut(.defaultAction)
            }
        }
    }

    private func formatted(bytes completed: Int64, of total: Int64) -> String {
        let bcf = ByteCountFormatter()
        bcf.countStyle = .binary
        return "\(bcf.string(fromByteCount: completed)) / \(bcf.string(fromByteCount: total))"
    }
}
