//
//  AlertActionRunnerTests.swift
//  SanoCoreTests
//
//  Tests for the per-rule side-effect runner (R-SCRIPT): script-path
//  validation (relative / non-executable), stdin payload + argv delivery to a
//  real temp script, non-zero exit reporting, the hard-timeout kill path, and
//  webhook URL validation — all offline, no live webhook is ever posted.
//
//  The runner reports failures to the process-wide `Diagnostics.shared`, so
//  these tests reset it in setUp/tearDown and must not run interleaved with
//  other tests asserting on the shared instance (XCTest runs the methods of
//  this class serially, which is sufficient).
//

import XCTest
@testable import SanoCore

final class AlertActionRunnerTests: XCTestCase {

    private var tempDir: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        Diagnostics.shared.reset()
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("alert-runner-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: tempDir)
        Diagnostics.shared.reset()
        super.tearDown()
    }

    private let t0 = Date(timeIntervalSince1970: 1_700_000_000)

    private func makeIncident(name: String = "Test Rule") -> Incident {
        Incident(ruleId: UUID(),
                 ruleName: name,
                 metric: .cpuTotalLoad,
                 op: .greaterThan,
                 threshold: 90,
                 firedAt: t0,
                 triggeringValue: 97.5,
                 capturedSnapshot: CapturedSnapshot(timestamp: t0, processes: [], readings: []))
    }

    /// Write `body` as an executable `/bin/sh` script inside the temp dir.
    private func makeScript(named name: String, body: String) throws -> URL {
        let script = tempDir.appendingPathComponent(name)
        try "#!/bin/sh\n\(body)\n".write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755],
                                              ofItemAtPath: script.path)
        return script
    }

    private var lastAlertFailure: String {
        Diagnostics.shared.snapshot().failures[.alerts]?.lastMessage ?? ""
    }

    // MARK: Path validation

    func testRelativeScriptPathIsRejectedAndReported() async {
        await AlertActionRunner.run(makeIncident(),
                                    action: AlertAction(kind: .script, target: "relative/script.sh"))
        XCTAssertTrue(lastAlertFailure.contains("not an absolute executable path"),
                      "got: \(lastAlertFailure)")
    }

    func testNonExecutableScriptIsRejectedAndReported() async throws {
        let plain = tempDir.appendingPathComponent("not-executable.sh")
        try "#!/bin/sh\nexit 0\n".write(to: plain, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o644],
                                              ofItemAtPath: plain.path)
        await AlertActionRunner.run(makeIncident(),
                                    action: AlertAction(kind: .script, target: plain.path))
        XCTAssertTrue(lastAlertFailure.contains("not an absolute executable path"),
                      "got: \(lastAlertFailure)")
    }

    // MARK: Successful run

    func testScriptReceivesIncidentJSONOnStdinAndRuleNameAsArgv1() async throws {
        let outFile = tempDir.appendingPathComponent("stdin.json")
        let argFile = tempDir.appendingPathComponent("argv1.txt")
        let script = try makeScript(named: "capture.sh", body: """
        printf '%s' "$1" > '\(argFile.path)'
        cat > '\(outFile.path)'
        """)

        let incident = makeIncident(name: "Stdin Rule")
        await AlertActionRunner.run(incident,
                                    action: AlertAction(kind: .script, target: script.path))

        // The payload on stdin must be the incident, ISO-8601 dates, decodable as-is.
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode(Incident.self, from: Data(contentsOf: outFile))
        XCTAssertEqual(decoded.id, incident.id)
        XCTAssertEqual(decoded.ruleName, "Stdin Rule")
        XCTAssertEqual(decoded.firedAt, t0)
        XCTAssertEqual(decoded.triggeringValue, 97.5)

        XCTAssertEqual(try String(contentsOf: argFile, encoding: .utf8), "Stdin Rule",
                       "rule name must be passed as $1")
        XCTAssertNil(Diagnostics.shared.snapshot().failures[.alerts],
                     "a clean zero-exit run must not be reported as a failure")
    }

    // MARK: Failure reporting

    func testNonZeroExitIsReported() async throws {
        let script = try makeScript(named: "fail.sh", body: "exit 3")
        await AlertActionRunner.run(makeIncident(name: "Exit Rule"),
                                    action: AlertAction(kind: .script, target: script.path))
        XCTAssertTrue(lastAlertFailure.contains("exited 3"), "got: \(lastAlertFailure)")
    }

    func testHungScriptIsKilledAfterTimeoutAndReported() async throws {
        // Deliberately the slowest test in the suite: the runner's hard timeout is
        // 10 s, after which the sleeping child must be terminated and reported.
        let script = try makeScript(named: "hang.sh", body: "sleep 60")
        let started = Date.now
        await AlertActionRunner.run(makeIncident(name: "Hang Rule"),
                                    action: AlertAction(kind: .script, target: script.path))
        let elapsed = Date.now.timeIntervalSince(started)
        XCTAssertTrue(lastAlertFailure.contains("timed out"), "got: \(lastAlertFailure)")
        XCTAssertGreaterThanOrEqual(elapsed, AlertActionRunner.timeout - 0.5)
        XCTAssertLessThan(elapsed, AlertActionRunner.timeout + 5,
                          "the runner must return promptly after the kill, not wait out sleep 60")
    }

    // MARK: Webhook validation (no egress)

    func testWebhookWithNonHTTPSchemeIsRejectedWithoutEgress() async {
        await AlertActionRunner.run(makeIncident(name: "Hook Rule"),
                                    action: AlertAction(kind: .webhook,
                                                        target: "ftp://example.invalid/hook"))
        XCTAssertTrue(lastAlertFailure.contains("invalid URL"), "got: \(lastAlertFailure)")
    }
}
