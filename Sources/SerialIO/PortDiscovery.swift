// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Alexey Pazyuk

import Foundation
import IOKit
import IOKit.serial

public struct PortInfo: Identifiable, Hashable, Sendable {
    public let path: String
    public let name: String
    public let vendorID: Int?, productID: Int?
    public let serialNumber: String?
    public var id: String { path }

    public init(path: String, name: String, vendorID: Int? = nil, productID: Int? = nil, serialNumber: String? = nil) {
        self.path = path
        self.name = name
        self.vendorID = vendorID
        self.productID = productID
        self.serialNumber = serialNumber
    }
}

public enum PortDiscovery {
    /// All serial ports (`/dev/cu.*`) plus existing paths from `SERIALDECK_EXTRA_PORTS` (comma-separated), sorted by path.
    public static func ports() -> [PortInfo] {
        var result: [PortInfo] = []
        var iterator: io_iterator_t = 0
        if IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching(kIOSerialBSDServiceValue), &iterator) == KERN_SUCCESS {
            defer { IOObjectRelease(iterator) }
            while case let service = IOIteratorNext(iterator), service != 0 {
                defer { IOObjectRelease(service) }
                guard let path = IORegistryEntryCreateCFProperty(service, kIOCalloutDeviceKey as CFString, kCFAllocatorDefault, 0)?
                    .takeRetainedValue() as? String else { continue }
                // Searches the service's parents in the IOService plane (the USB device node carries these keys).
                func parent(_ key: String) -> Any? {
                    IORegistryEntrySearchCFProperty(service, kIOServicePlane, key as CFString, kCFAllocatorDefault,
                                                    IOOptionBits(kIORegistryIterateRecursively | kIORegistryIterateParents))
                }
                result.append(PortInfo(
                    path: path,
                    name: parent("USB Product Name") as? String ?? defaultName(path),
                    vendorID: parent("idVendor") as? Int,
                    productID: parent("idProduct") as? Int,
                    serialNumber: parent("USB Serial Number") as? String))
            }
        }
        for extra in (ProcessInfo.processInfo.environment["SERIALDECK_EXTRA_PORTS"] ?? "").split(separator: ",") {
            let path = extra.trimmingCharacters(in: .whitespaces)
            if FileManager.default.fileExists(atPath: path), !result.contains(where: { $0.path == path }) {
                result.append(PortInfo(path: path, name: defaultName(path)))
            }
        }
        return result.sorted { $0.path < $1.path }
    }

    /// Yields the current list immediately, then again whenever it changes.
    public static func updates(interval: Duration = .seconds(1)) -> AsyncStream<[PortInfo]> {
        AsyncStream { continuation in
            // ponytail: polling; switch to IOKit notifications (IOServiceAddMatchingNotification) if 1 s hot-plug latency or idle wakeups matter.
            let task = Task {
                var last: [PortInfo]?
                while !Task.isCancelled {
                    let current = ports()
                    if current != last {
                        continuation.yield(current)
                        last = current
                    }
                    try? await Task.sleep(for: interval)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private static func defaultName(_ path: String) -> String {
        let last = (path as NSString).lastPathComponent
        return last.hasPrefix("cu.") ? String(last.dropFirst(3)) : last
    }
}
