//
//  CompassTracker.swift
//  CompassSDK
//
//  Created by  on 14/01/2021.
//

import Foundation
import UIKit

private let TIK_PATH = "ingest.php"
private let IOS_TECH = 3
private let IOS_PRESSREADER_TECH = 12
private let IOS_ALLOWED_TECHS = [IOS_TECH, IOS_PRESSREADER_TECH]

enum CompassErrors: Error {
    case invalidArgument(String)
}

public enum UserType {
    case custom(Int)
    case unknown, anonymous, logged, paid
}

public enum ConversionScope {
    case user
    case session
    case page
}

public struct ConversionOptions {
    public let initiator: String?
    public let id: String?
    public let value: String?
    public let meta: [String: String]?
    public let scope: ConversionScope?

    public init(initiator: String? = nil, id: String? = nil, value: String? = nil, meta: [String: String]? = nil, scope: ConversionScope? = nil) {
        self.initiator = initiator
        self.id = id
        self.value = value
        self.meta = meta
        self.scope = scope
    }
}

struct Conversion {
    let conversion: String
    let initiator: String?
    let id: String?
    let value: String?
    let meta: [[String]]?
    /// The page it was tracked on, so that a later page sending it does not get the credit.
    var pageId: String? = nil
}

/// A conversion waiting to be sent. It leaves the queue only once a beacon carrying it
/// reaches the server; `sending` keeps a second beacon from picking it up meanwhile.
private struct PendingConversion {
    let key = UUID()
    let conversion: Conversion
    var sending = false
}

/// A page as it was when it was left, kept while conversions tracked on it are pending.
/// Their beacons carry it instead of the current page and continue its tick sequence.
struct ClosedPage {
    let trackInfo: IngestTrackInfo
    let pageVars: [String: String]
    let pageMetrics: [String: Int]
    var nextTick: Int
}

private struct TikRequest {
    let conversion: Conversion?
    let conversionKey: UUID?
    let closedPage: ClosedPage?
    let tick: Int
}

extension UserType: RawRepresentable, Codable {
    public typealias RawValue = Int

    public init?(rawValue: Int) {
        switch rawValue {
            // 0 and 1 are both anonymous; 1 is the legacy value, 0 is what the web sends.
            case 0, 1:
                self = .anonymous
            case 2:
                self = .logged
            case 3:
                self = .paid
            default:
                self = .custom(rawValue)
        }
    }
    
    public var rawValue: Int {
        switch self {
            case .unknown:
              return 0
            case .anonymous:
              return 0
            case .logged:
              return 2
            case .paid:
              return 3
            case .custom(let customValue):
              return customValue
        }
    }
}

public protocol CompassTracking: AnyObject {
    @available(*, deprecated, renamed: "trackNewPage")
    func startPageView(url: URL)
    @available(*, deprecated, renamed: "trackNewPage")
    func startPageView(url: URL, scrollView: UIScrollView?)
    func trackNewPage(url: URL, rs: String?)
    func trackNewPage(url: URL, scrollView: UIScrollView?, rs: String?)
    func trackScreen(_ name: String, rs: String?)
    func trackScreen(name: String, scrollView: UIScrollView?, rs: String?)
    func stopTracking()
    func getRFV(_ completion: @escaping (Rfv?) -> ())
    @available(*, deprecated, renamed: "setSiteUserId")
    func setUserId(_ userId: String?)
    func setSiteUserId(_ userId: String?)
    func setUserType(_ userType: UserType?)
    @available(*, deprecated, renamed: "trackConversion")
    func track(conversion: String)
    func trackConversion(conversion: String)
    func trackConversion(conversion: String, options: ConversionOptions)
    func setPageVar(name: String, value: String)
    func setPageMetric(name: String, value: Int)
    func setSessionVar(name: String, value: String)
    func setUserVar(name: String, value: String)
    func addUserSegment(_ name: String)
    func setUserSegments(_ segments: [String])
    func removeUserSegment(_ name: String)
    func clearUserSegments()
    /// The user segments as a beacon sends them (`useg`): the device-owned segments
    /// unioned with the Server Segments the CDP asserts, server first, deduplicated and
    /// capped at 100. When the union overflows the user var `mrf_tooManySegments` is set
    /// and device-owned segments are the ones dropped. Storage itself is never trimmed.
    /// Reads whatever Server Segments are known right now.
    func getUserSegments() -> [String]
    /// `getUserSegments()` after resolving identity, so the Server Segments are current.
    func getUserSegments(completion: @escaping ([String]) -> Void)
    /// The user vars as a beacon sends them (`uvar`): the device-owned vars followed by
    /// the Server Properties the CDP computed for this user. Device-owned wins on a key
    /// collision. Reads whatever Server Properties are known right now.
    func getUserVars() -> [String: String]
    /// `getUserVars()` after resolving identity, so the Server Properties are current.
    func getUserVars(completion: @escaping ([String: String]) -> Void)
    /// Turns this device into a **new visitor**. Call it on sign-out.
    ///
    /// Synchronously — before this call returns — the site user id is dropped, a new
    /// internal user id, first visit and session are minted, user vars and segments are
    /// emptied and the whole local CDP state (master_id, cached rfv/cohorts, mirrors,
    /// meters, anonymous consent memory) is wiped. `completion` fires on the **main
    /// queue** once the best-effort remote CDP reset settles, bounded to five seconds, so
    /// it is safe to navigate or update UI from it. It never fails and
    /// never re-resolves identity: the next `trackNewPage` does. The current page keeps
    /// its page id, so a sign-out that stays on screen should be followed by a new
    /// `trackNewPage` / `trackScreen`. Concurrent calls share one run.
    func resetUser(completion: (() -> Void)?)
    func setConsent(_ hasConsent: Bool)
    func getUserId() -> String
    func getSessionId() -> String
    func setLandingPage(_ landingPage: String?)
    func setLandingPage(_ landingPage: URL)
    func updateScrollPercentage(_ percentage: Float)
}

