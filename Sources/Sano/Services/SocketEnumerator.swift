import Darwin
import Foundation

// MARK: - Pure, nonisolated libproc socket walk

/// Pure, `nonisolated` reader that enumerates the host's active TCP/UDP sockets
/// via `libproc`, exactly the way `lsof` does — but in pure C APIs, with no
/// shell-out and no root required for the user's own processes.
///
/// Mechanism (all synchronous, all best-effort):
/// 1. `proc_listpids(PROC_ALL_PIDS)` → every live PID.
/// 2. `proc_pidinfo(pid, PROC_PIDLISTFDS)` → that PID's open file descriptors.
/// 3. Keep only `PROX_FDTYPE_SOCKET` descriptors.
/// 4. `proc_pidfdinfo(fd, PROC_PIDFDSOCKETINFO, &socket_fdinfo)` → the kernel
///    `socket_info`; read `soi_kind` (TCP vs IPv4/UDP), the protocol-dependent
///    `soi_proto.pri_tcp` / `soi_proto.pri_in` (`in_sockinfo`) for local/foreign
///    address + port, and `tcpsi_state` for the TCP state machine.
///
/// Permissions: reading sockets of processes the user does not own returns
/// `EPERM` (`proc_pidfdinfo` short read). Every such PID/FD is **silently
/// skipped**, never fatal — full system-wide visibility would require a signed
/// privileged helper (a future concern, see `NetworkInspector`).
///
/// Concurrency: every kernel call is wrapped in this synchronous, `nonisolated`
/// enum; only the `Sendable` value types (`NetConnection`, `ListeningPort`)
/// cross back out. No `UnsafePointer` ever reaches an actor boundary.
///
/// Cost: this is **EXPENSIVE** (a full PID × FD walk). It is invoked exclusively
/// on-demand by `NetworkInspector`; it must never run in the periodic loop.
enum SocketEnumerator {

    // MARK: Public API

    /// Walk every visible process and return its open TCP/UDP sockets as
    /// `NetConnection` rows. Returns `[]` on total failure (graceful empty).
    static func enumerateConnections() -> [NetConnection] {
        let pids = listPIDs()
        guard !pids.isEmpty else { return [] }

        var out: [NetConnection] = []
        out.reserveCapacity(pids.count * 2)

        for pid in pids where pid > 0 {
            let fds = listSocketFDs(pid)
            guard !fds.isEmpty else { continue }

            // Resolve the process name once per PID, only if it owns sockets.
            let pname = processName(pid)
            for fd in fds {
                if let conn = connection(pid: pid, name: pname, fd: fd) {
                    out.append(conn)
                }
            }
        }
        return out
    }

    /// Derive the listening-port view: the TCP sockets in `LISTEN` state — what
    /// is accepting inbound connections (potential backdoors). `boundToNonLoopback`
    /// is the cheap posture flag: a listener on `0.0.0.0` / `::` / a LAN address
    /// is reachable off-box, unlike a `127.0.0.1`-only listener.
    static func listeningPorts(from connections: [NetConnection]) -> [ListeningPort] {
        connections
            .filter { $0.state == .listen }
            .map { c in
                ListeningPort(
                    port: c.localPort,
                    proto: c.proto,
                    processName: c.processName,
                    pid: c.pid,
                    boundToNonLoopback: !NetAddress.isLoopback(c.localAddr)
                )
            }
    }

    // MARK: PID enumeration

    /// `proc_listpids(PROC_ALL_PIDS)` with the standard two-call size probe,
    /// mirroring `ProcessReader.listPIDs`.
    private static func listPIDs() -> [pid_t] {
        let stride = MemoryLayout<pid_t>.stride

        let neededBytes = proc_listpids(UInt32(PROC_ALL_PIDS), 0, nil, 0)
        guard neededBytes > 0 else { return [] }

        // Over-allocate: the process table can grow between probe and fill.
        let capacity = Int(neededBytes) / stride + 32
        var pids = [pid_t](repeating: 0, count: capacity)

        let filledBytes = pids.withUnsafeMutableBytes { raw -> Int32 in
            guard let base = raw.baseAddress else { return -1 }
            return proc_listpids(UInt32(PROC_ALL_PIDS), 0, base, Int32(raw.count))
        }
        guard filledBytes > 0 else { return [] }

        let count = min(Int(filledBytes) / stride, pids.count)
        return Array(pids[0..<count])
    }

