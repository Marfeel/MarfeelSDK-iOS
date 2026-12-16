//
//  Newsletters.swift
//  CompassSDK
//
//  Public entry point for the newsletters of the site. Mirrors Newsletters.kt and the web
//  `newsletter` SDK, and gives the same answers.
//
//  Each call has a limit of 3 seconds and completes with a `NewsletterError` when it fails:
//  with the HTTP status when the server answered (400, 403, 404, 429, 503), without it for a
//  timeout, a network error or an SDK that is not initialized. Completions always run on a
//  background queue, never on the thread of the caller: go to the main queue before you change the UI.
//

import Foundation

public protocol NewsletterTracking: AnyObject {
    /// The newsletters that the site lists on its subscription page.
    ///
    /// Each one has a `state` only when Marfeel knows the reader: the CDP is on, the reader did
    /// not refuse consent, and a resolve ended (in this run or an earlier one). The site's setting
    /// decides if the CDP is on; the deprecated `enableCdp` of `initialize` is only the starting
    /// value until that setting is known. The call does not wait for the master id.
    func getNewsletters(completion: @escaping (Result<[Newsletter], NewsletterError>) -> Void)

    /// The HTML of the latest sent edition of a listed newsletter. Fails with status 404 when
    /// the newsletter is not listed or has no sent edition.
    func getSampleEdition(id: String, completion: @escaping (Result<String, NewsletterError>) -> Void)

    /// Subscribes `email` to the newsletters, with the consents that the reader accepted (10 at most).
    ///
    /// The result has one answer for each newsletter. `accepted` does not confirm that the reader
    /// is subscribed: call `getNewsletters` again. Fails with status 429 after too many attempts.
    func subscribe(
        newsletterIds: [String],
        email: String,
        consents: [NewsletterConsent],
        completion: @escaping (Result<[NewsletterSubscribeResult], NewsletterError>) -> Void
    )
}

public extension NewsletterTracking {
    func subscribe(
        newsletterIds: [String],
        email: String,
        completion: @escaping (Result<[NewsletterSubscribeResult], NewsletterError>) -> Void
    ) {
        subscribe(newsletterIds: newsletterIds, email: email, consents: [], completion: completion)
    }
}

public enum Newsletters {
    public static var shared: NewsletterTracking { NewslettersTracker.shared }
}

/// What the newsletter module reads from the tracker, which owns the account, the consent and the page.
internal protocol NewsletterHost: AnyObject {
    var newsletterAccountId: Int? { get }
    /// The master id that the SDK has now, only behind the gate of the beacon (CDP on and
    /// consent that is not refused). It is never awaited.
    var newsletterMasterId: String? { get }
    /// The web sends the page URL: here it is the tracked page, or the URL that `trackScreen` makes.
    var newsletterPageUrl: String? { get }
}

internal final class NewslettersTracker: NewsletterTracking {
    static let shared = NewslettersTracker()

    private let api: NewsletterApiClient
    private let host: NewsletterHost

    init(api: NewsletterApiClient = NewsletterApiClient(), host: NewsletterHost = CompassTracker.shared) {
        self.api = api
        self.host = host
    }

    func getNewsletters(completion: @escaping (Result<[Newsletter], NewsletterError>) -> Void) {
        guard let siteId = host.newsletterAccountId else {
            api.fail(.notInitialized, completion)
            return
        }
        api.getNewsletters(siteId: siteId, masterId: host.newsletterMasterId, completion: completion)
    }

    func getSampleEdition(id: String, completion: @escaping (Result<String, NewsletterError>) -> Void) {
        guard let siteId = host.newsletterAccountId else {
            api.fail(.notInitialized, completion)
            return
        }
        api.getSampleEdition(siteId: siteId, id: id, completion: completion)
    }

    func subscribe(
        newsletterIds: [String],
        email: String,
        consents: [NewsletterConsent],
        completion: @escaping (Result<[NewsletterSubscribeResult], NewsletterError>) -> Void
    ) {
        guard let siteId = host.newsletterAccountId else {
            api.fail(.notInitialized, completion)
            return
        }
        api.subscribe(
            siteId: siteId,
            newsletterIds: newsletterIds,
            email: email,
            masterId: host.newsletterMasterId,
            consents: consents,
            url: host.newsletterPageUrl,
            timezone: TimeZone.current.identifier,
            completion: completion
        )
    }
}