public extension CompassTracking {
    func resetUser() { resetUser(completion: nil) }
}

public class CompassTracker: Tracker {
    public static let shared: CompassTracker = CompassTracker(
        featuresClient: SdkFeaturesApiClient(),
        featuresStore: SdkFeaturesStore()
    )

    private let config: TrackingConfig
    private let storage: CompassStorage
    private let tikOperationFactory: TikOperationFactory
    private let getRFV: GetRFVUseCase
    private let lifecyleNotifier: AppLifecycleNotifierUseCase
    /// The CDP facade this tracker drives. `CdpTracker.shared` in production (its host is
    /// `CompassTracker.shared`); tests inject one whose host is the tracker under test.
    /// Optional, not implicitly unwrapped: outside tests it is nil, and every read must go through `cdpFacade`.
    private var cdp: CdpTracker?
    /// The site's settings for the SDK. Both nil in a tracker that is not `shared`: it then asks
    /// for nothing and uses only what `initialize` got.
    private let featuresClient: SdkFeaturesApiClient?
    private let featuresStore: SdkFeaturesStore?
    /// Makes "is an attempt due" and "record the attempt" one step, so two refreshes never run at once.
    private let featuresLock = NSLock()

    private var accountId: Int? {
        get {
            config.accountId
        }
    }
    
    /// Starts the SDK for a site. The CDP is on when the site has it: the SDK asks for the site's
    /// setting in the background, keeps the answer on the device and uses it from then on.
    public static func initialize(accountId: Int, pageTechnology: Int? = nil, endpoint: String? = nil) {
        shared.start(accountId: accountId, pageTechnology: pageTechnology, endpoint: endpoint, enableCdp: false)
    }

    /// `enableCdp` is only the starting value, used until the site's setting is known. After that
    /// the site's setting decides, whatever is passed here.
    @available(*, deprecated, message: "The site's setting now decides if the CDP is on. Use initialize(accountId:pageTechnology:endpoint:); enableCdp is only the starting value until that setting is known.")
    public static func initialize(accountId: Int, pageTechnology: Int? = nil, endpoint: String? = nil, enableCdp: Bool) {
        shared.start(accountId: accountId, pageTechnology: pageTechnology, endpoint: endpoint, enableCdp: enableCdp)
    }

    func start(accountId: Int, pageTechnology: Int?, endpoint: String?, enableCdp: Bool) {
        // The site's last known setting wins over the argument, at any age.
        let stored = featuresStore?.read(accountId)
        // A repeated start for the same account never turns the CDP off in a running session:
        // a stored "off" applies from the next app start.
        let alreadyOn = config.cdpEnabled && config.accountId == accountId
        let cdpInUse = alreadyOn || (stored ?? enableCdp)

        if enableCdp && !cdpInUse {
            print("[Compass] The CDP is off: the setting of the site turned it off, although enableCdp was true.")
        }

        config.override(accountId: accountId, pageTechnology: pageTechnology, endpoint: endpoint)
        config.cdpEnabled = cdpInUse
        setDataFromConfig()

        if cdpInUse {
            cdpFacade.start()
            // `setSiteUserId` does not link while the CDP is disabled, so a login set before `initialize` is linked here.
            cdpFacade.relinkSiteUserId(trackInfo.siteUserId)
        }

        refreshFeaturesIfDue()
    }