    // MARK: FD enumeration

    /// List a PID's socket file descriptors via `PROC_PIDLISTFDS`, keeping only
    /// `PROX_FDTYPE_SOCKET`. Returns `[]` if the PID is gone or unreadable.
    private static func listSocketFDs(_ pid: pid_t) -> [Int32] {
        let stride = MemoryLayout<proc_fdinfo>.stride

        // Size probe: NULL buffer returns the byte count the kernel would fill.
        let neededBytes = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        guard neededBytes > 0 else { return [] }

        let capacity = Int(neededBytes) / stride + 16
        var fds = [proc_fdinfo](repeating: proc_fdinfo(), count: capacity)

        let filledBytes = fds.withUnsafeMutableBytes { raw -> Int32 in
            guard let base = raw.baseAddress else { return -1 }
            return proc_pidinfo(pid, PROC_PIDLISTFDS, 0, base, Int32(raw.count))
        }
        guard filledBytes > 0 else { return [] }

        let count = min(Int(filledBytes) / stride, fds.count)
        var sockets: [Int32] = []
        sockets.reserveCapacity(count)
        for i in 0..<count where fds[i].proc_fdtype == UInt32(PROX_FDTYPE_SOCKET) {
            sockets.append(fds[i].proc_fd)
        }
        return sockets
    }

    // MARK: Single-socket decode

    /// Read one socket FD's `socket_fdinfo` and map it to a `NetConnection`.
    /// Returns `nil` for non-IP sockets (UNIX/kernel/etc.), non-UDP datagram IP
    /// sockets we don't surface, or on any short/`EPERM` read (skip, never crash).
    private static func connection(pid: pid_t, name: String, fd: Int32) -> NetConnection? {
        var info = socket_fdinfo()
        let size = Int32(MemoryLayout<socket_fdinfo>.size)
        let rc = withUnsafeMutablePointer(to: &info) { ptr -> Int32 in
            proc_pidfdinfo(pid, fd, PROC_PIDFDSOCKETINFO, ptr, size)
        }
        // A short return means EPERM/ESRCH or a truncated copy — skip this FD.
        guard rc == size else { return nil }

        let psi = info.psi
        let proto: NetTransport
        let state: NetConnectionState
        let ini: in_sockinfo

        // `soi_kind` is an Int32 field; the `SOCKINFO_*` constants import as `Int`,
        // so widen the scrutinee to match the case patterns.
        switch Int(psi.soi_kind) {
        case SOCKINFO_TCP:
            let tcp = psi.soi_proto.pri_tcp
            ini = tcp.tcpsi_ini
            proto = .tcp
            state = tcpState(tcp.tcpsi_state)

        case SOCKINFO_IN:
            // An IP socket that isn't TCP — we only surface UDP here.
            guard psi.soi_protocol == IPPROTO_UDP else { return nil }
            ini = psi.soi_proto.pri_in
            proto = .udp
            state = .none

        default:
            // UNIX-domain, kernel-event, ndrv, vsock, … — not network endpoints.
            return nil
        }

        let isV6 = addressIsIPv6(family: psi.soi_family, vflag: ini.insi_vflag)
        let localAddr: String
        let remoteAddr: String
        if isV6 {
            localAddr = NetAddress.ipv6(ini.insi_laddr.ina_6)
            remoteAddr = NetAddress.ipv6(ini.insi_faddr.ina_6)
        } else {
            localAddr = NetAddress.ipv4(ini.insi_laddr.ina_46.i46a_addr4)
            remoteAddr = NetAddress.ipv4(ini.insi_faddr.ina_46.i46a_addr4)
        }

        return NetConnection(
            pid: pid,
            processName: name,
            proto: proto,
            localAddr: localAddr,
            localPort: port(ini.insi_lport),
            remoteAddr: remoteAddr,
            remotePort: port(ini.insi_fport),
            state: state
        )
    }

    // MARK: Field decoders

