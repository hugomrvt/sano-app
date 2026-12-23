//
//  DiskProvider.swift
//  Sano
//
//  Disk telemetry MetricProvider — per-volume capacity (URLResourceValues over
//  FileManager.mountedVolumeURLs), whole-disk read/write throughput
//  (IOKit IOBlockStorageDriver "Statistics" counters, delta-rated), human volume
//  names (DiskArbitration, best-effort), and best-effort SMART pass/fail.
//
//  Periodic provider (isExpensive defaults to false). Modeled on NetworkProvider:
//  an `actor` owns the per-disk baseline state for delta-rate math, while the
//  pointer-heavy IORegistry / DiskArbitration reads live in `nonisolated enum`
//  namespaces that return only `Sendable` value types — no IOKit handle, raw
//  pointer, or CF object ever crosses the actor boundary.
//
//  Every external read degrades gracefully: a missing IORegistry property,
//  unavailable DiskArbitration name, or absent SMART status yields fewer samples
//  rather than an error. `sample()` never throws.
//

import Darwin
import DiskArbitration
import Foundation
import IOKit

// MARK: - Pure value types (Sendable, no pointers escape)

/// One mounted volume's human name, backing BSD device, and capacity.
struct VolumeInfo: Sendable {
    let name: String          // human-facing ("Macintosh HD"), best-effort
    let bsd: String?          // partition BSD node, e.g. "disk3s1"
    let alertEligible: Bool
    let totalBytes: Int64
    let availableBytes: Int64 // "important usage" space (purgeable-aware)
}

/// One whole-disk's cumulative I/O counters plus best-effort SMART verdict.
struct DiskIOCounters: Sendable {
    let bsdName: String       // whole-disk BSD node, e.g. "disk0"
    let bytesRead: UInt64     // IOBlockStorageDriver "Bytes (Read)" (cumulative)
    let bytesWritten: UInt64  // IOBlockStorageDriver "Bytes (Write)" (cumulative)
    let smartOK: Bool?        // nil => undeterminable (graceful degradation)
}

// MARK: - Volume capacity reader (FileManager + DiskArbitration)

/// Pure, nonisolated reader for per-volume capacity. Capacity comes from
/// `URLResourceValues`; the human name and BSD node come from DiskArbitration
/// (best-effort — falls back to `volumeName` / the path component if DA yields
/// nothing). The `DASession`/`DADisk` handles never escape this function.
enum VolumeReader {
    static func capacity(isBoot: Bool, readOnly: Bool?, writable: Bool?, total: Int?, available: Int64?)
        -> (total: Int64, available: Int64, alertEligible: Bool)? {
        guard let total, total > 0, let available, available >= 0 else { return nil }
        return (Int64(total), available, isBoot || (readOnly == false && writable == true))
    }

    static func read() -> [VolumeInfo] {
        let keys: Set<URLResourceKey> = [
            .volumeNameKey,
            .volumeTotalCapacityKey,
            .volumeAvailableCapacityForImportantUsageKey,
            .volumeIsBrowsableKey,
            .volumeIsReadOnlyKey,
            .isWritableKey,
            .volumeAvailableCapacityKey,
        ]

        guard let urls = FileManager.default.mountedVolumeURLs(
            includingResourceValuesForKeys: Array(keys),
            options: [.skipHiddenVolumes]
        ) else { return [] }

        // One DA session for the whole pass; nil if DiskArbitration is unavailable,
        // in which case name/bsd resolution simply degrades to the URL values.
        let session = DASessionCreate(kCFAllocatorDefault)

        var out: [VolumeInfo] = []
        for url in urls {
            guard let vals = try? url.resourceValues(forKeys: keys) else { continue }

            // Only user-meaningful, browsable volumes — skips preboot/VM/recovery.
            if vals.volumeIsBrowsable == false { continue }
            // The sealed boot root can be read-only. Missing capacity is not a full disk.
            guard let space = capacity(isBoot: url.path == "/", readOnly: vals.volumeIsReadOnly,
                                       writable: vals.isWritable, total: vals.volumeTotalCapacity,
                                       available: vals.volumeAvailableCapacityForImportantUsage
                                           ?? vals.volumeAvailableCapacity.map(Int64.init)) else { continue }

            // Best-effort DiskArbitration enrichment.
            var daName: String?
            var bsd: String?
            if let session,
               let disk = DADiskCreateFromVolumePath(kCFAllocatorDefault, session, url as CFURL),
               let desc = DADiskCopyDescription(disk) as? [String: Any] {
                daName = desc[kDADiskDescriptionVolumeNameKey as String] as? String
                bsd = desc[kDADiskDescriptionMediaBSDNameKey as String] as? String
            }

            let name = daName
                ?? vals.volumeName
                ?? url.lastPathComponent

            out.append(
                VolumeInfo(
                    name: name,
                    bsd: bsd,
                    alertEligible: space.alertEligible,
                    totalBytes: space.total,
                    availableBytes: space.available
                )
            )
        }
        return out
    }
}

