import Foundation

/// Best-effort per-process network byte counts ("top talkers"), sourced from the
/// system `nettop` tool.
///
/// This is the one part of network inspection that shells out: there is no
/// no-root C API that exposes per-process cumulative byte counts, but `nettop`
/// reports them for the user's own processes without elevation. We invoke it for
/// a single sample and parse stdout.
///
/// EVERYTHING here is best-effort and degrades to `[]`:
/// - `nettop` missing / not executable (e.g. App Sandbox blocks `Process`) → `[]`
/// - non-zero exit, empty output, or unparseable rows → `[]`
/// It must never throw into, block, or crash the surrounding inspection pass —
/// the Top Talkers section is simply omitted when this returns empty.
///
/// EXPENSIVE / on-demand only: spawning a subprocess is far heavier than the
/// periodic providers, so this is reached exclusively through `NetworkInspector`
/// on pane appear + manual Refresh, never from the capture loop.
public enum NetTopReader {

    /// Run one `nettop` sample and return per-process byte counts, sorted by total
    /// traffic (in + out) descending. Returns `[]` on any failure.
    ///
    /// The blocking subprocess work is hopped onto a background queue so it never
    /// stalls the calling actor.
    public static func read() async -> [ProcessNetUsage] {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                continuation.resume(returning: runAndParse())
            }
        }
    }

    // MARK: - Subprocess

    /// Box so the watchdog can hold the (non-`Sendable`) `Process` across a queue
    /// hop under strict concurrency. The process is only ever touched from the
    /// utility queue, so the unchecked conformance is sound.
    private final class ProcessBox: @unchecked Sendable {
        let process: Process
        init(_ process: Process) { self.process = process }
    }

    /// Synchronous launch + read + parse. Lives off the actor (called from a
    /// global queue). Any thrown error or absent binary collapses to `[]`.
    private static func runAndParse() -> [ProcessNetUsage] {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/nettop")
        // -P: aggregate per-process (no per-route sub-rows)
        // -x: raw byte values (no human-readable K/M suffixes)
        // -L 1: emit exactly one CSV sample then exit (guarantees termination)
        // -J bytes_in,bytes_out: restrict columns to the two counters we parse
        process.arguments = ["-P", "-x", "-L", "1", "-J", "bytes_in,bytes_out"]

        let outPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = Pipe()   // swallow diagnostics

        do {
            try process.run()
        } catch {
            return []   // binary missing or sandbox-blocked → graceful omit
        }

        // Watchdog: `-L 1` reliably exits on its own, but bound a pathological
        // hang so a wedged subprocess can never stall the inspection pass.
        let box = ProcessBox(process)
        let watchdog = DispatchWorkItem {
            if box.process.isRunning { box.process.terminate() }
        }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 6, execute: watchdog)
        defer { watchdog.cancel() }

        // Output for a single sample is a few KB — well under the pipe buffer —
        // so reading to EOF before waiting cannot deadlock.
        let data = outPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()

        guard let text = String(data: data, encoding: .utf8), !text.isEmpty else {
            return []
        }
        return parse(text)
    }

    // MARK: - Parsing (pure, unit-testable without spawning a process)

    /// Parse `nettop -P -x -L 1 -J bytes_in,bytes_out` CSV output into byte counts.
    ///
    /// Each data row looks like:
    ///
    ///     17:30:00.123456,Google Chrome.45821,1048576,262144,
    ///
    /// i.e. `time, name.pid, bytes_in, bytes_out` (with a trailing empty field).
    /// The header row (`time,,bytes_in,bytes_out,`) and any malformed row parse to
    /// nothing and are skipped. Parsing is defensive: rows whose pid or byte fields
    /// are non-numeric are dropped rather than guessed, so the result is real data
    /// only.
    public static func parse(_ text: String) -> [ProcessNetUsage] {
        var rows: [ProcessNetUsage] = []

        for rawLine in text.split(whereSeparator: \.isNewline) {
            // Trim a trailing comma / whitespace, then split into fields.
            var fields = rawLine.split(separator: ",", omittingEmptySubsequences: false)
                .map { String($0).trimmingCharacters(in: .whitespaces) }
            while let last = fields.last, last.isEmpty { fields.removeLast() }

            // Need at least: time, identity, bytes_in, bytes_out.
            guard fields.count >= 4 else { continue }

            // Byte counters are the last two fields; everything between the time
            // (field 0) and them is the identity (re-joined to tolerate a comma in
            // a process name).
            guard let bytesOut = UInt64(fields[fields.count - 1]),
                  let bytesIn = UInt64(fields[fields.count - 2]) else {
                continue   // header row or junk — skip silently
            }

            let identity = fields[1..<(fields.count - 2)].joined(separator: ",")
            guard let (name, pid) = splitIdentity(identity) else { continue }

            rows.append(ProcessNetUsage(pid: pid, name: name,
                                        bytesIn: bytesIn, bytesOut: bytesOut))
        }

        // Highest total traffic first; the inspector / UI can take a top slice.
        return rows.sorted { ($0.bytesIn + $0.bytesOut) > ($1.bytesIn + $1.bytesOut) }
    }

    /// Split `nettop`'s `name.pid` identity on its LAST dot, since process names
    /// themselves may contain dots (e.g. `com.apple.WebKit.Networking.123`).
    /// Returns `nil` if there is no trailing integer pid.
    private static func splitIdentity(_ identity: String) -> (name: String, pid: Int32)? {
        guard let dot = identity.lastIndex(of: ".") else { return nil }
        let pidPart = identity[identity.index(after: dot)...]
        guard let pid = Int32(pidPart), pid >= 0 else { return nil }
        let name = String(identity[identity.startIndex..<dot])
        return (name.isEmpty ? "pid \(pid)" : name, pid)
    }
}