    /// Asks for the site's settings when the last attempt is missing or old. The attempt is
    /// recorded before the request, so a failing endpoint is not asked again until it is old.
    /// Never blocks: the answer is handled on a background queue. A failure changes nothing.
    private func refreshFeaturesIfDue() {
        guard let client = featuresClient, let store = featuresStore, let accountId = accountId else { return }

        featuresLock.lock()
        let due = !store.isFresh(accountId)
        if due { store.markAttempt(accountId) }
        featuresLock.unlock()

        guard due else { return }

        client.fetch(siteId: accountId) { [weak self] features in
            guard let features = features else { return }
            store.save(accountId, hasCdp: features.hasCdp)

            // Only a turn-on applies in a running session. A turn-off waits for the next start.
            guard features.hasCdp else { return }
            DispatchQueue.main.async { self?.enableCdpNow(accountId: accountId) }
        }
    }

    /// Turns the CDP on in a running session, as a start with the CDP enabled does.
    /// Runs on the main queue, where `initialize` and the foreground hook normally run.
    private func enableCdpNow(accountId: Int) {
        // The answer is for the account that asked: drop it when the SDK moved to another one.
        guard self.accountId == accountId, !config.cdpEnabled else { return }

        config.cdpEnabled = true
        cdpFacade.start()
        cdpFacade.relinkSiteUserId(trackInfo.siteUserId)
    }

    private func setDataFromConfig() {
        trackInfo.accountId = self.accountId
        trackInfo.pageType = self.pageTechnology
        trackInfo.compassVersion = self.config.version
    }
    
    private var pageTechnology: Int? {
        get  {
            let tech = config.pageTechnology ?? IOS_TECH
            
            guard tech > 100 || IOS_ALLOWED_TECHS.contains(tech) else {
                print(CompassErrors.invalidArgument("page technology value should be greater than 100"))
                
                return IOS_TECH
            }
            
            return tech
        }
    }

    init(
        config: TrackingConfig = TrackingConfig.shared,
        storage: CompassStorage = PListCompassStorage(),
        tikOperationFactory: TikOperationFactory = TickOperationProvider(),
        getRFV: GetRFVUseCase = GetRFV(),
        lifecycleNotifier: AppLifecycleNotifierUseCase = AppLifecycleNotifier(),
        cdpProvider: ((CdpHost) -> CdpTracker)? = nil,
        featuresClient: SdkFeaturesApiClient? = nil,
        featuresStore: SdkFeaturesStore? = nil
    ) {
        self.featuresClient = featuresClient
        self.featuresStore = featuresStore
        self.config = config
        self.storage = storage
        self.tikOperationFactory = tikOperationFactory
        self.getRFV = getRFV
        self.lifecyleNotifier = lifecycleNotifier
        storage.addVisit()

        super.init(queueName: "com.compass.sdk.ingest.operation.queue")

        // Eager, not lazy: `lazy var` initialisation is not thread-safe and both are reached
        // from arbitrary threads on a process-wide singleton.
        userData = UserDataMerger(
            cdpEnabled: { [weak self] in self?.config.cdpEnabled ?? false },
            readOwnedSegments: { [weak self] in self?.storage.userSegments ?? [] },
            readOwnedVars: { [weak self] in self?.storage.userVars ?? [:] },
            listServerSegments: { [weak self] in self?.cdpFacade.listServerSegments() ?? [] },
            getServerSegments: { [weak self] completion in
                guard let self = self else { completion([]); return }
                self.cdpFacade.getServerSegments(completion: completion)
            },
            listServerProperties: { [weak self] in self?.cdpFacade.listServerProperties() ?? [:] },
            getServerProperties: { [weak self] completion in
                guard let self = self else { completion([:]); return }
                self.cdpFacade.getServerProperties(completion: completion)
            },
            trimmer: SegmentTrimmer(
                readOwnedUserVars: { [weak self] in self?.storage.userVars ?? [:] },
                setUserVar: { [weak self] name, value in self?.writeUserVar(name: name, value: value) },
                removeUserVar: { [weak self] name in self?.writeUserVar(name: name, value: nil) }
            )
        )
        userResetter = UserResetter(
            rotateLocalUser: { [weak self] in self?.rotateLocalUser() },
            clearRemoteState: { [weak self] completion in
                guard let self = self, self.config.cdpEnabled else { completion(); return }
                self.cdpFacade.resetRemoteIdentity { _ in completion() }
            }
        )

        trackInfo.firstVisitDate = storage.firstVisit
        trackInfo.currentVisitDate = Date()
        trackInfo.userId = storage.userId
        trackInfo.sessionId = storage.sessionId

        // Resolved last: the production facade's host is `CompassTracker.shared`, which is
        // this very instance while it is being constructed.
        cdp = cdpProvider?(self)
        
        setDataFromConfig()
        configureAppLifecycleListeners()
    }