// MARK: - Whole-disk I/O + SMART reader (IOKit IORegistry)

/// Pure, nonisolated reader for whole-disk throughput counters and best-effort
/// SMART status. Matches every `IOBlockStorageDriver`, reads its `Statistics`
/// dictionary (cumulative `Bytes (Read)` / `Bytes (Write)`), resolves the
/// whole-disk BSD name from the child `IOMedia`, and probes the parent chain for
/// a `SMART Status` property. Returns `[]` on any matching failure.
///
/// Every `io_object_t` obtained here is released before returning — no IOKit
/// handle crosses back to the actor.
enum BlockStorageStatsReader {
    // IOBlockStorageDriver.h string constants (not exported to Swift).
    private static let statisticsKey = "Statistics"
    private static let bytesReadKey = "Bytes (Read)"
    private static let bytesWrittenKey = "Bytes (Write)"
    private static let smartStatusKey = "SMART Status"

    static func read() -> [DiskIOCounters] {
        guard let matching = IOServiceMatching("IOBlockStorageDriver") else { return [] }

        var iterator = io_iterator_t(0)
        guard IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator) == KERN_SUCCESS,
              iterator != 0 else { return [] }
        defer { IOObjectRelease(iterator) }

        var out: [DiskIOCounters] = []
        var drive = IOIteratorNext(iterator)
        while drive != 0 {
            defer {
                IOObjectRelease(drive)
                drive = IOIteratorNext(iterator)
            }

            guard let stats = IORegistryEntryCreateCFProperty(
                drive, statisticsKey as CFString, kCFAllocatorDefault, 0
            )?.takeRetainedValue() as? [String: Any] else { continue }

            let read = (stats[bytesReadKey] as? NSNumber)?.uint64Value ?? 0
            let written = (stats[bytesWrittenKey] as? NSNumber)?.uint64Value ?? 0

            guard let bsd = wholeDiskBSDName(of: drive) else { continue }

            out.append(
                DiskIOCounters(
                    bsdName: bsd,
                    bytesRead: read,
                    bytesWritten: written,
                    smartOK: smartStatus(from: drive)
                )
            )
        }
        return out
    }

    /// The whole-disk BSD node ("disk0") published by the driver's child IOMedia.
    private static func wholeDiskBSDName(of driver: io_registry_entry_t) -> String? {
        var childIter = io_iterator_t(0)
        guard IORegistryEntryGetChildIterator(driver, kIOServicePlane, &childIter) == KERN_SUCCESS,
              childIter != 0 else { return nil }
        defer { IOObjectRelease(childIter) }

        var child = IOIteratorNext(childIter)
        var result: String?
        while child != 0 {
            if result == nil,
               let bsd = IORegistryEntryCreateCFProperty(
                child, "BSD Name" as CFString, kCFAllocatorDefault, 0
               )?.takeRetainedValue() as? String {
                result = bsd
            }
            IOObjectRelease(child)
            child = IOIteratorNext(childIter)
        }
        return result
    }

    /// Best-effort SMART verdict by walking up the provider chain for a
    /// `SMART Status` property. `nil` when no device in the chain publishes one
    /// (most NVMe internal SSDs expose pass/fail only via a privileged user
    /// client, which we deliberately avoid) — the pane then shows no SMART row.
    private static func smartStatus(from driver: io_registry_entry_t) -> Bool? {
        var entry = driver       // caller owns `driver` — never released here
        var owned = false        // becomes true once we step onto a parent
        defer { if owned, entry != 0 { IOObjectRelease(entry) } }

        for _ in 0..<6 {
            if let status = IORegistryEntryCreateCFProperty(
                entry, smartStatusKey as CFString, kCFAllocatorDefault, 0
            )?.takeRetainedValue() as? String {
                let s = status.uppercased()
                return s.contains("VERIFIED") || s.contains("PASS") || s == "OK"
            }

            var parent = io_registry_entry_t(0)
            let kr = IORegistryEntryGetParentEntry(entry, kIOServicePlane, &parent)
            if owned { IOObjectRelease(entry) }
            guard kr == KERN_SUCCESS, parent != 0 else { owned = false; entry = 0; return nil }
            entry = parent
            owned = true
        }
        return nil
    }
}

// MARK: - Provider

