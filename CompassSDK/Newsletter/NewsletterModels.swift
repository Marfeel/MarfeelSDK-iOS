//
//  NewsletterModels.swift
//  CompassSDK
//
//  Public models of the newsletter module. Mirrors NewsletterModels.kt and the types of
//  the web `packages/newsletter/src/index.ts`.
//

import Foundation

/// A newsletter that the site lists on its subscription page.
public struct Newsletter {
    public let id: String
    public let name: String
    public let slug: String?
    public let description: String?
    public let image: String?
    public let tags: [String]
    /// The schedule as stored. The hour and minute of each slot are in `timezone`.
    public let schedule: [String: Any]?
    /// IANA zone of the schedule.
    public let timezone: String?
    public let brand: String?
    public let category: String?
    /// Display data only: Marfeel does not restrict who subscribes, so the app (or the server of
    /// the publisher) decides whom its form lets subscribe. False when the server does not send it.
    public let subscribersOnly: Bool
    /// `NewsletterState.subscribed` or `NewsletterState.notSubscribed`. Nil when Marfeel does not know
    /// the reader yet: the CDP is off, the reader refused consent, or no resolve ended.
    public let state: String?

    public init(
        id: String,
        name: String,
        slug: String? = nil,
        description: String? = nil,
        image: String? = nil,
        tags: [String] = [],
        schedule: [String: Any]? = nil,
        timezone: String? = nil,
        brand: String? = nil,
        category: String? = nil,
        subscribersOnly: Bool = false,
        state: String? = nil
    ) {
        self.id = id
        self.name = name
        self.slug = slug
        self.description = description
        self.image = image
        self.tags = tags
        self.schedule = schedule
        self.timezone = timezone
        self.brand = brand
        self.category = category
        self.subscribersOnly = subscribersOnly
        self.state = state
    }

    internal static func parse(json: [String: Any]) -> Newsletter? {
        guard let id = json["id"] as? String else { return nil }

        return Newsletter(
            id: id,
            name: json["name"] as? String ?? "",
            slug: json["slug"] as? String,
            description: json["description"] as? String,
            image: json["image"] as? String,
            tags: (json["tags"] as? [Any])?.compactMap { $0 as? String } ?? [],
            schedule: json["schedule"] as? [String: Any],
            timezone: json["timezone"] as? String,
            brand: json["brand"] as? String,
            category: json["category"] as? String,
            subscribersOnly: json["subscribersOnly"] as? Bool ?? false,
            state: json["state"] as? String
        )
    }
}

public enum NewsletterState {
    public static let subscribed = "subscribed"
    public static let notSubscribed = "not_subscribed"
}

/// A publisher consent that the reader accepted with the subscription.
public struct NewsletterConsent {
    public let id: String
    public let versionId: String

    public init(id: String, versionId: String) {
        self.id = id
        self.versionId = versionId
    }
}

/// The answer for one newsletter of a subscribe call. `status` is `NewsletterSubscribeStatus.accepted`
/// or `NewsletterSubscribeStatus.notFound`. `accepted` does not confirm that the reader is subscribed:
/// call `getNewsletters` again to read the state.
public struct NewsletterSubscribeResult {
    public let id: String
    public let status: String

    public init(id: String, status: String) {
        self.id = id
        self.status = status
    }

    internal static func parse(json: [String: Any]) -> NewsletterSubscribeResult? {
        guard let id = json["id"] as? String else { return nil }

        return NewsletterSubscribeResult(id: id, status: json["status"] as? String ?? "")
    }
}

public enum NewsletterSubscribeStatus {
    public static let accepted = "accepted"
    public static let notFound = "not_found"
}

/// The failure of a newsletter call.
///
/// `status` is the HTTP status of the answer (400, 403, 404, 429, 503, ...). It is nil when there was
/// no answer: the 3 second timeout (message `timeout`), a network error, or an SDK that is not
/// initialized. `message` is the error text of the server, or `HTTP <status>` when the server gave none,
/// or `invalid response` for an answer that cannot be read.
public struct NewsletterError: Error, LocalizedError {
    public let status: Int?
    public let message: String

    public init(status: Int?, message: String) {
        self.status = status
        self.message = message
    }

    public var errorDescription: String? { message }

    internal static let timeout = NewsletterError(status: nil, message: "timeout")
    internal static let notInitialized = NewsletterError(status: nil, message: "not initialized")
}