    /// `CdpTracker.shared` is reached lazily so `CompassTracker.shared` finishes
    /// constructing before the facade captures it as its host.
    private var cdpFacade: CdpTracker {
        if let cdp = cdp { return cdp }
        return CdpTracker.shared
    }

    private var deadline: Double {
        switch tick {
        case 0..<2: return 5
        case 2: return 10
        case 3..<20: return 15
        default: return 20
        }
    }
    
    private var _trackInfo = IngestTrackInfo()
    private let trackInfoQueue = DispatchQueue(label: "com.marfeel.trackinfo", attributes: .concurrent)

    private var trackInfo: IngestTrackInfo {
        get {
            return trackInfoQueue.sync { _trackInfo }
        }
        set {
            trackInfoQueue.async(flags: .barrier) { [weak self] in
                self?._trackInfo = newValue
            }
        }
    }
    
    private var tick = 0

    private var scrollView: UIScrollView?

    private var pendingConversions = [PendingConversion]()

    private var closedPages = [String: ClosedPage]()

    private let conversionsLock = NSLock()
    
    private var pageVars = [String: String]()
    
    private var pageMetrics = [String: Int]()

    /// The merged, trimmed read-side views the beacon sends as `useg` / `uvar`; keeps
    /// `mrf_tooManySegments` in step with the segment union on every read.
    private var userData: UserDataMerger!

    private var userResetter: UserResetter!
}

extension CompassTracker: ScrollPercentProvider {
    func getScrollPercent(_ completion: @escaping (Float?) -> ()) {
        guard let scrollView = scrollView else {
            completion(nil)
            return
        }

        DispatchQueue.main.async {
            let contentHeight = scrollView.contentSize.height
            let viewHeight = scrollView.frame.size.height
            let offset = scrollView.contentOffset.y
            let adjustedOffset = max(0, offset + scrollView.contentInset.top)
            let maxScroll = max(0, contentHeight - viewHeight + scrollView.contentInset.bottom)
            
            guard maxScroll > 0 else {
                completion(100)
                return
            }
            
            let percent = min(1, adjustedOffset / maxScroll)
            DispatchQueue.global(qos: .utility).async {
                completion((Float(percent) * 100).rounded())
            }
        }
    }
}

extension CompassTracker: CompassTracking {
    public func setLandingPage(_ landingPage: String?) {
        storage.setLandingPage(landingPage)
    }
    
    public func setLandingPage(_ landingPage: URL) {
        storage.setLandingPage(landingPage.absoluteString)
    }
    
    @available(*, deprecated, renamed: "setSiteUserId")
    public func setUserId(_ userId: String?) {
        setSiteUserId(userId)
    }

    public func setSiteUserId(_ userId: String?) {
        trackInfo.siteUserId = userId
        if config.cdpEnabled, let userId = userId {
            cdpFacade.onSiteUserId(userId)
        }
    }

    public func getRFV(_ completion: @escaping (Rfv?) -> ()) {
        guard let userId = trackInfo.userId, let accountId = accountId else {
            completion(nil)
            return
        }
        getRFV.fetch(userId: userId, registeredUserId: trackInfo.siteUserId, account: accountId) { rfv, _ in
            completion(rfv)
        }
    }

    public func setUserType(_ userType: UserType?) {
        trackInfo.userType = userType
    }

    @available(*, deprecated, renamed: "trackNewPage")
    public func startPageView(url: URL, scrollView: UIScrollView?) {
        trackNewPage(url: url, scrollView: scrollView)
    }

    @available(*, deprecated, renamed: "trackNewPage")
    public func startPageView(url: URL) {
        trackNewPage(url: url)
    }

    public func trackNewPage(url: URL, scrollView: UIScrollView?, rs: String? = nil) {
        self.scrollView = scrollView
        self.trackNewPage(url: url, rs: rs)
    }

    public func trackNewPage(url: URL, rs: String? = nil) {
        restart(pageName: url.absoluteString, rs: rs)
        doTik()
        if config.cdpEnabled { cdpFacade.onNewPage() }
    }
    
    public func trackScreen(_ name: String, rs: String? = nil) {
        guard let url = screenUrl(name) else {
            return
        }
        
        trackNewPage(url: url, rs: rs)
    }
    
