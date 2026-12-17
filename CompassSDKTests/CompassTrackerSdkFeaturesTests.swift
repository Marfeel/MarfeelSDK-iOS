//
//  CompassTrackerSdkFeaturesTests.swift
//  CompassSDKTests
//
//  How the tracker decides if the CDP is on: the stored answer of the site at start, the
//  argument of `initialize` without one, and the refresh at start and on each foreground.
//  The tracker runs through `start`, over a real `SdkFeaturesStore` (a temporary suite and
//  a clock that the test moves) and a features client whose answers the test gives.
//

import XCTest
@testable import MarfeelSDK_iOS

private let ACCOUNT_A = 456
private let ACCOUNT_B = 789

final class CompassTrackerSdkFeaturesTests: XCTestCase {
    private var api: MockCdpApi!
    private var storage: MockStorage!
    private var config: TrackingConfig!
    private var suiteName: String!
    private var defaults: UserDefaults!
    private var cdp: CdpTracker!
    private var lifecycle: FeaturesLifecycleNotifier!
    private var now: Int64 = 0
    private var store: SdkFeaturesStore!
    private var client: HeldFeaturesClient!
    private var tracker: CompassTracker!

    override func setUp() {
        super.setUp()
        FeaturesStubURLProtocol.reset()
        api = MockCdpApi()
        storage = MockStorage()
        storage.userVars = [:]
        storage.userSegments = []
        storage.hasConsent = true
        suiteName = "CompassTrackerSdkFeaturesTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
        now = 1_700_000_000_000
        store = SdkFeaturesStore(defaults: defaults, clock: { [unowned self] in self.now })
        client = HeldFeaturesClient()
        config = TrackingConfig()
        lifecycle = FeaturesLifecycleNotifier()
        tracker = makeTracker(client: client)
    }

    override func tearDown() {
        tracker.stopTracking()
        defaults.removePersistentDomain(forName: suiteName)
        FeaturesStubURLProtocol.reset()
        super.tearDown()
    }

    private func makeTracker(client: SdkFeaturesApiClient?) -> CompassTracker {
        CompassTracker(
            config: config,
            storage: storage,
            tikOperationFactory: MockedOperationProvider(),
            lifecycleNotifier: lifecycle,
            cdpProvider: { [unowned self] host in
                let cdp = CdpTracker(api: self.api, defaults: self.defaults, host: host)
                self.cdp = cdp
                return cdp
            },
            featuresClient: client,
            featuresStore: store
        )
    }

    private func start(_ accountId: Int = ACCOUNT_A, enableCdp: Bool = false) {
        tracker.start(accountId: accountId, pageTechnology: nil, endpoint: nil, enableCdp: enableCdp)
    }

    /// Makes every identity resolve answer with a master id, and returns an expectation that
    /// is fulfilled by the first one.
    private func expectResolve() -> XCTestExpectation {
        let resolved = XCTestExpectation(description: "identity resolve")
        resolved.assertForOverFulfill = false
        api.holdResolve = { completion in
            resolved.fulfill()
            completion(CdpIdentityResponse(masterId: UUID_A, rfv: nil, cohorts: [], segments: [], properties: [:]))
        }
        return resolved
    }

    /// Runs what is already in the main queue: the turn-on of the CDP hops to it.
    private func drainMain() {
        waitFor("main queue") { done in DispatchQueue.main.async(execute: done) }
    }

