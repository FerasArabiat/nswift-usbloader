// NSwiftUSBLoader — native macOS port of ns-usbloader.
// Copyright (C) 2026 Feras Arabiat and contributors.
// Licensed under GPL-3.0-or-later. See LICENSE.
//
// Hotplug-aware USB device discovery over IOKit.
//
// We register two matching notifications against the IOUSBDevice class:
//   • kIOFirstMatchNotification — fires for currently-connected devices on
//     registration, and for each new device that appears afterward.
//   • kIOTerminatedNotification — fires when a device is unplugged.
//
// The iterator returned by each notification MUST be fully drained, otherwise
// IOKit will not fire the notification again for subsequent events. We keep a
// small in-memory cache (locationID → USBDeviceInfo) so we can report the
// identity of a detached device, since its registry entry is gone by the time
// we see the termination event.

import Foundation
import IOKit
import IOKit.usb

/// Observes attached USB devices matching a predicate and emits an
/// `AsyncStream<USBEvent>` as devices come and go.
///
/// Stream semantics:
///   • On subscription, emits `.attached` for every already-connected device
///     that matches `filter`. This lets the UI treat initial population and
///     subsequent hotplugs uniformly.
///   • Emits `.attached` / `.detached` for each subsequent plug event.
///   • The stream ends when `stop()` is called or the monitor is deinitialized.
public final class USBMonitor: @unchecked Sendable {

    private let queue: DispatchQueue
    private let filter: @Sendable (USBDeviceInfo) -> Bool

    // All IOKit state below is touched only on `queue`.
    private var notifyPort: IONotificationPortRef?
    private var addedIter: io_iterator_t = 0
    private var removedIter: io_iterator_t = 0
    private var cache: [UInt32: USBDeviceInfo] = [:]
    private var continuation: AsyncStream<USBEvent>.Continuation?
    private var started = false
    private var cleaned = false

    public init(
        label: String = "com.nswiftusbloader.usbmonitor",
        filter: @escaping @Sendable (USBDeviceInfo) -> Bool = { _ in true }
    ) {
        self.queue = DispatchQueue(label: label, qos: .utility)
        self.filter = filter
    }

    // NOTE: no `deinit` cleanup — dispatching on a queue inside deinit
    // would capture self and violate Swift 6 strict concurrency. Callers
    // MUST call `stop()` before dropping the monitor.

    /// Returns an `AsyncStream` of USB events. Safe to call once per monitor
    /// instance; subsequent calls return an empty, already-finished stream.
    public func events() -> AsyncStream<USBEvent> {
        AsyncStream<USBEvent> { continuation in
            self.queue.async {
                if self.started {
                    continuation.finish()
                    return
                }
                self.started = true
                self.continuation = continuation
                do {
                    try self.startMatching()
                } catch {
                    continuation.finish()
                    self.cleanupOnQueue()
                }
            }
        }
    }

    /// Idempotent. Schedules cleanup on the internal queue; the event stream
    /// is finished as part of cleanup, so any awaiting `for await` loops will
    /// unblock shortly after `stop()` returns.
    public func stop() {
        queue.async { self.cleanupOnQueue() }
    }

    private func cleanupOnQueue() {
        guard !cleaned else { return }
        cleaned = true

        continuation?.finish()
        continuation = nil

        if addedIter != 0 {
            IOObjectRelease(addedIter)
            addedIter = 0
        }
        if removedIter != 0 {
            IOObjectRelease(removedIter)
            removedIter = 0
        }
        if let port = notifyPort {
            IONotificationPortDestroy(port)
            notifyPort = nil
        }
        cache.removeAll()
    }

    // MARK: - IOKit wiring (on `queue`)

