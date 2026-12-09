//
//  NewsletterApiClient.swift
//  CompassSDK
//
//  URLSession networking for the newsletter endpoints. Mirrors NewsletterApiClient.kt and the
//  web `packages/newsletter/src/client.ts`.
//
//  Unlike the CDP client, every failure completes with a `NewsletterError` that has the HTTP
//  status, as the web SDK rejects. A call has 3 seconds for the request and its body. Optional
//  fields are left out of the body, never sent as null. No cookies are sent. There is no check
//  of the input: the server does it. The trailing slashes of the paths are part of the contract,
//  so the URLs are built by string concatenation. Completions never run on the thread of the
//  caller: they run on a background queue, also for a failure that needs no request.
//

import Foundation
import UIKit

internal let NEWSLETTER_PATH = "/cdp/newsletter/"
internal let NEWSLETTER_TIMEOUT: TimeInterval = 3

internal final class NewsletterApiClient {
    private let session: URLSession
    private let baseUrl: () -> URL?
    private let timeout: TimeInterval
    private let queue = DispatchQueue(label: "com.marfeel.newsletter", qos: .utility)

    /// The endpoint is read on each call: `CompassTracker.initialize(endpoint:)` can come after
    /// the first use of `Newsletters.shared`.
    init(
        session: URLSession = .shared,
        baseUrl: @escaping () -> URL? = { TrackingConfig.shared.endpoint },
        timeout: TimeInterval = NEWSLETTER_TIMEOUT
    ) {
        self.session = session
        self.baseUrl = baseUrl
        self.timeout = timeout
    }

    private var baseString: String {
        guard let string = baseUrl()?.absoluteString else { return "" }
        return (string.hasSuffix("/") ? String(string.dropLast()) : string) + NEWSLETTER_PATH
    }

    private var userAgent: String {
        let deviceType = UIDevice.current.userInterfaceIdiom == .pad ? "tablet" : "mobile"
        return "Marfeel-iOS-SDK/\(SDK_VERSION) (\(UIDevice.current.model)) \(deviceType)"
    }

    func getNewsletters(
        siteId: Int,
        masterId: String?,
        completion: @escaping (Result<[Newsletter], NewsletterError>) -> Void
    ) {
        var body: [String: Any] = ["site_id": siteId]
        if let masterId = masterId { body["master_id"] = masterId }

        send(post(path: "newsletters/", body: body), read: { data in
            NewsletterApiClient.array(data, key: "newsletters")?.compactMap { ($0 as? [String: Any]).flatMap(Newsletter.parse) }
        }, completion: completion)
    }

    func getSampleEdition(
        siteId: Int,
        id: String,
        completion: @escaping (Result<String, NewsletterError>) -> Void
    ) {
        var components = URLComponents(string: baseString + "sample/")
        components?.queryItems = [
            URLQueryItem(name: "site_id", value: String(siteId)),
            URLQueryItem(name: "newsletter_id", value: id)
        ]

        // URLComponents leaves "+" as it is, and a server reads it as a space. The web and Android send %2B.
        let query = components?.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        components?.percentEncodedQuery = query

        // Never fails: a byte that is not UTF-8 becomes U+FFFD, as in the web and Android SDKs.
        send(components?.url.map { URLRequest(url: $0) }, read: { String(decoding: $0, as: UTF8.self) }, completion: completion)
    }

    func subscribe(
        siteId: Int,
        newsletterIds: [String],
        email: String,
        masterId: String?,
        consents: [NewsletterConsent],
        url: String?,
        timezone: String?,
        completion: @escaping (Result<[NewsletterSubscribeResult], NewsletterError>) -> Void
    ) {
        var body: [String: Any] = [
            "site_id": siteId,
            "newsletter_ids": newsletterIds,
            "email": email
        ]
        if let masterId = masterId { body["master_id"] = masterId }
        if !consents.isEmpty {
            body["consents"] = consents.map { ["id": $0.id, "version_id": $0.versionId] }
        }
        if let url = url { body["url"] = url }
        if let timezone = timezone { body["timezone"] = timezone }

        send(post(path: "subscribe/", body: body), read: { data in
            NewsletterApiClient.array(data, key: "results")?.compactMap { ($0 as? [String: Any]).flatMap(NewsletterSubscribeResult.parse) }
        }, completion: completion)
    }

    // MARK: - Transport

    private func post(path: String, body: [String: Any]) -> URLRequest? {
        guard let url = URL(string: baseString + path),
              let data = try? JSONSerialization.data(withJSONObject: body) else {
            return nil
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = data
        request.addValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")

        return request
    }

    /// Runs the request and reads a 2xx body with `read`. Completes exactly once: with the value,
    /// or with a `NewsletterError`. The timer gives the limit for the whole call, because the
    /// `timeoutInterval` of a request only limits the time without data.
    private func send<T>(
        _ request: URLRequest?,
        read: @escaping (Data) -> T?,
        completion: @escaping (Result<T, NewsletterError>) -> Void
    ) {
        guard var request = request else {
            fail(NewsletterError(status: nil, message: "invalid request"), completion)
            return
        }
        request.timeoutInterval = timeout
        request.httpShouldHandleCookies = false
        request.addValue(userAgent, forHTTPHeaderField: "User-Agent")

        let once = NewsletterOnce(completion)
        let task = session.dataTask(with: request) { data, response, error in
            if let error = error {
                let nsError = error as NSError
                let timedOut = nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorTimedOut
                once.finish(.failure(timedOut ? .timeout : NewsletterError(status: nil, message: error.localizedDescription)))
                return
            }
            guard let http = response as? HTTPURLResponse else {
                once.finish(.failure(NewsletterError(status: nil, message: "invalid response")))
                return
            }
            guard (200..<300).contains(http.statusCode) else {
                let message = NewsletterApiClient.errorMessage(data) ?? "HTTP \(http.statusCode)"
                once.finish(.failure(NewsletterError(status: http.statusCode, message: message)))
                return
            }
            guard let value = read(data ?? Data()) else {
                once.finish(.failure(NewsletterError(status: nil, message: "invalid response")))
                return
            }
            once.finish(.success(value))
        }
        task.resume()

        queue.asyncAfter(deadline: .now() + timeout) {
            if once.finish(.failure(.timeout)) { task.cancel() }
        }
    }

    /// Delivers a failure that needs no request, off the thread of the caller as every other result.
    func fail<T>(_ error: NewsletterError, _ completion: @escaping (Result<T, NewsletterError>) -> Void) {
        queue.async { completion(.failure(error)) }
    }

    /// The `error` field of a `{"error": "..."}` body, or nil.
    private static func errorMessage(_ data: Data?) -> String? {
        guard let data = data,
              let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let message = root["error"] as? String, !message.isEmpty else {
            return nil
        }
        return message
    }

    /// The array under `key` of a JSON object; empty when the key has no array, nil when the body is not a JSON object.
    private static func array(_ data: Data, key: String) -> [Any]? {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        return root[key] as? [Any] ?? []
    }
}

/// Delivers the first result only: the answer and the timer race.
private final class NewsletterOnce<T> {
    private let lock = NSLock()
    private var completion: ((Result<T, NewsletterError>) -> Void)?

    init(_ completion: @escaping (Result<T, NewsletterError>) -> Void) {
        self.completion = completion
    }

    /// True when this call delivered the result.
    @discardableResult
    func finish(_ result: Result<T, NewsletterError>) -> Bool {
        lock.lock()
        let deliver = completion
        completion = nil
        lock.unlock()

        deliver?(result)
        return deliver != nil
    }
}
