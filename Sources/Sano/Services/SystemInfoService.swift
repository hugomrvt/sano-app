import Foundation
import Darwin

// MARK: - SystemInfo

/// Immutable snapshot of the machine's *static* identity — the facts that never
/// change while the app is running (model, SoC, core topology, RAM, OS/kernel
/// build, boot time, hostname). The "Système" pane renders this directly.
///
/// Privacy: deliberately excludes the hardware serial number, hardware/platform
/// UUID, MAC addresses, and any other stable cross-boot identifier. Only
/// non-identifying capability/version facts are collected.
///
/// All fields are optional because every probe can legitimately fail or be
/// unavailable on some configuration — the UI shows a per-field empty state
/// rather than fabricating a value. `bootTime` is captured once so an uptime
/// label can be derived live (`Date.now - bootTime`) without re-reading sysctl.
public struct SystemInfo: Sendable, Hashable, Codable {
    /// Hardware model identifier, e.g. `"Mac15,3"` (`sysctl hw.model`).
    public let modelIdentifier: String?
    /// SoC / CPU brand string, e.g. `"Apple M3 Pro"` (Apple SoC name on Apple
    /// Silicon, `machdep.cpu.brand_string` on Intel).
    public let chip: String?
    /// Total logical CPU count (`hw.logicalcpu`, falling back to `hw.ncpu`).
    public let logicalCoreCount: Int?
    /// Total physical CPU count (`hw.physicalcpu`).
    public let physicalCoreCount: Int?
    /// Performance ("P") logical core count (`hw.perflevel0.logicalcpu`).
    /// `nil` on homogeneous (non-hetero) SoCs where the split is meaningless.
    public let performanceCoreCount: Int?
    /// Efficiency ("E") logical core count (`hw.perflevel1.logicalcpu`).
    /// `nil` on homogeneous SoCs.
    public let efficiencyCoreCount: Int?
    /// Total installed RAM in bytes (`hw.memsize`).
    public let totalRAMBytes: UInt64?
    /// Marketing OS version string, e.g. `"15.5"` (`operatingSystemVersion`).
    public let osVersion: String?
    /// OS build identifier, e.g. `"24F74"` (`kern.osversion`).
    public let osBuild: String?
    /// Kernel version string from `uname` (`utsname.version`).
    public let kernelVersion: String?
    /// Absolute boot time (`kern.boottime`); uptime is derived live from this.
    public let bootTime: Date?
    /// Local hostname (`gethostname`).
    public let hostname: String?

    public init(
        modelIdentifier: String?,
        chip: String?,
        logicalCoreCount: Int?,
        physicalCoreCount: Int?,
        performanceCoreCount: Int?,
        efficiencyCoreCount: Int?,
        totalRAMBytes: UInt64?,
        osVersion: String?,
        osBuild: String?,
        kernelVersion: String?,
        bootTime: Date?,
        hostname: String?
    ) {
        self.modelIdentifier = modelIdentifier
        self.chip = chip
        self.logicalCoreCount = logicalCoreCount
        self.physicalCoreCount = physicalCoreCount
        self.performanceCoreCount = performanceCoreCount
        self.efficiencyCoreCount = efficiencyCoreCount
        self.totalRAMBytes = totalRAMBytes
        self.osVersion = osVersion
        self.osBuild = osBuild
        self.kernelVersion = kernelVersion
        self.bootTime = bootTime
        self.hostname = hostname
    }
}

// MARK: - SystemInfoService

/// Reads the static machine identity exactly once and caches it for the app's
/// lifetime. Every probe is a cheap, non-privileged `sysctl` / `uname` /
/// `gethostname` / `ProcessInfo` call, so the read is effectively free, but the
/// facts are immutable so there is no reason to repeat it.
///
/// `Sendable` and safe to read from any isolation: the cached value is computed
/// once behind a lock and the held ``SystemInfo`` is itself an immutable value
/// type. Construct one instance and share it (e.g. one per `SystemMonitorHost`).
public final class SystemInfoService: Sendable {

    private let cached: SystemInfo

    /// Reads every static fact once, eagerly, at construction. There is no lazy
    /// path or re-read: the inputs cannot change without a reboot, and a reboot
    /// ends the process.
    public init() {
        self.cached = SystemInfoService.read()
    }

    /// The cached, immutable system identity.
    public var info: SystemInfo { cached }

    // MARK: One-shot read