    /// Waits until the condition is true, without a fixed sleep. Fails after `timeout`.
    private func waitUntil(_ description: String, timeout: TimeInterval = 5, file: StaticString = #filePath, line: UInt = #line, _ condition: () -> Bool) {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() && Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))
        }
        XCTAssertTrue(condition(), "timed out: \(description)", file: file, line: line)
    }

    private var resolveCount: Int { api.locked { $0.resolveParams.count } }
    private var linkedValues: [String] { api.locked { $0.linkParams.map { $0.idValue } } }

    // MARK: - at start

    func testAStoredTrueTurnsTheCdpOnAlthoughTheArgumentIsFalse() {
        store.save(ACCOUNT_A, hasCdp: true)
        let resolved = expectResolve()

        start(enableCdp: false)

        XCTAssertTrue(config.cdpEnabled)
        wait(for: [resolved], timeout: 3)
    }

    func testAStoredFalseKeepsTheCdpOffAlthoughTheArgumentIsTrue() {
        store.save(ACCOUNT_A, hasCdp: false)

        start(enableCdp: true)
        cdp.drainForTesting()

        XCTAssertFalse(config.cdpEnabled)
        XCTAssertEqual(resolveCount, 0)
    }

    func testWithNothingStoredTheArgumentDecides() {
        start(enableCdp: false)
        XCTAssertFalse(config.cdpEnabled)
        cdp.drainForTesting()
        XCTAssertEqual(resolveCount, 0)
    }

    func testWithNothingStoredATrueArgumentTurnsTheCdpOn() {
        let resolved = expectResolve()

        start(enableCdp: true)

        XCTAssertTrue(config.cdpEnabled)
        wait(for: [resolved], timeout: 3)
    }

    func testTheStoredAnswerOfAnotherAccountIsNotUsed() {
        store.save(ACCOUNT_B, hasCdp: true)

        start(ACCOUNT_A, enableCdp: false)

        XCTAssertFalse(config.cdpEnabled)
    }

    func testStartAsksOnceForTheAccount() {
        start()

        XCTAssertEqual(client.siteIds, [ACCOUNT_A])
        XCTAssertTrue(store.isFresh(ACCOUNT_A))
    }

    func testATrackerWithoutAFeaturesClientUsesTheArgumentAndAsksNothing() {
        tracker.stopTracking()
        tracker = CompassTracker(
            config: config,
            storage: storage,
            tikOperationFactory: MockedOperationProvider(),
            lifecycleNotifier: lifecycle,
            cdpProvider: { [unowned self] host in
                let cdp = CdpTracker(api: self.api, defaults: self.defaults, host: host)
                self.cdp = cdp
                return cdp
            }
        )
        store.save(ACCOUNT_A, hasCdp: false)

        start(enableCdp: true)

        XCTAssertTrue(config.cdpEnabled)
        XCTAssertEqual(client.siteIds, [])
    }

    // MARK: - the answer

    func testAnAnswerTrueIsSavedAndTurnsTheCdpOnWithResolveAndTheStoredLogin() {
        tracker.setSiteUserId("site-user-1")
        start(enableCdp: false)
        cdp.drainForTesting()
        XCTAssertFalse(config.cdpEnabled)
        XCTAssertEqual(resolveCount, 0)
        XCTAssertEqual(linkedValues, [])
        let resolved = expectResolve()

        client.answer(0, hasCdp: true)

        XCTAssertEqual(store.read(ACCOUNT_A), true)
        drainMain()
        XCTAssertTrue(config.cdpEnabled)
        wait(for: [resolved], timeout: 3)
        waitUntil("the stored login is linked") { self.linkedValues == ["site-user-1"] }
        XCTAssertEqual(api.locked { $0.linkParams.first?.idType }, CdpIdentityTypes.registeredUserId)
    }

    func testAnAnswerFalseWhileTheCdpIsOnIsSavedAndTheCdpStaysOn() {
        let resolved = expectResolve()
        start(enableCdp: true)
        wait(for: [resolved], timeout: 3)

        client.answer(0, hasCdp: false)
        drainMain()

        XCTAssertEqual(store.read(ACCOUNT_A), false)
        XCTAssertTrue(config.cdpEnabled)
    }

    func testAnAnswerFalseWhileTheCdpIsOffIsSavedAndTheCdpStaysOff() {
        start(enableCdp: false)

        client.answer(0, hasCdp: false)
        drainMain()
        cdp.drainForTesting()

        XCTAssertEqual(store.read(ACCOUNT_A), false)
        XCTAssertFalse(config.cdpEnabled)
        XCTAssertEqual(resolveCount, 0)
    }

    func testAnAnswerTrueWhileTheCdpIsOnDoesNotStartItAgain() {
        let resolved = expectResolve()
        start(enableCdp: true)
        wait(for: [resolved], timeout: 3)
        cdp.manager.resolveAndWait(self)
        let resolvesBefore = resolveCount

        client.answer(0, hasCdp: true)
        drainMain()
        cdp.manager.resolveAndWait(self)

        XCTAssertEqual(store.read(ACCOUNT_A), true)
        XCTAssertTrue(config.cdpEnabled)
        XCTAssertEqual(resolveCount, resolvesBefore)
    }

    func testAFailureSavesNothingAndChangesNothing() {
        start(enableCdp: false)

        client.answer(0, hasCdp: nil)
        drainMain()

        XCTAssertNil(store.read(ACCOUNT_A))
        XCTAssertFalse(config.cdpEnabled)
    }

    func testAFailureKeepsTheCdpOnWhenTheArgumentTurnedItOn() {
        start(enableCdp: true)

        client.answer(0, hasCdp: nil)
        drainMain()

        XCTAssertNil(store.read(ACCOUNT_A))
        XCTAssertTrue(config.cdpEnabled)
    }

    func testAFailedAttemptIsNotRepeatedInside30Minutes() {
        start()
        client.answer(0, hasCdp: nil)

        start()
        lifecycle.onForeground?()
        now += SDK_FEATURES_TTL_MS - 1
        start()
        lifecycle.onForeground?()

        XCTAssertEqual(client.siteIds, [ACCOUNT_A])
    }

    func testAnAttemptWithoutAnAnswerYetIsNotRepeated() {
        start()

        start()
        lifecycle.onForeground?()

        XCTAssertEqual(client.siteIds, [ACCOUNT_A])
    }

    func testAnAnswerForAnAccountThatTheTrackerLeftIsSavedButNotApplied() {
        start(ACCOUNT_A, enableCdp: false)
        start(ACCOUNT_B, enableCdp: false)
        XCTAssertEqual(client.siteIds, [ACCOUNT_A, ACCOUNT_B])

        client.answer(0, hasCdp: true)
        drainMain()
        cdp.drainForTesting()

        XCTAssertEqual(store.read(ACCOUNT_A), true)
        XCTAssertNil(store.read(ACCOUNT_B))
        XCTAssertFalse(config.cdpEnabled)
        XCTAssertEqual(resolveCount, 0)
    }

    // MARK: - a repeated start

    func testARepeatedStartForTheSameAccountKeepsTheCdpOnWhenTheStoredAnswerIsNowFalse() {
        let resolved = expectResolve()
        start(ACCOUNT_A, enableCdp: true)
        wait(for: [resolved], timeout: 3)
        client.answer(0, hasCdp: false)
        XCTAssertEqual(store.read(ACCOUNT_A), false)

        start(ACCOUNT_A, enableCdp: true)
        XCTAssertTrue(config.cdpEnabled)

        start(ACCOUNT_A, enableCdp: false)
        XCTAssertTrue(config.cdpEnabled)
    }

    func testAStoredFalseAppliesAtTheNextStartOfTheApp() {
        start(ACCOUNT_A, enableCdp: true)
        client.answer(0, hasCdp: false)
        XCTAssertTrue(config.cdpEnabled)

        // A new process: a new config and a new tracker over the same store.
        tracker.stopTracking()
        config = TrackingConfig()
        tracker = makeTracker(client: client)
        start(ACCOUNT_A, enableCdp: true)

        XCTAssertFalse(config.cdpEnabled)
    }

    func testAStartForAnotherAccountUsesTheStoredAnswerOfThatAccount() {
        store.save(ACCOUNT_B, hasCdp: false)
        start(ACCOUNT_A, enableCdp: true)
        XCTAssertTrue(config.cdpEnabled)

        start(ACCOUNT_B, enableCdp: true)

        XCTAssertFalse(config.cdpEnabled)
    }

    func testAStartForAnotherAccountWithNothingStoredUsesTheArgument() {
        start(ACCOUNT_A, enableCdp: true)
        XCTAssertTrue(config.cdpEnabled)

        start(ACCOUNT_B, enableCdp: false)

        XCTAssertFalse(config.cdpEnabled)
    }

    // MARK: - foreground

    func testAForegroundAsksAgainWhenTheLastAttemptIs30MinutesOld() {
        start()
        client.answer(0, hasCdp: nil)

        now += SDK_FEATURES_TTL_MS
        lifecycle.onForeground?()

        XCTAssertEqual(client.siteIds, [ACCOUNT_A, ACCOUNT_A])
    }

    func testAnAnswerTrueAfterAForegroundTurnsTheCdpOn() {
        start(enableCdp: false)
        client.answer(0, hasCdp: false)
        now += SDK_FEATURES_TTL_MS
        lifecycle.onForeground?()
        XCTAssertEqual(client.siteIds.count, 2)
        let resolved = expectResolve()

        client.answer(1, hasCdp: true)
        drainMain()

        XCTAssertEqual(store.read(ACCOUNT_A), true)
        XCTAssertTrue(config.cdpEnabled)
        wait(for: [resolved], timeout: 3)
    }

    func testAForegroundBeforeStartAsksNothing() {
        lifecycle.onForeground?()

        XCTAssertEqual(client.siteIds, [])
    }

    // MARK: - over the network client

    func testTheRealClientTurnsTheCdpOnFromTheAnswerOfTheEndpoint() {
        FeaturesStubURLProtocol.answer = .response(200, "{\"hasCdp\":true}")
        tracker.stopTracking()
        tracker = makeTracker(client: SdkFeaturesApiClient(
            session: FeaturesStubURLProtocol.session(),
            baseUrl: { URL(string: "https://features.test/api") }
        ))
        let resolved = expectResolve()

        start(enableCdp: false)
        XCTAssertFalse(config.cdpEnabled)

        waitUntil("the CDP turns on") { self.config.cdpEnabled }
        XCTAssertEqual(store.read(ACCOUNT_A), true)
        XCTAssertEqual(FeaturesStubURLProtocol.requests.map { $0.url?.absoluteString }, ["https://features.test/api/site/sdk/features?siteId=\(ACCOUNT_A)"])
        wait(for: [resolved], timeout: 3)
    }

    func testTheRealClientChangesNothingWhenTheEndpointFails() {
        FeaturesStubURLProtocol.answer = .response(503, "")
        tracker.stopTracking()
        let answered = XCTestExpectation(description: "answered")
        let realClient = ObservedFeaturesClient(
            session: FeaturesStubURLProtocol.session(),
            baseUrl: { URL(string: "https://features.test/api") }
        )
        realClient.onResult = { _ in answered.fulfill() }
        tracker = makeTracker(client: realClient)

        start(enableCdp: false)
        wait(for: [answered], timeout: 5)
        drainMain()
        start(enableCdp: false)
        lifecycle.onForeground?()

        XCTAssertNil(store.read(ACCOUNT_A))
        XCTAssertFalse(config.cdpEnabled)
        XCTAssertEqual(FeaturesStubURLProtocol.requests.count, 1)
    }
}