    public func trackScreen(name: String, scrollView: UIScrollView?, rs: String? = nil) {
        guard let url = screenUrl(name) else {
            return
        }
        
        trackNewPage(url: url, scrollView: scrollView, rs: rs)
    }

    public func stopTracking() {
        restart(pageName: nil)
        scrollView = nil
    }

    @available(*, deprecated, renamed: "trackConversion")
    public func track(conversion: String) {
        trackConversion(conversion: conversion)
    }

    public func trackConversion(conversion: String) {
        enqueueConversion(Conversion(conversion: conversion, initiator: nil, id: nil, value: nil, meta: nil))
    }

    public func trackConversion(conversion: String, options: ConversionOptions) {
        let conversionId = getConversionId(options: options)

        let enqueued = enqueueConversion(Conversion(
            conversion: conversion,
            initiator: options.initiator,
            id: conversionId,
            value: options.value,
            meta: convertMetaToArray(options.meta)
        ))

        if !enqueued, let conversionId = conversionId {
            setPageVar(name: "ios-duplicatedConversion", value: "\(conversion):\(conversionId)")
        }
    }

    /// Queues `conversion` on the current page unless one with the same name and id was
    /// already sent or is waiting to be. It is only marked as tracked once it is sent.
    @discardableResult
    private func enqueueConversion(_ conversion: Conversion) -> Bool {
        var conversion = conversion
        conversion.pageId = trackInfo.pageId

        conversionsLock.lock()
        defer { conversionsLock.unlock() }

        if let id = conversion.id {
            let isPending = pendingConversions.contains {
                $0.conversion.conversion == conversion.conversion && $0.conversion.id == id
            }
            guard !isPending, storage.shouldTrackConversion(conversion.conversion, id: id) else {
                return false
            }
        }

        pendingConversions.append(PendingConversion(conversion: conversion))
        return true
    }

    private func convertMetaToArray(_ meta: [String: String]?) -> [[String]]? {
        guard let meta = meta else { return nil }
        return meta.map { [$0.key, $0.value] }
    }

    private func getConversionId(options: ConversionOptions) -> String? {
        if let id = options.id {
            return id
        }

        switch options.scope {
        case .user:
            return storage.userId
        case .session:
            return trackInfo.sessionId
        case .page:
            return trackInfo.pageId
        case nil:
            return nil
        }
    }
    
    public func setPageVar(name: String, value: String) {
        pageVars[name] = value
    }
    
    public func setPageMetric(name: String, value: Int) {
        pageMetrics[name] = value
    }
    
    public func setSessionVar(name: String, value: String) {
        storage.addSessionVar(name: name, value: value)
    }
    
    public func setUserVar(name: String, value: String) {
        writeUserVar(name: name, value: value)
    }

    /// Removes a device-owned user var. Internal: the experiment manager drops
    /// `mrfExperiment_<groupId>` through it when a reader leaves a user-var test group.
    func removeUserVar(name: String) {
        writeUserVar(name: name, value: nil)
    }

    /// The one write path for device-owned user vars: persists, then pushes the owned set
    /// to the CDP profile (debounced). A nil `value` removes the var.
    private func writeUserVar(name: String, value: String?) {
        if let value = value {
            storage.addUserVar(name: name, value: value)
        } else {
            storage.removeUserVar(name: name)
        }
        if config.cdpEnabled {
            cdpFacade.flushUserVars { [weak self] in self?.storage.userVars ?? [:] }
        }
    }
    
    public func addUserSegment(_ name: String) {
        storage.addUserSegment(name)
        if config.cdpEnabled { cdpFacade.addCdpSegment(name) }
    }

    /// Bulk replace is the one shape where intent is ambiguous — an echo of
    /// `getUserSegments()` and a deliberate assertion look the same — so a requested key
    /// that only the server asserts is dropped (with a warning) instead of becoming
    /// device-owned. `addUserSegment` is the unambiguous way to claim ownership.
    public func setUserSegments(_ segments: [String]) {
        let next = config.cdpEnabled
            ? SegmentOwnership.rejectUnownedSegments(requested: segments, owned: storage.userSegments, server: cdpFacade.listServerSegments())
            : segments
        storage.addUserSegments(next)
        if config.cdpEnabled { cdpFacade.setCdpSegments(next) }
    }

    public func getUserSegments() -> [String] { userData.segments() }

    public func getUserSegments(completion: @escaping ([String]) -> Void) { userData.segments(completion: completion) }

    public func getUserVars() -> [String: String] { userData.vars() }

    public func getUserVars(completion: @escaping ([String: String]) -> Void) { userData.vars(completion: completion) }

    public func resetUser(completion: (() -> Void)?) {
        guard let completion = completion else {
            userResetter.reset()
            return
        }
        userResetter.reset { DispatchQueue.main.async(execute: completion) }
    }

