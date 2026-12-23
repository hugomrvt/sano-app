//
//  UpdateCheckerTests.swift
//  SanoCoreTests
//
//  Unit tests for the in-app update checker: appcast JSON decoding (single
//  entry and array), dotted version comparison, is-newer logic against a
//  controlled bundle, error-reason mapping, the opt-in gate (no egress when
//  disabled / unconfigured / invalid URL), and the full check path against a
//  stubbed URLProtocol — no live network is ever touched.
//

import XCTest
@testable import SanoCore

/// Intercepts every request on a session configured with it and replays a
/// canned HTTP response, so `checkForUpdates()` can be exercised offline.
private final class StubURLProtocol: URLProtocol {
    nonisolated(unsafe) static var statusCode = 200
    nonisolated(unsafe) static var body = Data()

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let response = HTTPURLResponse(url: request.url!,
                                       statusCode: Self.statusCode,
                                       httpVersion: "HTTP/1.1",
                                       headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Self.body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

final class UpdateCheckerTests: XCTestCase {

    private var tempBundleDirs: [URL] = []

    override func tearDown() {
        for dir in tempBundleDirs { try? FileManager.default.removeItem(at: dir) }
        tempBundleDirs = []
        super.tearDown()
    }

    // MARK: Helpers

    /// A real on-disk bundle with a controlled Info.plist, so the checker's
    /// version reads are deterministic regardless of the test runner's bundle.
    private func makeBundle(build: String? = nil, short: String? = nil) throws -> Bundle {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("StubBundle-\(UUID().uuidString).bundle")
        let contents = dir.appendingPathComponent("Contents")
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        var info: [String: Any] = ["CFBundleIdentifier": "at.mourlev.sano.tests.stub"]
        if let build { info["CFBundleVersion"] = build }
        if let short { info["CFBundleShortVersionString"] = short }
        let data = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
        try data.write(to: contents.appendingPathComponent("Info.plist"))
        tempBundleDirs.append(dir)
        return try XCTUnwrap(Bundle(path: dir.path))
    }

    private func stubSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubURLProtocol.self]
        return URLSession(configuration: config)
    }

    @MainActor
    private func makeChecker(build: String, short: String,
                             feedURL: String = "https://feed.example.invalid/appcast.json",
                             enabled: Bool = true) throws -> UpdateChecker {
        UpdateChecker(feedURL: feedURL,
                      isEnabled: enabled,
                      session: stubSession(),
                      bundle: try makeBundle(build: build, short: short))
    }

    // MARK: Appcast decoding

    func testDecodesSingleEntryWithAllFields() throws {
        let json = """
        {
          "version":      "142",
          "shortVersion": "1.4.2",
          "url":          "https://example.com/Sano-1.4.2.dmg",
          "notes":        "Fixes things",
          "minMacOS":     "14.0"
        }
        """
        let entry = try JSONDecoder().decode(AppcastEntry.self, from: Data(json.utf8))
        XCTAssertEqual(entry.version, "142")
        XCTAssertEqual(entry.shortVersion, "1.4.2")
        XCTAssertEqual(entry.url, URL(string: "https://example.com/Sano-1.4.2.dmg"))
        XCTAssertEqual(entry.notes, "Fixes things")
        XCTAssertEqual(entry.minMacOS, "14.0")
        XCTAssertEqual(entry.id, "142", "id mirrors the build version")
    }

    func testDecodesArrayAndOptionalFieldsDefaultToNil() throws {
        let json = """
        [
          { "version": "100", "shortVersion": "1.0", "url": "https://example.com/a.dmg" },
          { "version": "110", "shortVersion": "1.1", "url": "https://example.com/b.dmg" }
        ]
        """
        let entries = try JSONDecoder().decode([AppcastEntry].self, from: Data(json.utf8))
        XCTAssertEqual(entries.count, 2)
        XCTAssertNil(entries[0].notes)
        XCTAssertNil(entries[0].minMacOS)
        XCTAssertEqual(entries[1].version, "110")
    }

    // MARK: Version comparison

    @MainActor
    func testCompareVersionsNumericComponentwise() {
        XCTAssertEqual(UpdateChecker.compareVersions("1.4.2", "1.4.2"), .orderedSame)
        XCTAssertEqual(UpdateChecker.compareVersions("1.4.2", "1.4.10"), .orderedAscending,
                       "numeric, not lexical: 2 < 10")
        XCTAssertEqual(UpdateChecker.compareVersions("142", "99"), .orderedDescending)
        XCTAssertEqual(UpdateChecker.compareVersions("2", "1.9.9"), .orderedDescending)
    }