    private func startMatching() throws {
        let port = IONotificationPortCreate(kIOMainPortDefault)
        IONotificationPortSetDispatchQueue(port, queue)
        self.notifyPort = port

        let selfPtr = Unmanaged.passUnretained(self).toOpaque()

        let addedMatching = IOServiceMatching(kIOUSBDeviceClassName) as NSMutableDictionary
        let addedRc = IOServiceAddMatchingNotification(
            port,
            kIOFirstMatchNotification,
            addedMatching,
            { refCon, iterator in
                let me = Unmanaged<USBMonitor>.fromOpaque(refCon!).takeUnretainedValue()
                me.handleAdded(iterator: iterator)
            },
            selfPtr,
            &addedIter
        )
        guard addedRc == KERN_SUCCESS else {
            throw USBError.ioKitFailure(addedRc, "IOServiceAddMatchingNotification(firstMatch)")
        }
        handleAdded(iterator: addedIter)

        let removedMatching = IOServiceMatching(kIOUSBDeviceClassName) as NSMutableDictionary
        let removedRc = IOServiceAddMatchingNotification(
            port,
            kIOTerminatedNotification,
            removedMatching,
            { refCon, iterator in
                let me = Unmanaged<USBMonitor>.fromOpaque(refCon!).takeUnretainedValue()
                me.handleRemoved(iterator: iterator)
            },
            selfPtr,
            &removedIter
        )
        guard removedRc == KERN_SUCCESS else {
            throw USBError.ioKitFailure(removedRc, "IOServiceAddMatchingNotification(terminated)")
        }
        // Drain the terminated iterator once so future events arm correctly.
        // There normally won't be anything on first arm.
        handleRemoved(iterator: removedIter)
    }

    private func handleAdded(iterator: io_iterator_t) {
        while case let service = IOIteratorNext(iterator), service != 0 {
            defer { IOObjectRelease(service) }
            guard let info = USBMonitor.readDeviceInfo(service: service) else { continue }
            guard filter(info) else { continue }
            cache[info.locationID] = info
            continuation?.yield(.attached(info))
        }
    }

    private func handleRemoved(iterator: io_iterator_t) {
        while case let service = IOIteratorNext(iterator), service != 0 {
            defer { IOObjectRelease(service) }
            // On termination the registry entry is mostly gutted, but locationID
            // is stable and usually still readable. Fall back to the cache.
            let locID = USBMonitor.readUInt32Property(service: service, key: kUSBDevicePropertyLocationID)
            guard let lid = locID, let cached = cache.removeValue(forKey: lid) else { continue }
            if filter(cached) {
                continuation?.yield(.detached(locationID: lid))
            }
        }
    }

    // MARK: - Property extraction (pure, static)

    static func readDeviceInfo(service: io_service_t) -> USBDeviceInfo? {
        guard
            let loc = readUInt32Property(service: service, key: kUSBDevicePropertyLocationID),
            let vid = readUInt16Property(service: service, key: kUSBVendorID),
            let pid = readUInt16Property(service: service, key: kUSBProductID)
        else { return nil }
        return USBDeviceInfo(
            locationID: loc,
            vendorID: vid,
            productID: pid,
            serialNumber: readStringProperty(service: service, key: kUSBSerialNumberString),
            productName: readStringProperty(service: service, key: kUSBProductString),
            vendorName: readStringProperty(service: service, key: kUSBVendorString)
        )
    }

    static func readStringProperty(service: io_service_t, key: String) -> String? {
        let cf = IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)
        return cf?.takeRetainedValue() as? String
    }

    static func readUInt16Property(service: io_service_t, key: String) -> UInt16? {
        readNumberProperty(service: service, key: key).map(UInt16.init(truncatingIfNeeded:))
    }

    static func readUInt32Property(service: io_service_t, key: String) -> UInt32? {
        readNumberProperty(service: service, key: key).map(UInt32.init(truncatingIfNeeded:))
    }

    static func readNumberProperty(service: io_service_t, key: String) -> Int64? {
        guard let cf = IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0) else {
            return nil
        }
        let value = cf.takeRetainedValue()
        if let n = value as? NSNumber { return n.int64Value }
        return nil
    }
}