    /// The synchronous half of `resetUser()`. Order matters: the CDP wipe reads the live
    /// master_id so it goes first; the storage reset blanks the user (last visit included,
    /// so `lv` never inherits the previous user's) but keeps CMP consent; then the new
    /// user id, first visit and session are minted eagerly and the running page's track
    /// info is re-pointed at them so its remaining beacons carry the new `u`, `fv`, `t`, `s`.
    private func rotateLocalUser() {
        UserRotation(
            clearCdpIdentity: { [self] in cdpFacade.clearIdentity() },
            resetStorage: { [self] in
                storage.resetUser()
                storage.addVisit()
                // Test-group variants are hashed from the user id, so the new visitor is re-assigned.
                ExperimentManager.clearStoredAssignments()
            },
            rebootstrapTrackInfo: { [self] in
                // Read (and mint) the storage values first — file I/O — then mutate only the
                // fields the reset owns in one synchronous barrier, so no beacon can observe a
                // half-rotated visitor and a concurrent `trackNewPage` is not clobbered.
                let userId = storage.userId
                let firstVisit = storage.firstVisit
                let sessionId = storage.sessionId
                trackInfoQueue.sync(flags: .barrier) {
                    _trackInfo.siteUserId = nil
                    _trackInfo.userType = nil
                    _trackInfo.userId = userId
                    _trackInfo.firstVisitDate = firstVisit
                    _trackInfo.currentVisitDate = Date()
                    _trackInfo.sessionId = sessionId
                }
            }
        ).rotate()
    }

    public func removeUserSegment(_ name: String) {
        storage.removeUserSegment(name)
        if config.cdpEnabled { cdpFacade.removeCdpSegment(name) }
    }

    public func clearUserSegments() {
        storage.clearUserSegments()
        if config.cdpEnabled { cdpFacade.clearCdpSegments() }
    }
    
    public func setConsent(_ hasConsent: Bool) {
        storage.setConsent(hasConsent)
        if config.cdpEnabled {
            cdpFacade.onConsentChanged()
            cdpFacade.relinkSiteUserId(trackInfo.siteUserId)
        }
    }
    
    public func getUserId() -> String {
        return storage.userId
    }

    public func getSessionId() -> String {
        return storage.sessionId
    }

    public func updateScrollPercentage(_ percentage: Float) {
        let clamped = min(100, max(0, percentage))
        if clamped > (trackInfo.scrollPercent ?? 0) {
            trackInfo.scrollPercent = clamped
        }
    }
}

internal extension CompassTracker {
    /// With a `closedPage` the beacon describes that page, not the current one.
    func getTrackingData(for conversion: Conversion? = nil, tick: Int? = 0, closedPage: ClosedPage? = nil, _ completion: @escaping (IngestTrackInfo) -> ()) {
        let trackInfoCopy = closedPage?.trackInfo ?? self.trackInfo

        getScrollPercent { [weak self] scrollPercent in
            guard let self = self else {
                completion(trackInfoCopy)
                return
            }

            var finalTrackInfo = trackInfoCopy

            // The scroll view now belongs to the current page.
            if closedPage == nil, let scrollPercent = scrollPercent, scrollPercent > (finalTrackInfo.scrollPercent ?? 0) {
                finalTrackInfo.scrollPercent = scrollPercent
            }

            if let conversion = conversion {
                finalTrackInfo.conversions = [conversion.conversion]
                finalTrackInfo.conversionInitiator = conversion.initiator
                finalTrackInfo.conversionId = conversion.id
                finalTrackInfo.conversionValue = conversion.value
                finalTrackInfo.conversionMeta = conversion.meta
            }

            DispatchQueue.main.async { [weak self] in
                guard let self = self else {
                    completion(finalTrackInfo)
                    return
                }

                // Segments first: trimming may flip `mrf_tooManySegments`, which `uvar` should carry in this same beacon.
                finalTrackInfo.userSegments = userData.segments()
                finalTrackInfo.userVars = userData.vars()
                finalTrackInfo.sessionVars = storage.sessionVars
                finalTrackInfo.pageVars = closedPage?.pageVars ?? pageVars
                finalTrackInfo.pageMetrics = closedPage?.pageMetrics ?? pageMetrics
                finalTrackInfo.hasConsent = storage.hasConsent
                finalTrackInfo.landingPage = storage.landingPage
                finalTrackInfo.tik = tick!

                // CDP beacon fields — only under personalization consent AND a master_id.
                if config.cdpEnabled, storage.hasConsent != false {
                    let cdpData = cdpFacade.getUserProfile()
                    if let masterId = cdpData.masterId {
                        finalTrackInfo.cdpMasterId = masterId
                        finalTrackInfo.cdpRfv = cdpData.rfvSerialized.isEmpty ? nil : cdpData.rfvSerialized
                        finalTrackInfo.cdpCohorts = cdpData.cohortsSerialized
                        finalTrackInfo.cdpFresh = cdpData.identityFresh ? "1" : nil
                    }
                }

                completion(finalTrackInfo)
            }
        }
    }
    
