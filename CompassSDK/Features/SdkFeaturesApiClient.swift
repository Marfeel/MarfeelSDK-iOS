//
//  SdkFeaturesApiClient.swift
//  CompassSDK
//
//  Reads the features that the site has enabled for the SDK. One GET, no cookies, 3 seconds
//  for the whole call. Every failure (network, status that is not 2xx, a body that is not the
//  expected JSON) completes with nil. Fields that the SDK does not know are ignored.
//  The completion runs once, on a background queue.
//

import Foundation
import UIKit

internal let SDK_FEATURES_PATH = "/site/sdk/features"
internal let SDK_FEATURES_TIMEOUT: TimeInterval = 3

internal struct SdkFeatures: Equatable {
    let hasCdp: Bool
}

internal class SdkFeaturesApiClient {
    private let session: URLSession
    private let baseUrl: () -> URL?
    private let timeout: TimeInterval
    private let queue = DispatchQueue(label: "com.marfeel.sdkfeatures", qos: .utility)

    init(
        session: URLSession = .shared,
        baseUrl: @escaping () -> URL? = { Bundle.main.compassFeaturesEndpoint },
        timeout: TimeInterval = SDK_FEATURES_TIMEOUT
    ) {
        self.session = session
        self.baseUrl = baseUrl
        self.timeout = timeout
    }

    private var userAgent: String {
        let deviceType = UIDevice.current.userInterfaceIdiom == .pad ? "tablet" : "mobile"
        return "Marfeel-iOS-SDK/\(SDK_VERSION) (\(UIDevice.current.model)) \(deviceType)"
    }

    func fetch(siteId: Int, completion: @escaping (SdkFeatures?) -> Void) {
        let once = SdkFeaturesOnce(completion)

        guard let request = request(siteId: siteId) else {
            queue.async { once.finish(nil) }
            return
        }

        let task = session.dataTask(with: request) { data, response, error in
            guard error == nil,
                  let http = response as? HTTPURLResponse,
                  (200..<300).contains(http.statusCode),
                  let data = data else {
                once.finish(nil)
                return
            }
            once.finish(SdkFeaturesApiClient.parse(data))
        }
        task.resume()

        // The timeout of the request only limits the time without data: this limits the whole call.
        queue.asyncAfter(deadline: .now() + timeout) {
            if once.finish(nil) { task.cancel() }
        }
    }

    private func request(siteId: Int) -> URLRequest? {
        guard let base = baseUrl()?.absoluteString else { return nil }
        let root = base.hasSuffix("/") ? String(base.dropLast()) : base

        var components = URLComponents(string: root + SDK_FEATURES_PATH)
        components?.queryItems = [URLQueryItem(name: "siteId", value: String(siteId))]
        guard let url = components?.url else { return nil }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = timeout
        request.httpShouldHandleCookies = false
        // No HTTP cache: the store decides how often the endpoint is asked.
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.addValue(userAgent, forHTTPHeaderField: "User-Agent")

        return request
    }

    /// Nil when the body is not a JSON object with a boolean `hasCdp`.
    static func parse(_ data: Data) -> SdkFeatures? {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let number = root["hasCdp"] as? NSNumber,
              CFGetTypeID(number) == CFBooleanGetTypeID() else {
            return nil
        }
        return SdkFeatures(hasCdp: number.boolValue)
    }
}

/// Delivers the first result only: the answer and the timer race.
private final class SdkFeaturesOnce {
    private let lock = NSLock()
    private var completion: ((SdkFeatures?) -> Void)?

    init(_ completion: @escaping (SdkFeatures?) -> Void) {
        self.completion = completion
    }

    /// True when this call delivered the result.
    @discardableResult
    func finish(_ result: SdkFeatures?) -> Bool {
        lock.lock()
        let deliver = completion
        completion = nil
        lock.unlock()

        deliver?(result)
        return deliver != nil
    }
}