    /// Decide whether a socket's addresses are IPv6. Prefers `soi_family`
    /// (`AF_INET6`), falling back to the `in_sockinfo` `INI_IPV6` version flag.
    private static func addressIsIPv6(family: Int32, vflag: UInt8) -> Bool {
        if family == AF_INET6 { return true }
        if family == AF_INET { return false }
        // soi_family unset/ambiguous → trust the per-socket version flag.
        let iniIPv6: UInt8 = 0x2   // INI_IPV6
        let iniIPv4: UInt8 = 0x1   // INI_IPV4
        if (vflag & iniIPv6) != 0 && (vflag & iniIPv4) == 0 { return true }
        return false
    }

    /// `insi_lport` / `insi_fport` hold the port in network byte order within the
    /// low 16 bits. Convert to host order (equivalent to `ntohs`).
    private static func port(_ raw: Int32) -> Int {
        Int(UInt16(bigEndian: UInt16(truncatingIfNeeded: raw)))
    }

    /// Map the kernel `tcpsi_state` (`TSI_S_*`, 0…10) to our total enum. Any
    /// unmapped/future value decodes to `.unknown` so the walk never fails.
    private static func tcpState(_ raw: Int32) -> NetConnectionState {
        switch raw {
        case 0:  return .closed        // TSI_S_CLOSED
        case 1:  return .listen        // TSI_S_LISTEN
        case 2:  return .synSent       // TSI_S_SYN_SENT
        case 3:  return .synReceived   // TSI_S_SYN_RECEIVED
        case 4:  return .established    // TSI_S_ESTABLISHED
        case 5:  return .closeWait     // TSI_S__CLOSE_WAIT
        case 6:  return .finWait1      // TSI_S_FIN_WAIT_1
        case 7:  return .closing       // TSI_S_CLOSING
        case 8:  return .lastAck       // TSI_S_LAST_ACK
        case 9:  return .finWait2      // TSI_S_FIN_WAIT_2
        case 10: return .timeWait      // TSI_S_TIME_WAIT
        default: return .unknown
        }
    }

    // MARK: Process name

    /// Human-readable process name for a PID. Prefers the executable's last path
    /// component (`proc_pidpath`, untruncated); falls back to `proc_name`
    /// (`MAXCOMLEN`-capped), then to `pid N`. Mirrors `ProcessReader.name`.
    private static func processName(_ pid: pid_t) -> String {
        // PROC_PIDPATHINFO_MAXSIZE is unavailable in recent SDKs; use 4*MAXPATHLEN.
        var pathBuf = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        let pathRC = proc_pidpath(pid, &pathBuf, UInt32(pathBuf.count))
        if pathRC > 0 {
            let last = URL(fileURLWithPath: String(cString: pathBuf)).lastPathComponent
            if !last.isEmpty { return last }
        }

        var nameBuf = [CChar](repeating: 0, count: 256)
        let nameRC = proc_name(pid, &nameBuf, UInt32(nameBuf.count))
        if nameRC > 0 {
            let short = String(cString: nameBuf)
            if !short.isEmpty { return short }
        }

        return "pid \(pid)"
    }
}

// MARK: - Address helpers

/// Small, pure helpers for turning kernel address structs into printable strings
/// and for the cheap loopback classification used by the listening-port posture
/// flag. Kept separate so later waves (remote-endpoint grouping, signals) can
/// reuse the same loopback/printing logic.
enum NetAddress {

    /// Format an IPv4 `in_addr` (network byte order) via `inet_ntop`.
    static func ipv4(_ addr: in_addr) -> String {
        var a = addr
        var buf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
        let r = inet_ntop(AF_INET, &a, &buf, socklen_t(INET_ADDRSTRLEN))
        return r != nil ? String(cString: buf) : "0.0.0.0"
    }

    /// Format an IPv6 `in6_addr` via `inet_ntop`.
    static func ipv6(_ addr: in6_addr) -> String {
        var a = addr
        var buf = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
        let r = inet_ntop(AF_INET6, &a, &buf, socklen_t(INET6_ADDRSTRLEN))
        return r != nil ? String(cString: buf) : "::"
    }

    /// Loopback (host-local) address — a listener bound here is not reachable
    /// off-box. `0.0.0.0` / `::` (any) are deliberately NOT loopback: they are
    /// the broadest, off-box-reachable binds.
    static func isLoopback(_ ip: String) -> Bool {
        ip == "::1" || ip.hasPrefix("127.")
    }
}