    func getCommonTrackingData(_ completion: @escaping (TrackInfo) -> ()) {
        getTrackingData { (ingestTrackInfo) in
            completion(ingestTrackInfo.core)
        }
    }

    var experiencesPageUrl: String? { trackInfo.pageUrl }
    var experiencesAccountId: String { String(config.accountId ?? 0) }
    var experiencesPageTechnology: Int { IOS_TECH }
    var experiencesSessionId: String { storage.sessionId }
    var experiencesUserId: String { storage.userId }
    var experiencesRegisteredUserId: String? { storage.suid }
    var experiencesUserType: Int { trackInfo.userType?.rawValue ?? 0 }
    var experiencesFirstVisitTimestamp: Int64 { storage.firstVisit.timeStamp }
    var experiencesUserSegments: [String] { storage.userSegments }
    var experiencesUserVars: Vars { storage.userVars }
    var experiencesSessionVars: Vars { storage.sessionVars }
    var experiencesPageVars: Vars { pageVars }
    var experiencesHasConsent: Bool? { storage.hasConsent }
    var experiencesConsentCode: String {
        switch storage.hasConsent {
        case true: return "1"
        case false: return "0"
        default: return "3"
        }
    }
    var experiencesLandingPage: String? { storage.landingPage }
    var experiencesPreviousPageUrl: String? { trackInfo.core.previosPageUrl }
    var experiencesPreviousVisitTimestamp: Int64 { storage.previousVisit?.timeStamp ?? 0 }

}

// MARK: - CdpHost
// CompassTracker is the CDP's host: it stays the single owner of persistence, session,
// consent and account config, exposed to the CDP through this narrow protocol.
extension CompassTracker: CdpHost {
    var cdpEnabled: Bool { config.cdpEnabled }
    var cdpAccountId: Int? { accountId }
    var cdpUserId: String { storage.userId }
    var cdpSessionId: String { storage.sessionId }
    var cdpConsent: Bool? { storage.hasConsent }
    var cdpUserVars: [String: String] { storage.userVars }
    func cdpReadMasterId() -> String? { storage.readCdpMasterId() }
    func cdpWriteMasterId(_ id: String) -> String? { storage.writeCdpMasterId(id) }
    func cdpClearMasterId() { storage.clearCdpMasterId() }
    func cdpReadCachedIdentity(sessionId: String) -> CdpCachedIdentity? { storage.readCdpCachedIdentity(sessionId: sessionId) }
    func cdpWriteCachedIdentity(rfv: CdpRfv?, cohorts: [Int], sessionId: String) { storage.writeCdpCachedIdentity(rfv: rfv, cohorts: cohorts, sessionId: sessionId) }
    func cdpClearCachedIdentity() { storage.clearCdpCachedIdentity() }
    var cdpLegacySegments: [String] { storage.userSegments }
    func cdpWriteLegacySegments(_ segments: [String]) { storage.addUserSegments(segments) }
}

// MARK: - NewsletterHost
extension CompassTracker: NewsletterHost {
    var newsletterAccountId: Int? { accountId }
    // The same gate as the CDP beacon fields: an id stored by an earlier run stays on the device when the CDP is off.
    var newsletterMasterId: String? {
        config.cdpEnabled && storage.hasConsent != false ? storage.readCdpMasterId() : nil
    }
    var newsletterPageUrl: String? { trackInfo.pageUrl }
}

private extension CompassTracker {
    func doTik() {
        guard trackInfo.pageUrl != nil else { return }

        let operation = tikOperationFactory.buildOperation(
            dataBuilder: { [self] (completion) in
                DispatchQueue.global(qos: .utility).async {
                    self.buildTik(completion)
                }
            },
            dispatchDate: Date(timeIntervalSinceNow: deadline),
            path: TIK_PATH,
            contentType: ContentType.FORM
        )

        observeFinish(for: operation) { [weak self] in
            DispatchQueue.main.async {
                self?.doTik()
            }
        }
        operationQueue.addOperation(operation)
    }