/// Records each request and keeps its completion until the test answers it.
private final class HeldFeaturesClient: SdkFeaturesApiClient {
    private var completions: [(SdkFeatures?) -> Void] = []
    private(set) var siteIds: [Int] = []

    init() {
        super.init(session: .shared, baseUrl: { nil })
    }

    override func fetch(siteId: Int, completion: @escaping (SdkFeatures?) -> Void) {
        siteIds.append(siteId)
        completions.append(completion)
    }

    /// Answers the request at `index`; nil is a failure.
    func answer(_ index: Int, hasCdp: Bool?) {
        completions[index](hasCdp.map { SdkFeatures(hasCdp: $0) })
    }
}

/// The real client, with a hook that runs after the tracker handled each result.
private final class ObservedFeaturesClient: SdkFeaturesApiClient {
    var onResult: ((SdkFeatures?) -> Void)?

    override func fetch(siteId: Int, completion: @escaping (SdkFeatures?) -> Void) {
        super.fetch(siteId: siteId) { [weak self] result in
            completion(result)
            self?.onResult?(result)
        }
    }
}

/// Captures the foreground callback so a test can fire it.
private final class FeaturesLifecycleNotifier: AppLifecycleNotifierUseCase {
    var onForeground: (() -> Void)?

    func listen(onForeground: @escaping () -> Void, onBackground: @escaping () -> Void) {
        self.onForeground = onForeground
    }

    func unlisten() {}
}
