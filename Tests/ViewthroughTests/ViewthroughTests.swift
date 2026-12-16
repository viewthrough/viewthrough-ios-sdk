import XCTest
@testable import Viewthrough

/// Records every request and answers with the next status from `statuses`
/// (the last one repeats). Reads the body from the stream URLSession hands
/// to protocols.
final class StubProtocol: URLProtocol {
    static let lock = NSLock()
    static var statuses: [Int] = [202]
    static var requests: [(headers: [String: String], body: [String: Any])] = []

    static func reset(statuses: [Int] = [202]) {
        lock.lock(); defer { lock.unlock() }
        self.statuses = statuses
        requests = []
    }

    static var count: Int {
        lock.lock(); defer { lock.unlock() }
        return requests.count
    }

    static func request(_ i: Int) -> (headers: [String: String], body: [String: Any]) {
        lock.lock(); defer { lock.unlock() }
        return requests[i]
    }

    static func events(_ i: Int) -> [[String: Any]] {
        request(i).body["events"] as? [[String: Any]] ?? []
    }

    static func names(_ i: Int) -> [String] {
        events(i).compactMap { $0["event"] as? String }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let data = StubProtocol.body(of: request)
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        StubProtocol.lock.lock()
        StubProtocol.requests.append((request.allHTTPHeaderFields ?? [:], json))
        let status = StubProtocol.statuses.count > 1 ? StubProtocol.statuses.removeFirst() : (StubProtocol.statuses.first ?? 202)
        StubProtocol.lock.unlock()
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data())
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}

    static func body(of request: URLRequest) -> Data {
        if let b = request.httpBody { return b }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let n = stream.read(&buffer, maxLength: buffer.count)
            if n <= 0 { break }
            data.append(buffer, count: n)
        }
        return data
    }
}