    /// Reads the pending conversions when the tik fires, not when it is scheduled, so a page
    /// change cancelling it never drops one: a conversion stays queued until its beacon is sent.
    private func buildTik(_ completion: @escaping DataBuilderCompletion) {
        let requests = claimTikRequests()
        let group = DispatchGroup()
        let payloadsLock = NSLock()
        var payloads = [TikPayload?](repeating: nil, count: requests.count)

        for (index, request) in requests.enumerated() {
            group.enter()
            getTrackingData(for: request.conversion, tick: request.tick, closedPage: request.closedPage) { [weak self] trackInfo in
                let onResult = request.conversionKey.map { key in
                    { (sent: Bool) -> Void in self?.settleConversion(key, sent: sent) }
                }

                payloadsLock.lock()
                payloads[index] = TikPayload(data: trackInfo, onResult: onResult)
                payloadsLock.unlock()
                group.leave()
            }
        }

        group.notify(queue: .global(qos: .utility)) {
            completion(payloads.compactMap { $0 })
        }
    }

    /// One beacon per pending conversion not already being sent, plus the plain ping unless a
    /// conversion of the current page carries it.
    private func claimTikRequests() -> [TikRequest] {
        let currentPageId = trackInfo.pageId

        conversionsLock.lock()
        defer { conversionsLock.unlock() }

        var requests = [TikRequest]()

        for index in pendingConversions.indices where !pendingConversions[index].sending {
            pendingConversions[index].sending = true
            let pending = pendingConversions[index]

            if let pageId = pending.conversion.pageId, pageId != currentPageId, let closedPage = closedPages[pageId] {
                requests.append(TikRequest(conversion: pending.conversion, conversionKey: pending.key, closedPage: closedPage, tick: closedPage.nextTick))
                closedPages[pageId]?.nextTick += 1
            } else {
                requests.append(TikRequest(conversion: pending.conversion, conversionKey: pending.key, closedPage: nil, tick: tick))
                tick += 1
            }
        }

        if !requests.contains(where: { $0.closedPage == nil }) {
            requests.append(TikRequest(conversion: nil, conversionKey: nil, closedPage: nil, tick: tick))
            tick += 1
        }

        return requests
    }

    /// A sent conversion leaves the queue and is marked as tracked; an unsent one is retried
    /// by the next tik.
    private func settleConversion(_ key: UUID, sent: Bool) {
        conversionsLock.lock()
        defer { conversionsLock.unlock() }

        guard let index = pendingConversions.firstIndex(where: { $0.key == key }) else { return }

        guard sent else {
            pendingConversions[index].sending = false
            return
        }

        let conversion = pendingConversions.remove(at: index).conversion
        if let id = conversion.id {
            storage.addTrackedConversion(conversion.conversion, id: id)
        }
        closedPages = closedPages.filter { pageId, _ in
            pendingConversions.contains { $0.conversion.pageId == pageId }
        }
    }

    /// Keeps the page being left while conversions tracked on it are pending.
    private func closeCurrentPage() {
        guard let pageId = trackInfo.pageId else { return }

        conversionsLock.lock()
        defer { conversionsLock.unlock() }

        guard closedPages[pageId] == nil,
              pendingConversions.contains(where: { $0.conversion.pageId == pageId }) else { return }

        var pageTrackInfo = trackInfo
        pageTrackInfo.pageEndDate = Date()
        closedPages[pageId] = ClosedPage(trackInfo: pageTrackInfo, pageVars: pageVars, pageMetrics: pageMetrics, nextTick: tick)
    }

    func restart(pageName: String?, rs: String? = nil) {
        stopObserving()
        operationQueue.operations.forEach{ $0.cancel() }
        closeCurrentPage()
        trackInfo.pageUrl = pageName
        trackInfo.recirculationSource = rs
        pageVars.removeAll()
        pageMetrics.removeAll()
        trackInfo.sessionId = storage.sessionId
        tick = 0
        CompassTrackerMultimedia.shared.reset()
    }
    
    func screenUrl(_ screen: String) -> URL? {
        guard let encodedPath = screen.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed), let accountId = accountId else {
            return nil
        }
        
        return URL(string: "https://marfeelwhois.mrf.io/dynamic/\(accountId)/\(encodedPath)")
    }
}

private extension CompassTracker {

    private func configureAppLifecycleListeners() {
        func onAppInactive() {
            stopObserving()
        }
        
        func onAppActive(){
            doTik()
            if config.cdpEnabled {
                cdpFacade.start()
                cdpFacade.relinkSiteUserId(trackInfo.siteUserId)
            }
            refreshFeaturesIfDue()
        }

        self.lifecyleNotifier.listen(onForeground: onAppActive, onBackground: onAppInactive)
    }
}
