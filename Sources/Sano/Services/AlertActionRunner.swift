import Foundation

/// Executes the opt-in per-rule side effect when an incident fires (R-SCRIPT):
///
/// - `.webhook` — POST the incident as JSON (ISO-8601 dates) to the target URL.
///   http(s) only; 10 s request timeout; response body ignored, non-2xx logged.
/// - `.script`  — run the target executable with the incident JSON on stdin and
///   the rule name as `$1`. The path must be absolute, exist, and be executable;
///   the process is killed after `timeout` seconds so a hung script can never
///   pile up zombie children behind the engine.
///
/// Every failure is reported to `Diagnostics` under `.alerts` — an alert action
/// that silently does nothing is exactly the failure mode the health surface
/// exists to expose. Fire-and-forget by design: the engine spawns a task per
/// fire and never blocks rule evaluation on a slow webhook.
public enum AlertActionRunner {

    public static let timeout: TimeInterval = 10

    /// Encode + dispatch. Safe to call from any isolation domain.
    public static func run(_ incident: Incident, action: AlertAction) async {
        let payload: Data
        do {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.sortedKeys]
            payload = try encoder.encode(incident)
        } catch {
            Diagnostics.shared.report(.alerts, "action: incident encode failed", error: error)
            return
        }

        switch action.kind {
        case .webhook: await postWebhook(payload, to: action.target, ruleName: incident.ruleName)
        case .script:  await runScript(payload, at: action.target, ruleName: incident.ruleName)
        }
    }

    // MARK: Webhook

    private static func postWebhook(_ payload: Data, to target: String, ruleName: String) async {
        guard let url = URL(string: target),
              let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            Diagnostics.shared.report(.alerts, "webhook for “\(ruleName)”: invalid URL")
            return
        }
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = payload
        do {
            let (_, response) = try await URLSession.shared.data(for: request)
            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                Diagnostics.shared.report(.alerts, "webhook for “\(ruleName)”: HTTP \(http.statusCode)")
            }
        } catch {
            Diagnostics.shared.report(.alerts, "webhook for “\(ruleName)” failed", error: error)
        }
    }

    // MARK: Script

    private static func runScript(_ payload: Data, at path: String, ruleName: String) async {
        let fm = FileManager.default
        guard path.hasPrefix("/"), fm.isExecutableFile(atPath: path) else {
            Diagnostics.shared.report(.alerts, "script for “\(ruleName)”: not an absolute executable path")
            return
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = [ruleName]
        let stdin = Pipe()
        process.standardInput = stdin
        // Detach output so a chatty script cannot fill a pipe and deadlock.
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice

        do {
            try process.run()
        } catch {
            Diagnostics.shared.report(.alerts, "script for “\(ruleName)” failed to launch", error: error)
            return
        }
        stdin.fileHandleForWriting.write(payload)
        try? stdin.fileHandleForWriting.close()

        // Hard timeout: kill and report rather than waiting forever.
        let deadline = Date.now.addingTimeInterval(timeout)
        while process.isRunning, Date.now < deadline {
            try? await Task.sleep(for: .milliseconds(100))
        }
        if process.isRunning {
            process.terminate()
            Diagnostics.shared.report(.alerts, "script for “\(ruleName)” timed out after \(Int(timeout)) s — killed")
        } else if process.terminationStatus != 0 {
            Diagnostics.shared.report(.alerts, "script for “\(ruleName)” exited \(process.terminationStatus)")
        }
    }
}
