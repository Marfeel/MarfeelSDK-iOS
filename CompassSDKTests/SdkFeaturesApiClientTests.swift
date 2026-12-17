//
//  SdkFeaturesApiClientTests.swift
//  CompassSDKTests
//
//  The features request against a stubbed `URLProtocol`: what goes on the wire, which
//  answers are accepted, and that the completion runs once also when the timer wins.
//

import XCTest
@testable import MarfeelSDK_iOS

/// Answers every request of a session from a script. Shared state is behind a lock: the
/// loading runs on a URLSession thread.
final class FeaturesStubURLProtocol: URLProtocol {
    enum Answer {
        case response(Int, String)
        case failure(Error)
        /// Answers after the delay, also when the request was cancelled in the meantime.
        case late(TimeInterval, Int, String)
    }

    private static let lock = NSLock()
    private static var _answer: Answer = .response(200, "{}")
    private static var _requests: [URLRequest] = []
    private static var _onLateAnswer: (() -> Void)?

    static var answer: Answer {
        get { lock.lock(); defer { lock.unlock() }; return _answer }
        set { lock.lock(); _answer = newValue; lock.unlock() }
    }

    static var requests: [URLRequest] {
        lock.lock(); defer { lock.unlock() }
        return _requests
    }

    /// Runs after a `.late` answer was handed to the loading system.
    static var onLateAnswer: (() -> Void)? {
        get { lock.lock(); defer { lock.unlock() }; return _onLateAnswer }
        set { lock.lock(); _onLateAnswer = newValue; lock.unlock() }
    }

    static func reset() {
        lock.lock()
        _answer = .response(200, "{}")
        _requests = []
        _onLateAnswer = nil
        lock.unlock()
    }

    static func session() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [FeaturesStubURLProtocol.self]
        return URLSession(configuration: configuration)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        FeaturesStubURLProtocol.lock.lock()
        FeaturesStubURLProtocol._requests.append(request)
        let answer = FeaturesStubURLProtocol._answer
        FeaturesStubURLProtocol.lock.unlock()

