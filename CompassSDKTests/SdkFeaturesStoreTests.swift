//
//  SdkFeaturesStoreTests.swift
//  CompassSDKTests
//
//  The stored answer of the features endpoint and the attempt clock, over a `UserDefaults`
//  suite that is wiped between tests and a clock that the test moves.
//

import XCTest
@testable import MarfeelSDK_iOS

final class SdkFeaturesStoreTests: XCTestCase {
    private var suiteName: String!
    private var defaults: UserDefaults!
    private var now: Int64 = 0
    private var store: SdkFeaturesStore!

    override func setUp() {
        super.setUp()
        suiteName = "SdkFeaturesStoreTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
        now = 1_700_000_000_000
        store = SdkFeaturesStore(defaults: defaults, clock: { [unowned self] in self.now })
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        super.tearDown()
    }

    func testNothingStoredReadsNilAndIsNotFresh() {
        XCTAssertNil(store.read(1))
        XCTAssertFalse(store.isFresh(1))
    }

    func testSaveThenReadKeepsTrueAndFalse() {
        store.save(1, hasCdp: true)
        XCTAssertEqual(store.read(1), true)

        store.save(1, hasCdp: false)
        XCTAssertEqual(store.read(1), false)
    }

    func testTheAnswerAndTheAttemptAreKeptPerAccount() {
        store.save(1, hasCdp: true)
        store.save(2, hasCdp: false)
        store.markAttempt(1)

        XCTAssertEqual(store.read(1), true)
        XCTAssertEqual(store.read(2), false)
        XCTAssertNil(store.read(3))
        XCTAssertTrue(store.isFresh(1))
        XCTAssertFalse(store.isFresh(2))
    }

    func testAnAttemptIsFreshUntilTheTtl() {
        store.markAttempt(1)
        XCTAssertTrue(store.isFresh(1))

        now += SDK_FEATURES_TTL_MS - 1
        XCTAssertTrue(store.isFresh(1))

        now += 1
        XCTAssertFalse(store.isFresh(1))

        now += 24 * 60 * 60 * 1000
        XCTAssertFalse(store.isFresh(1))
    }

    func testTheTtlIs30Minutes() {
        XCTAssertEqual(SDK_FEATURES_TTL_MS, 30 * 60 * 1000)
    }

    func testANegativeAgeIsNotFresh() {
        store.markAttempt(1)

        now -= 1
        XCTAssertFalse(store.isFresh(1))
    }

    func testAFailedAttemptKeepsTheAnswerEmpty() {
        store.markAttempt(1)

        XCTAssertNil(store.read(1))
        XCTAssertTrue(store.isFresh(1))
    }

    func testAnAttemptDoesNotChangeTheStoredAnswer() {
        store.save(1, hasCdp: true)
        now += SDK_FEATURES_TTL_MS * 10
        store.markAttempt(1)

        XCTAssertEqual(store.read(1), true)
    }

    func testTheAnswerHasNoExpiry() {
        store.save(1, hasCdp: false)
        now += 365 * 24 * 60 * 60 * 1000

        XCTAssertEqual(store.read(1), false)
    }

    func testAnotherStoreOverTheSameSuiteReadsTheSameValues() {
        store.save(1, hasCdp: true)
        store.markAttempt(1)

        let other = SdkFeaturesStore(defaults: UserDefaults(suiteName: suiteName)!, clock: { [unowned self] in self.now })
        XCTAssertEqual(other.read(1), true)
        XCTAssertTrue(other.isFresh(1))
    }
}