    private static func read() -> SystemInfo {
        // P/E split is only meaningful on heterogeneous Apple Silicon SoCs
        // (`hw.nperflevels >= 2`); on homogeneous SoCs / Intel it is reported as
        // nil so the UI can omit the breakdown rather than show a misleading 0.
        let hetero = (sysctlInt("hw.nperflevels") ?? 1) >= 2
        let pCores = hetero ? sysctlInt("hw.perflevel0.logicalcpu") : nil // perflevel0 = Performance
        let eCores = hetero ? sysctlInt("hw.perflevel1.logicalcpu") : nil // perflevel1 = Efficiency

        return SystemInfo(
            modelIdentifier: sysctlString("hw.model"),
            chip: chipName(),
            logicalCoreCount: sysctlInt("hw.logicalcpu") ?? sysctlInt("hw.ncpu"),
            physicalCoreCount: sysctlInt("hw.physicalcpu"),
            performanceCoreCount: pCores,
            efficiencyCoreCount: eCores,
            totalRAMBytes: sysctlUInt64("hw.memsize"),
            osVersion: osVersionString(),
            osBuild: sysctlString("kern.osversion"),
            kernelVersion: kernelVersionString(),
            bootTime: bootTime(),
            hostname: hostnameString()
        )
    }

    // MARK: Derived / composite probes

    /// SoC / CPU name. On Apple Silicon `machdep.cpu.brand_string` already holds
    /// the marketing SoC name (e.g. "Apple M3 Pro"); on Intel it holds the Intel
    /// brand string. We surface it verbatim — `nil` only if the key is absent.
    private static func chipName() -> String? {
        sysctlString("machdep.cpu.brand_string")
    }

    /// `"major.minor[.patch]"` from `ProcessInfo.operatingSystemVersion`. The
    /// patch component is omitted when zero, matching how macOS labels releases.
    private static func osVersionString() -> String? {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        guard v.majorVersion > 0 else { return nil }
        return v.patchVersion == 0
            ? "\(v.majorVersion).\(v.minorVersion)"
            : "\(v.majorVersion).\(v.minorVersion).\(v.patchVersion)"
    }

    /// Kernel version line from `uname(2)` (`utsname.version`), e.g.
    /// "Darwin Kernel Version 24.5.0: …". Reads the fixed-size C char array
    /// safely via its tuple layout.
    private static func kernelVersionString() -> String? {
        var u = utsname()
        guard uname(&u) == 0 else { return nil }
        let s = withUnsafePointer(to: &u.version) {
            $0.withMemoryRebound(to: CChar.self, capacity: Int(_SYS_NAMELEN)) {
                String(cString: $0)
            }
        }
        return s.isEmpty ? nil : s
    }

    /// Absolute boot time from `kern.boottime` (counts sleep, unlike
    /// `ProcessInfo.systemUptime`). Uptime is derived live as `Date.now - bootTime`.
    private static func bootTime() -> Date? {
        var tv = timeval()
        var sz = MemoryLayout<timeval>.stride
        guard sysctlbyname("kern.boottime", &tv, &sz, nil, 0) == 0, tv.tv_sec != 0 else {
            return nil
        }
        let secs = Double(tv.tv_sec) + Double(tv.tv_usec) / 1_000_000
        return Date(timeIntervalSince1970: secs)
    }

    /// Local hostname via `gethostname(3)`. Trimmed of any trailing `.local`
    /// noise is intentionally NOT done — the raw name is the accurate value.
    private static func hostnameString() -> String? {
        var buf = [CChar](repeating: 0, count: 256)
        guard gethostname(&buf, buf.count) == 0 else { return nil }
        let s = String(cString: buf)
        return s.isEmpty ? nil : s
    }

    // MARK: sysctl primitives (file-private; mirror the codebase idiom)

    /// Integer sysctl. `size` is the full machine word; 32-bit keys write only
    /// the low 4 bytes, and `v` is zero-initialised so the read is LE-safe.
    private static func sysctlInt(_ name: String) -> Int? {
        var v: Int = 0
        var sz = MemoryLayout<Int>.size
        return sysctlbyname(name, &v, &sz, nil, 0) == 0 ? v : nil
    }

    /// 64-bit unsigned sysctl (e.g. `hw.memsize`).
    private static func sysctlUInt64(_ name: String) -> UInt64? {
        var v: UInt64 = 0
        var sz = MemoryLayout<UInt64>.size
        return sysctlbyname(name, &v, &sz, nil, 0) == 0 ? v : nil
    }

    /// String sysctl: query length, then read into a right-sized buffer.
    private static func sysctlString(_ name: String) -> String? {
        var sz = 0
        guard sysctlbyname(name, nil, &sz, nil, 0) == 0, sz > 0 else { return nil }
        var buf = [CChar](repeating: 0, count: sz)
        guard sysctlbyname(name, &buf, &sz, nil, 0) == 0 else { return nil }
        let s = String(cString: buf)
        return s.isEmpty ? nil : s
    }
}
