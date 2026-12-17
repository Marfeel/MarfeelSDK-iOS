//
//  SdkFeaturesStore.swift
//  CompassSDK
//
//  The last answer of the features endpoint and the time of the last attempt, per account.
//  It has its own UserDefaults suite, not the tracker storage: that file is deleted when the
//  reader refuses consent, and this is a setting of the site, not data of the reader.
//
//  The answer has no expiry: it is used until a newer one replaces it. The attempt time limits
//  how often the endpoint is asked, also when it fails.
//

import Foundation

internal let SDK_FEATURES_SUITE_NAME = "com.marfeel.compass.sdkfeatures"
internal let SDK_FEATURES_TTL_MS: Int64 = 30 * 60 * 1000

internal final class SdkFeaturesStore {
    private let defaults: UserDefaults
    private let clock: () -> Int64

    init(
        defaults: UserDefaults = UserDefaults(suiteName: SDK_FEATURES_SUITE_NAME) ?? .standard,
        clock: @escaping () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) }
    ) {
        self.defaults = defaults
        self.clock = clock
    }

    private func hasCdpKey(_ accountId: Int) -> String { "sdk_features_has_cdp_\(accountId)" }
    private func attemptKey(_ accountId: Int) -> String { "sdk_features_attempt_ts_\(accountId)" }

    /// The last answer for this account, of any age; nil when there was none.
    func read(_ accountId: Int) -> Bool? {
        return (defaults.object(forKey: hasCdpKey(accountId)) as? NSNumber)?.boolValue
    }

    /// True when the last attempt for this account is younger than the TTL.
    func isFresh(_ accountId: Int) -> Bool {
        guard let ts = (defaults.object(forKey: attemptKey(accountId)) as? NSNumber)?.int64Value else { return false }
        let age = clock() - ts
        // A negative age means the clock of the device went back: ask again.
        return age >= 0 && age < SDK_FEATURES_TTL_MS
    }

    func markAttempt(_ accountId: Int) {
        defaults.set(NSNumber(value: clock()), forKey: attemptKey(accountId))
    }

    func save(_ accountId: Int, hasCdp: Bool) {
        defaults.set(hasCdp, forKey: hasCdpKey(accountId))
    }
}