        switch answer {
        case let .response(status, body):
            send(status, body)
        case let .failure(error):
            client?.urlProtocol(self, didFailWithError: error)
        case let .late(delay, status, body):
            DispatchQueue.global().asyncAfter(deadline: .now() + delay) {
                self.send(status, body)
                FeaturesStubURLProtocol.onLateAnswer?()
            }
        }
    }

    private func send(_ status: Int, _ body: String) {
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

final class SdkFeaturesApiClientTests: XCTestCase {
    private var client: SdkFeaturesApiClient!

    override func setUp() {
        super.setUp()
        FeaturesStubURLProtocol.reset()
        client = makeClient()
    }

    override func tearDown() {
        FeaturesStubURLProtocol.reset()
        super.tearDown()
    }

    private func makeClient(base: String? = "https://features.test/api", timeout: TimeInterval = SDK_FEATURES_TIMEOUT) -> SdkFeaturesApiClient {
        SdkFeaturesApiClient(
            session: FeaturesStubURLProtocol.session(),
            baseUrl: { base.flatMap { URL(string: $0) } },
            timeout: timeout
        )
    }

    private func respond(_ status: Int, _ body: String) {
        FeaturesStubURLProtocol.answer = .response(status, body)
    }

    /// The outer optional is nil when the completion did not run.
    private func fetch(_ siteId: Int = 1659, with client: SdkFeaturesApiClient? = nil) -> SdkFeatures?? {
        var result: SdkFeatures??
        waitFor("fetch") { done in
            (client ?? self.client).fetch(siteId: siteId) { result = .some($0); done() }
        }
        return result
    }

    private func parse(_ body: String) -> SdkFeatures? {
        SdkFeaturesApiClient.parse(Data(body.utf8))
    }

    // MARK: - parse

    func testParseAcceptsABooleanHasCdp() {
        XCTAssertEqual(parse("{\"hasCdp\":true}"), SdkFeatures(hasCdp: true))
        XCTAssertEqual(parse("{\"hasCdp\":false}"), SdkFeatures(hasCdp: false))
        XCTAssertEqual(parse(" {\n  \"hasCdp\" : true\n} "), SdkFeatures(hasCdp: true))
    }

    func testParseIgnoresFieldsThatItDoesNotKnow() {
        XCTAssertEqual(parse("{\"hasCdp\":true,\"hasOther\":false,\"list\":[1,2],\"nested\":{\"hasCdp\":false}}"), SdkFeatures(hasCdp: true))
    }

    func testParseRejectsAValueThatIsNotABoolean() {
        XCTAssertNil(parse("{\"hasCdp\":1}"))
        XCTAssertNil(parse("{\"hasCdp\":0}"))
        XCTAssertNil(parse("{\"hasCdp\":1.0}"))
        XCTAssertNil(parse("{\"hasCdp\":\"true\"}"))
        XCTAssertNil(parse("{\"hasCdp\":null}"))
        XCTAssertNil(parse("{\"hasCdp\":[true]}"))
        XCTAssertNil(parse("{\"hasCdp\":{\"value\":true}}"))
    }

    func testParseRejectsABodyThatIsNotTheExpectedObject() {
        XCTAssertNil(parse("{}"))
        XCTAssertNil(parse("{\"hascdp\":true}"))
        XCTAssertNil(parse("{\"other\":true}"))
        XCTAssertNil(parse("[{\"hasCdp\":true}]"))
        XCTAssertNil(parse("true"))
        XCTAssertNil(parse("<html><body>Service Unavailable</body></html>"))
        XCTAssertNil(parse("{\"hasCdp\":tru"))
        XCTAssertNil(SdkFeaturesApiClient.parse(Data()))
    }

    // MARK: - fetch

    func testFetchDeliversTheAnswer() {
        respond(200, "{\"hasCdp\":true}")
        XCTAssertEqual(fetch(), .some(SdkFeatures(hasCdp: true)))

        respond(200, "{\"hasCdp\":false}")
        XCTAssertEqual(fetch(), .some(SdkFeatures(hasCdp: false)))
    }

    func testFetchSendsOneGetWithTheSiteIdAndNoBody() {
        respond(200, "{\"hasCdp\":true}")
        _ = fetch(1659)

        XCTAssertEqual(FeaturesStubURLProtocol.requests.count, 1)
        let request = FeaturesStubURLProtocol.requests[0]
        let components = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)
        XCTAssertEqual(request.httpMethod, "GET")
        XCTAssertEqual(components?.scheme, "https")
        XCTAssertEqual(components?.host, "features.test")
        XCTAssertEqual(components?.path, "/api/site/sdk/features")
        XCTAssertEqual(components?.queryItems, [URLQueryItem(name: "siteId", value: "1659")])
        XCTAssertNil(request.httpBody)
        XCTAssertNil(request.httpBodyStream)
    }

    func testFetchSendsTheSdkUserAgentAndSkipsTheHttpCacheAndCookies() {
        respond(200, "{\"hasCdp\":true}")
        _ = fetch()

        let request = FeaturesStubURLProtocol.requests[0]
        let userAgent = request.value(forHTTPHeaderField: "User-Agent") ?? ""
        XCTAssertTrue(userAgent.hasPrefix("Marfeel-iOS-SDK/\(SDK_VERSION) ("), userAgent)
        XCTAssertTrue(userAgent.hasSuffix(" mobile") || userAgent.hasSuffix(" tablet"), userAgent)
        XCTAssertEqual(request.cachePolicy, .reloadIgnoringLocalCacheData)
        XCTAssertFalse(request.httpShouldHandleCookies)
    }

    func testABaseUrlWithATrailingSlashGivesTheSamePath() {
        respond(200, "{\"hasCdp\":true}")
        _ = fetch(with: makeClient(base: "https://features.test/api/"))

        XCTAssertEqual(FeaturesStubURLProtocol.requests.first?.url?.absoluteString, "https://features.test/api/site/sdk/features?siteId=1659")
    }

    func testTheDefaultEndpointIsTheProductionApi() {
        XCTAssertEqual(COMPASS_FEATURES_DEFAULT_ENDPOINT, "https://api.newsroom.bi/api")
        XCTAssertEqual(SDK_FEATURES_PATH, "/site/sdk/features")
    }

    func testAStatusThatIsNot2xxDeliversNil() {
        for status in [400, 404, 500, 503] {
            respond(status, "{\"hasCdp\":true}")
            XCTAssertEqual(fetch(), .some(nil), "status \(status)")
        }
    }

    func testA200WithABodyThatIsNotTheExpectedJsonDeliversNil() {
        respond(200, "<html></html>")
        XCTAssertEqual(fetch(), .some(nil))

        respond(200, "{\"hasCdp\":\"true\"}")
        XCTAssertEqual(fetch(), .some(nil))

        respond(200, "")
        XCTAssertEqual(fetch(), .some(nil))
    }

    func testANetworkErrorDeliversNil() {
        FeaturesStubURLProtocol.answer = .failure(URLError(.notConnectedToInternet))
        XCTAssertEqual(fetch(), .some(nil))
    }

    func testWithoutABaseUrlItDeliversNilAndSendsNothing() {
        XCTAssertEqual(fetch(with: makeClient(base: nil)), .some(nil))
        XCTAssertEqual(FeaturesStubURLProtocol.requests.count, 0)
    }

    func testTheCompletionRunsOnceForAnAnswerInTime() {
        respond(200, "{\"hasCdp\":true}")
        let timeout: TimeInterval = 0.2
        let first = XCTestExpectation(description: "first completion")
        let second = XCTestExpectation(description: "second completion")
        second.isInverted = true
        let lock = NSLock()
        var calls = 0

        makeClient(timeout: timeout).fetch(siteId: 1) { _ in
            lock.lock(); calls += 1; let n = calls; lock.unlock()
            (n == 1 ? first : second).fulfill()
        }

        wait(for: [first], timeout: 3)
        // Long enough for the timer of the client to fire.
        wait(for: [second], timeout: timeout + 0.4)
    }

    func testATimeoutDeliversNilOnceAlsoWhenTheAnswerArrivesLater() {
        let lateAnswerSent = XCTestExpectation(description: "late answer sent")
        FeaturesStubURLProtocol.answer = .late(0.6, 200, "{\"hasCdp\":true}")
        let first = XCTestExpectation(description: "first completion")
        let second = XCTestExpectation(description: "second completion")
        second.isInverted = true
        let lock = NSLock()
        var events: [String] = []
        var results: [SdkFeatures?] = []
        FeaturesStubURLProtocol.onLateAnswer = {
            lock.lock(); events.append("late answer"); lock.unlock()
            lateAnswerSent.fulfill()
        }

        makeClient(timeout: 0.1).fetch(siteId: 1) { result in
            lock.lock()
            events.append("completion")
            results.append(result)
            let n = results.count
            lock.unlock()
            (n == 1 ? first : second).fulfill()
        }

        wait(for: [first, lateAnswerSent], timeout: 5)
        wait(for: [second], timeout: 0.3)

        lock.lock(); defer { lock.unlock() }
        XCTAssertEqual(events, ["completion", "late answer"])
        XCTAssertEqual(results, [nil])
    }
}