/// `MetricProvider` for disk telemetry: per-volume capacity (total + available,
/// labeled by `volume`) and per-whole-disk throughput (read/write bytes/sec,
/// cumulative-counter deltas) plus best-effort SMART status (labeled by `bsd`).
///
/// An `actor` because it owns mutable per-disk baseline state. The IORegistry
/// and DiskArbitration reads are pure nonisolated calls returning `Sendable`
/// value types. Periodic (`isExpensive` defaults to false).
public actor DiskProvider: MetricProvider {
    public nonisolated var moduleID: ModuleID { .disk }
    // 5 s for the cheap IOBlockStorageDriver byte counters (throughput deltas);
    // the allocation-heavy mounted-volume + DiskArbitration capacity walk runs on
    // the `capacityEvery` sub-cadence (~15 s) inside `sample()`.
    public nonisolated var preferredInterval: Duration { .seconds(5) }

    /// Per-whole-disk counter snapshot from the previous tick, for delta rates.
    private struct Baseline {
        var read: UInt64
        var written: UInt64
        var at: ContinuousClock.Instant
    }

    private var baselines: [String: Baseline] = [:]
    private let clock = ContinuousClock()

    public init() {}

    /// Monotonic tick index gating the capacity walk to every `capacityEvery`-th
    /// sample. Actor-isolated mutation, so a plain var is safe.
    private var tickIndex = 0
    /// Capacity + DiskArbitration volume names are near-static; walking them every
    /// third tick (~15 s at the 5 s cadence) keeps the throughput deltas responsive
    /// while cutting the allocation-heavy part of the sample to a third.
    private static let capacityEvery = 3

    public func sample() async -> [MetricSample] {
        let now = clock.now
        let timestamp = Date.now
        var samples: [MetricSample] = []

        tickIndex &+= 1

        // MARK: Capacity (per browsable volume) — slow sub-cadence
        if tickIndex % Self.capacityEvery == 1 {
            for volume in VolumeReader.read() {
                var labels: [String: String] = ["volume": volume.name]
                if let bsd = volume.bsd { labels["bsd"] = bsd }

                samples.append(
                    MetricSample(metric: .diskTotalBytes, value: Double(volume.totalBytes),
                                 timestamp: timestamp, labels: labels)
                )
                // The Disk pane needs both readings even for volumes excluded from alerts.
                if !volume.alertEligible { labels["alertEligible"] = "false" }
                samples.append(
                    MetricSample(metric: .diskAvailableBytes, value: Double(volume.availableBytes),
                                 timestamp: timestamp, labels: labels)
                )
            }
        }

        // MARK: Throughput + SMART (per whole disk)
        let counters = BlockStorageStatsReader.read()
        var seen: Set<String> = []

        for c in counters {
            seen.insert(c.bsdName)
            let labels = ["bsd": c.bsdName]

            // Record/refresh the baseline every tick so the next tick can diff,
            // regardless of whether we emit a rate this tick.
            let previous = baselines[c.bsdName]
            baselines[c.bsdName] = Baseline(read: c.bytesRead, written: c.bytesWritten, at: now)

            if let smart = c.smartOK {
                samples.append(
                    MetricSample(metric: .diskSmartOK, value: smart ? 1 : 0,
                                 timestamp: timestamp, labels: labels)
                )
            }

            // Rates require a prior baseline tick.
            guard let prev = previous else { continue }

            // Always derive the rate from measured elapsed time — scheduling
            // jitter or app suspension would corrupt a nominal-interval rate.
            let elapsed = prev.at.duration(to: now)
            let dt = Double(elapsed.components.seconds)
                + Double(elapsed.components.attoseconds) * 1e-18
            guard dt > 0 else { continue }

            // Monotonic-delta clamp: any negative delta (counter reset, disk
            // eject/reattach) re-baselines to 0 rather than underflowing UInt64.
            let read  = c.bytesRead >= prev.read ? Double(c.bytesRead - prev.read) / dt : 0
            let write = c.bytesWritten >= prev.written ? Double(c.bytesWritten - prev.written) / dt : 0

            samples.append(
                MetricSample(metric: .diskReadBytesPerSec, value: read,
                             timestamp: timestamp, labels: labels)
            )
            samples.append(
                MetricSample(metric: .diskWriteBytesPerSec, value: write,
                             timestamp: timestamp, labels: labels)
            )
        }

        // Drop baselines for disks that disappeared so a reattach re-baselines
        // cleanly instead of diffing against a stale counter.
        for key in baselines.keys where !seen.contains(key) {
            baselines.removeValue(forKey: key)
        }

        return samples
    }
}