    @MainActor
    func testCompareVersionsMissingTrailingComponentsCountAsZero() {
        XCTAssertEqual(UpdateChecker.compareVersions("1.4", "1.4.0"), .orderedSame)
        XCTAssertEqual(UpdateChecker.compareVersions("1.4", "1.4.1"), .orderedAscending)
    }

    @MainActor
    func testCompareVersionsNonNumericComponentsCompareLexically() {
        XCTAssertEqual(UpdateChecker.compareVersions("1.0b", "1.0a"), .orderedDescending)
        XCTAssertEqual(UpdateChecker.compareVersions("1.alpha", "1.alpha"), .orderedSame)
    }

    // MARK: isNewer against a controlled bundle

    @MainActor
    func testIsNewerPrefersBuildNumber() throws {
        let checker = try makeChecker(build: "100", short: "1.0.0")
        let newer = AppcastEntry(version: "142", shortVersion: "1.4.2",
                                 url: URL(string: "https://example.com/a.dmg")!)
        let older = AppcastEntry(version: "99", shortVersion: "9.9.9",
                                 url: URL(string: "https://example.com/b.dmg")!)
        XCTAssertTrue(checker.isNewer(newer))
        XCTAssertFalse(checker.isNewer(older), "build number wins even when shortVersion is higher")
    }

    @MainActor
    func testIsNewerFallsBackToShortVersionOnEqualBuilds() throws {
        let checker = try makeChecker(build: "100", short: "1.4.0")
        let sameBuildNewerShort = AppcastEntry(version: "100", shortVersion: "1.5.0",
                                               url: URL(string: "https://example.com/a.dmg")!)
        let sameBuildSameShort = AppcastEntry(version: "100", shortVersion: "1.4.0",
                                              url: URL(string: "https://example.com/b.dmg")!)
        XCTAssertTrue(checker.isNewer(sameBuildNewerShort))
        XCTAssertFalse(checker.isNewer(sameBuildSameShort))
    }

    @MainActor
    func testIsNewerWithNoBundleVersionsTreatsEntryAsNewer() throws {
        // A bare `swift build` executable has neither Info.plist key.
        let checker = UpdateChecker(session: stubSession(), bundle: try makeBundle())
        XCTAssertNil(checker.currentBuildVersion)
        XCTAssertNil(checker.currentShortVersion)
        let entry = AppcastEntry(version: "1", shortVersion: "0.0.1",
                                 url: URL(string: "https://example.com/a.dmg")!)
        XCTAssertTrue(checker.isNewer(entry))
    }

    // MARK: Error-reason mapping

    @MainActor
    func testReasonMapsKnownErrors() {
        XCTAssertEqual(UpdateChecker.reason(for: UpdateCheckError.httpStatus(404)),
                       "feed returned HTTP 404")
        XCTAssertEqual(
            UpdateChecker.reason(for: NSError(domain: NSURLErrorDomain,
                                              code: NSURLErrorTimedOut)),
            "the request timed out")
        XCTAssertEqual(
            UpdateChecker.reason(for: NSError(domain: NSURLErrorDomain,
                                              code: NSURLErrorNotConnectedToInternet)),
            "no network connection")
        XCTAssertEqual(
            UpdateChecker.reason(for: NSError(domain: NSURLErrorDomain,
                                              code: NSURLErrorCannotFindHost)),
            "feed host not reachable")
    }

    @MainActor
    func testReasonMapsDecodingErrorToUnreadableFeed() {
        do {
            _ = try JSONDecoder().decode(AppcastEntry.self, from: Data("{}".utf8))
            XCTFail("decode of an empty object should throw")
        } catch {
            XCTAssertEqual(UpdateChecker.reason(for: error), "unreadable feed format")
        }
    }

    // MARK: Opt-in gate (no egress paths)

    @MainActor
    func testDisabledCheckerStaysIdleAndNeverStampsLastCheck() async throws {
        let checker = try makeChecker(build: "1", short: "0.1", enabled: false)
        await checker.checkForUpdates()
        XCTAssertEqual(checker.state, .idle)
        XCTAssertNil(checker.lastCheck, "no network attempt may be recorded while disabled")
    }

    @MainActor
    func testEmptyFeedURLStaysIdle() async throws {
        let checker = try makeChecker(build: "1", short: "0.1", feedURL: "   ")
        await checker.checkForUpdates()
        XCTAssertEqual(checker.state, .idle)
        XCTAssertNil(checker.lastCheck)
    }