final class ViewthroughTests: XCTestCase {
    static let key = "vts_" + String(repeating: "a", count: 43)
    var suite = ""
    var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        suite = "vt-test-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        StubProtocol.reset()
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suite)
        super.tearDown()
    }

    func options(flushAt: Int = 20, flushInterval: TimeInterval = 60) -> Viewthrough.Options {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [StubProtocol.self]
        var o = Viewthrough.Options()
        o.userDefaults = defaults
        o.session = URLSession(configuration: cfg)
        o.flushAt = flushAt
        o.flushInterval = flushInterval
        o.platform = "ios"
        o.appVersion = "1.0"
        o.osVersion = "18.1"
        o.locale = "de-DE"
        return o
    }

    func make(flushAt: Int = 20, flushInterval: TimeInterval = 60) -> Viewthrough {
        Viewthrough(key: Self.key, options: options(flushAt: flushAt, flushInterval: flushInterval))
    }

    /// Flush and wait for the SDK to say it is done.
    func flush(_ vt: Viewthrough, file: StaticString = #filePath, line: UInt = #line) {
        let done = expectation(description: "flush")
        vt.flush { done.fulfill() }
        wait(for: [done], timeout: 5)
    }

    @discardableResult
    func wait(_ timeout: TimeInterval = 3, until condition: @escaping () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if condition() { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.02))
        }
        return condition()
    }

    var queueKey: String { "vt:aaaaaaaa:queue" }
    var stateKey: String { "vt:aaaaaaaa:state" }

    // MARK: - Tests

    func testFirstStartMakesDeviceIdQueuesInstallAndAppOpenAndSendsWithKey() {
        let vt = make()
        flush(vt)
        XCTAssertTrue(wait { StubProtocol.count == 1 })
        let r = StubProtocol.request(0)
        XCTAssertEqual(StubProtocol.names(0), ["install", "app_open"])
        XCTAssertEqual(r.headers["Authorization"], "Bearer \(Self.key)")
        XCTAssertEqual(r.headers["Content-Type"], "application/json")
        XCTAssertEqual(r.body["device_id"] as? String, vt.deviceId)
        XCTAssertEqual(r.body["platform"] as? String, "ios")
        XCTAssertEqual(r.body["app_version"] as? String, "1.0")
        XCTAssertEqual(r.body["locale"] as? String, "de-DE")
        XCTAssertEqual((r.body["sdk"] as? [String: String])?["name"], "viewthrough-swift")
        XCTAssertNotNil(r.body["sent_at"])
        XCTAssertEqual(vt.deviceId.count, 36)
        for e in StubProtocol.events(0) {
            XCTAssertEqual((e["event_id"] as? String)?.count, 36)
            XCTAssertTrue((e["ts"] as? String)?.hasSuffix("Z") == true)
        }
        XCTAssertNil(defaults.string(forKey: queueKey), "queue is cleared after a successful send")
        XCTAssertNotNil(defaults.string(forKey: stateKey))
    }

    func testSecondStartSendsNoInstallAndKeepsDeviceId() {
        let first = make()
        flush(first)
        XCTAssertTrue(wait { StubProtocol.count == 1 })
        first.close()
        let second = make()
        flush(second)
        XCTAssertTrue(wait { StubProtocol.count == 2 })
        XCTAssertEqual(StubProtocol.names(1), ["app_open"])
        XCTAssertEqual(second.deviceId, first.deviceId)
    }

    func testTrackAppOpenCanBeTurnedOff() {
        var o = options()
        o.trackAppOpen = false
        let vt = Viewthrough(key: Self.key, options: o)
        flush(vt)
        XCTAssertTrue(wait { StubProtocol.count == 1 })
        XCTAssertEqual(StubProtocol.names(0), ["install"])
    }

    func testIdentifyAddsUserIdToEverythingAfterItAndResetForgetsIt() {
        let vt = make()
        flush(vt)
        vt.identify("user_42")
        vt.identify("user_42") // no second identify event
        flush(vt)
        XCTAssertTrue(wait { StubProtocol.count == 2 })
        let r = StubProtocol.request(1)
        XCTAssertEqual(StubProtocol.names(1), ["identify"])
        XCTAssertEqual(StubProtocol.events(1)[0]["user_id"] as? String, "user_42")
        XCTAssertEqual(r.body["user_id"] as? String, "user_42")

        vt.paywallShown(surface: "onboarding")
        flush(vt)
        XCTAssertTrue(wait { StubProtocol.count == 3 })
        XCTAssertEqual(StubProtocol.events(2)[0]["user_id"] as? String, "user_42")
        XCTAssertEqual((StubProtocol.events(2)[0]["props"] as? [String: Any])?["surface"] as? String, "onboarding")

        vt.reset()
        vt.checkoutStarted(productId: "pro_yearly", plan: "yearly")
        flush(vt)
        XCTAssertTrue(wait { StubProtocol.count == 4 })
        XCTAssertNil(StubProtocol.events(3)[0]["user_id"])
        XCTAssertNil(StubProtocol.request(3).body["user_id"])
        XCTAssertEqual((StubProtocol.events(3)[0]["props"] as? [String: Any])?["product_id"] as? String, "pro_yearly")
    }

    func testIdentifyRejectsBadIds() {
        let vt = make()
        flush(vt)
        vt.identify("  ")
        vt.identify("has space")
        vt.identify(String(repeating: "x", count: 129))
        flush(vt)
        XCTAssertTrue(wait { StubProtocol.count == 1 })
        XCTAssertFalse(wait(0.3) { StubProtocol.count > 1 })
    }

    func testKeepsQueueOn5xxAndRetriesAfterBackoff() {
        StubProtocol.reset(statuses: [500, 202])
        let vt = make()
        flush(vt)
        XCTAssertTrue(wait { StubProtocol.count == 1 })
        XCTAssertNotNil(defaults.string(forKey: queueKey), "events stay queued after a 500")
        // Backoff after the first failure is one second.
        XCTAssertTrue(wait(4) { StubProtocol.count == 2 })
        XCTAssertEqual(StubProtocol.names(1), ["install", "app_open"])
        XCTAssertTrue(wait { self.defaults.string(forKey: self.queueKey) == nil })
    }

    func testDropsOn400() {
        StubProtocol.reset(statuses: [400])
        let vt = make()
        flush(vt)
        XCTAssertTrue(wait { StubProtocol.count == 1 })
        XCTAssertNil(defaults.string(forKey: queueKey))
        vt.onboardingCompleted()
        flush(vt)
        XCTAssertTrue(wait { StubProtocol.count == 2 })
        XCTAssertEqual(StubProtocol.names(1), ["onboarding_completed"])
    }

    func testStopsOn401ButKeepsTheEvents() {
        StubProtocol.reset(statuses: [401])
        let vt = make()
        flush(vt)
        XCTAssertTrue(wait { StubProtocol.count == 1 })
        XCTAssertNotNil(defaults.string(forKey: queueKey))
        vt.paywallShown()
        flush(vt)
        XCTAssertFalse(wait(0.5) { StubProtocol.count > 1 })
        let raw = defaults.string(forKey: queueKey) ?? "[]"
        let queued = (try? JSONSerialization.jsonObject(with: Data(raw.utf8))) as? [[String: Any]] ?? []
        XCTAssertEqual(queued.compactMap { $0["event"] as? String }, ["install", "app_open", "paywall_shown"])
    }

    func testSendsWhenFlushAtIsReachedWithoutWaitingForTheTimer() {
        let vt = make(flushAt: 3, flushInterval: 60)
        flush(vt) // the start always sends; wait until that send is fully handled
        XCTAssertTrue(wait { StubProtocol.count == 1 })
        vt.onboardingStarted()
        vt.onboardingCompleted()
        XCTAssertFalse(wait(0.4) { StubProtocol.count > 1 })
        vt.paywallShown(surface: "onboarding")
        XCTAssertTrue(wait { StubProtocol.count == 2 })
        XCTAssertEqual(StubProtocol.names(1), ["onboarding_started", "onboarding_completed", "paywall_shown"])
    }

    func testSendsAfterFlushIntervalWhileSomethingIsQueued() {
        let vt = make(flushAt: 50, flushInterval: 0.3)
        flush(vt)
        XCTAssertTrue(wait { StubProtocol.count == 1 })
        vt.trialStarted(productId: "pro_yearly")
        XCTAssertTrue(wait(2) { StubProtocol.count == 2 })
        XCTAssertEqual(StubProtocol.names(1), ["trial_started"])
    }

    func testRequireConsentStoresAndSendsNothingUntilOptIn() {
        var o = options()
        o.requireConsent = true
        let vt = Viewthrough(key: Self.key, options: o)
        vt.paywallShown()
        vt.identify("user_42")
        vt.setAttribution(acquisitionSource: "tiktok")
        vt.optOut()
        flush(vt)
        XCTAssertFalse(wait(0.3) { StubProtocol.count > 0 })
        XCTAssertNil(defaults.string(forKey: stateKey))
        XCTAssertNil(defaults.string(forKey: queueKey))
        XCTAssertFalse(vt.isCollecting)

        vt.optIn()
        vt.paywallShown()
        flush(vt)
        XCTAssertTrue(wait { StubProtocol.count == 1 })
        XCTAssertEqual(StubProtocol.names(0), ["install", "app_open", "paywall_shown"])
        XCTAssertTrue(vt.isCollecting)
        vt.close()

        // Consent is remembered: no second install.
        let again = Viewthrough(key: Self.key, options: o)
        flush(again)
        XCTAssertTrue(wait { StubProtocol.count == 2 })
        XCTAssertEqual(StubProtocol.names(1), ["app_open"])

        // Withdrawn consent: opt_out, then nothing — also after a restart.
        again.optOut()
        XCTAssertTrue(wait { StubProtocol.count == 3 })
        XCTAssertEqual(StubProtocol.names(2), ["opt_out"])
        again.close()
        let third = Viewthrough(key: Self.key, options: o)
        third.paywallShown()
        flush(third)
        XCTAssertFalse(wait(0.3) { StubProtocol.count > 3 })
        XCTAssertFalse(third.isCollecting)
    }

    func testOptOutSendsOptOutThenNothingAndOptInResumes() {
        let vt = make()
        flush(vt)
        vt.optOut()
        XCTAssertTrue(wait { StubProtocol.count == 2 })
        XCTAssertEqual(StubProtocol.names(1), ["opt_out"])
        XCTAssertTrue(vt.isOptedOut)
        vt.paywallShown()
        vt.purchase(productId: "pro_yearly")
        flush(vt)
        XCTAssertFalse(wait(0.3) { StubProtocol.count > 2 })

        vt.optIn()
        vt.paywallShown()
        flush(vt)
        XCTAssertTrue(wait { StubProtocol.count == 3 })
        XCTAssertEqual(StubProtocol.names(2), ["opt_in", "paywall_shown"])
        XCTAssertFalse(vt.isOptedOut)

        // Opt-out survives a restart: the next start sends no app_open.
        vt.optOut()
        flush(vt)
        XCTAssertTrue(wait { StubProtocol.count == 4 })
        vt.close()
        let again = make()
        flush(again)
        XCTAssertFalse(wait(0.3) { StubProtocol.count > 4 })
        XCTAssertTrue(again.isOptedOut)
    }

    func testSetAttributionQueuesControlEventWithCleanProps() {
        let vt = make()
        flush(vt)
        vt.setAttribution(acquisitionSource: "tiktok", extra: ["n": 3, "ok": true, "long": String(repeating: "y", count: 300), "nested": ["a": 1]])
        vt.setAttribution() // nothing to say — nothing queued
        flush(vt)
        XCTAssertTrue(wait { StubProtocol.count == 2 })
        XCTAssertEqual(StubProtocol.names(1), ["set_attribution"])
        let props = StubProtocol.events(1)[0]["props"] as? [String: Any] ?? [:]
        XCTAssertEqual(props["acquisition_source"] as? String, "tiktok")
        XCTAssertEqual(props["n"] as? Int, 3)
        XCTAssertEqual(props["ok"] as? Bool, true)
        XCTAssertEqual((props["long"] as? String)?.count, 256)
        XCTAssertNil(props["nested"])
    }

    func testPropsAreCleanedAndUnknownEventsIgnored() {
        let vt = make()
        flush(vt)
        vt.track("screen_view", props: ["name": "home"])
        vt.track("paywall_shown", props: ["surface": "settings", "price": 9.99, "count": 2, "flag": false, "bad": [1, 2], "none": NSNull()])
        flush(vt)
        XCTAssertTrue(wait { StubProtocol.count == 2 })
        XCTAssertEqual(StubProtocol.names(1), ["paywall_shown"])
        let props = StubProtocol.events(1)[0]["props"] as? [String: Any] ?? [:]
        XCTAssertEqual(props["surface"] as? String, "settings")
        XCTAssertEqual(props["price"] as? Double, 9.99)
        XCTAssertEqual(props["count"] as? Int, 2)
        XCTAssertEqual(props["flag"] as? Bool, false)
        XCTAssertNil(props["bad"])
        XCTAssertNil(props["none"])
    }

    func testPropKeysTheServerWouldRefuseAreDroppedNotTheBatch() {
        XCTAssertTrue(Viewthrough.isValidPropKey("ok_key"))
        XCTAssertFalse(Viewthrough.isValidPropKey("bad key"))
        XCTAssertFalse(Viewthrough.isValidPropKey(""))
        XCTAssertFalse(Viewthrough.isValidPropKey(String(repeating: "x", count: 65)))
        XCTAssertTrue(Viewthrough.isValidPropKey(String(repeating: "x", count: 64)))

        let vt = make()
        flush(vt)
        vt.track("paywall_shown", props: ["ok_key": "a", "bad key": "b", String(repeating: "x", count: 65): "c"])
        flush(vt)
        XCTAssertTrue(wait { StubProtocol.count == 2 })
        XCTAssertEqual(StubProtocol.names(1), ["paywall_shown"])
        let props = StubProtocol.events(1)[0]["props"] as? [String: Any] ?? [:]
        XCTAssertEqual(Array(props.keys), ["ok_key"])
        XCTAssertEqual(props["ok_key"] as? String, "a")
    }

    func testQueueSurvivesRestart() {
        StubProtocol.reset(statuses: [500])
        let first = make()
        flush(first)
        XCTAssertTrue(wait { StubProtocol.count == 1 })
        first.close()

        StubProtocol.reset(statuses: [202])
        let second = make()
        flush(second)
        XCTAssertTrue(wait { StubProtocol.count == 1 })
        let names = StubProtocol.names(0)
        XCTAssertEqual(names.filter { $0 == "install" }.count, 1)
        XCTAssertEqual(names, ["install", "app_open", "app_open"])
        XCTAssertEqual(StubProtocol.request(0).body["device_id"] as? String, first.deviceId)
    }

    func testQueueDropsTheOldestBeyondMaxQueue() {
        var o = options(flushAt: 100)
        o.maxQueue = 3
        StubProtocol.reset(statuses: [500])
        let vt = Viewthrough(key: Self.key, options: o)
        flush(vt)
        XCTAssertTrue(wait { StubProtocol.count == 1 })
        vt.onboardingStarted()
        vt.onboardingCompleted()
        vt.paywallShown()
        // Queueing happens on the SDK's own queue; wait for the file to show it.
        let expected = ["onboarding_started", "onboarding_completed", "paywall_shown"]
        XCTAssertTrue(wait { self.queuedNames() == expected })
        XCTAssertEqual(queuedNames(), expected)
    }

    func queuedNames() -> [String] {
        let raw = defaults.string(forKey: queueKey) ?? "[]"
        let queued = (try? JSONSerialization.jsonObject(with: Data(raw.utf8))) as? [[String: Any]] ?? []
        return queued.compactMap { $0["event"] as? String }
    }

    func testRejectsAKeyThatIsNotAnSdkKey() {
        XCTAssertTrue(Viewthrough.isValidKey(Self.key))
        XCTAssertFalse(Viewthrough.isValidKey("vts_short"))
        XCTAssertFalse(Viewthrough.isValidKey("vtr_" + String(repeating: "a", count: 43)))
        XCTAssertFalse(Viewthrough.isValidKey("vts_" + String(repeating: "a", count: 42) + "!"))

        let vt = Viewthrough(key: "not-a-key", options: options())
        XCTAssertFalse(vt.isEnabled)
        vt.paywallShown()
        flush(vt) // completion still runs
        XCTAssertFalse(wait(0.3) { StubProtocol.count > 0 })
        XCTAssertNil(defaults.string(forKey: "vt:invalid:queue"))
    }

    func testConfigureSetsShared() {
        let vt = Viewthrough.configure(key: Self.key, options: options())
        XCTAssertTrue(Viewthrough.shared === vt)
        flush(vt)
    }

    func testOutcomesAndBackoff() {
        XCTAssertEqual(Viewthrough.outcome(for: 202), .sent)
        XCTAssertEqual(Viewthrough.outcome(for: 200), .sent)
        XCTAssertEqual(Viewthrough.outcome(for: 400), .drop)
        XCTAssertEqual(Viewthrough.outcome(for: 413), .drop)
        XCTAssertEqual(Viewthrough.outcome(for: 401), .stop)
        XCTAssertEqual(Viewthrough.outcome(for: 403), .stop)
        XCTAssertEqual(Viewthrough.outcome(for: 429), .retry)
        XCTAssertEqual(Viewthrough.outcome(for: 503), .retry)
        XCTAssertEqual(Viewthrough.outcome(for: nil), .retry)
        XCTAssertEqual(Viewthrough.backoff(attempt: 1), 1)
        XCTAssertEqual(Viewthrough.backoff(attempt: 3), 4)
        XCTAssertEqual(Viewthrough.backoff(attempt: 20), 300)
    }

    func testLocaleAndVersionHelpers() {
        XCTAssertTrue(Viewthrough.isVersion("2.4.1"))
        XCTAssertFalse(Viewthrough.isVersion("2.4.1 beta"))
        XCTAssertNotNil(Viewthrough.systemVersion())
        if let l = Viewthrough.preferredLocale() {
            XCTAssertFalse(l.contains("_"))
            XCTAssertLessThanOrEqual(l.count, 16)
        }
    }
}