    @MainActor
    func testNonHTTPSchemeFailsWithoutEgress() async throws {
        let checker = try makeChecker(build: "1", short: "0.1",
                                      feedURL: "ftp://example.invalid/appcast.json")
        await checker.checkForUpdates()
        XCTAssertEqual(checker.state, .failed("invalid feed URL"))
        XCTAssertNil(checker.lastCheck, "a config error must not count as a network attempt")
    }

    // MARK: Full check path over the stubbed transport

    @MainActor
    func testAutomaticChecksRequireBothOptInsAndReportCompletion() async throws {
        let checker = try makeChecker(build: "100", short: "1.0")
        let feed = checker.feedURL
        let completed = expectation(description: "automatic check completed")
        checker.onCheckCompleted = { date in
            XCTAssertEqual(date, checker.lastCheck)
            completed.fulfill()
        }
        checker.configure(enabled: false, automatic: true, feedURL: feed)
        checker.configure(enabled: true, automatic: false, feedURL: feed)
        await Task.yield()
        XCTAssertEqual(checker.state, .idle)
        XCTAssertNil(checker.lastCheck)

        StubURLProtocol.statusCode = 200
        StubURLProtocol.body = Data("[]".utf8)
        checker.configure(enabled: true, automatic: true, feedURL: feed)
        await fulfillment(of: [completed], timeout: 2)
        XCTAssertEqual(checker.state, .upToDate)
        checker.configure(enabled: false, automatic: true, feedURL: feed)
        XCTAssertEqual(checker.state, .idle)
        checker.onCheckCompleted = nil
    }

    @MainActor
    func testCheckFindsNewerSingleEntry() async throws {
        StubURLProtocol.statusCode = 200
        StubURLProtocol.body = Data("""
        { "version": "142", "shortVersion": "1.4.2", "url": "https://example.com/Sano-1.4.2.dmg" }
        """.utf8)
        let checker = try makeChecker(build: "100", short: "1.0.0")
        await checker.checkForUpdates()

        guard case .updateAvailable(let entry) = checker.state else {
            return XCTFail("expected .updateAvailable, got \(checker.state)")
        }
        XCTAssertEqual(entry.version, "142")
        XCTAssertNotNil(checker.lastCheck)

        checker.reset()
        XCTAssertEqual(checker.state, .idle)
    }

    @MainActor
    func testCheckReducesArrayToNewestInstallableEntry() async throws {
        // 200 requires an impossible macOS, so 150 must win over 120.
        StubURLProtocol.statusCode = 200
        StubURLProtocol.body = Data("""
        [
          { "version": "200", "shortVersion": "2.0.0", "url": "https://example.com/c.dmg",
            "minMacOS": "999.0" },
          { "version": "120", "shortVersion": "1.2.0", "url": "https://example.com/a.dmg" },
          { "version": "150", "shortVersion": "1.5.0", "url": "https://example.com/b.dmg" }
        ]
        """.utf8)
        let checker = try makeChecker(build: "100", short: "1.0.0")
        await checker.checkForUpdates()

        guard case .updateAvailable(let entry) = checker.state else {
            return XCTFail("expected .updateAvailable, got \(checker.state)")
        }
        XCTAssertEqual(entry.version, "150", "minMacOS-gated entry must be skipped")
    }

    @MainActor
    func testCheckReportsUpToDateWhenFeedIsOlder() async throws {
        StubURLProtocol.statusCode = 200
        StubURLProtocol.body = Data("""
        { "version": "90", "shortVersion": "0.9.0", "url": "https://example.com/old.dmg" }
        """.utf8)
        let checker = try makeChecker(build: "100", short: "1.0.0")
        await checker.checkForUpdates()
        XCTAssertEqual(checker.state, .upToDate)
        XCTAssertNotNil(checker.lastCheck)
    }

    @MainActor
    func testCheckSurfacesHTTPStatusFailure() async throws {
        StubURLProtocol.statusCode = 500
        StubURLProtocol.body = Data()
        let checker = try makeChecker(build: "100", short: "1.0.0")
        await checker.checkForUpdates()
        XCTAssertEqual(checker.state, .failed("feed returned HTTP 500"))
        XCTAssertNotNil(checker.lastCheck, "a completed failed attempt still stamps lastCheck")
    }

    @MainActor
    func testCheckSurfacesUnreadableFeed() async throws {
        StubURLProtocol.statusCode = 200
        StubURLProtocol.body = Data("not json at all".utf8)
        let checker = try makeChecker(build: "100", short: "1.0.0")
        await checker.checkForUpdates()
        XCTAssertEqual(checker.state, .failed("unreadable feed format"))
    }
}
