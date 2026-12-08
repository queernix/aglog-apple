import Testing
import Foundation
@testable import Aglog

/// M2.12 (plan Step 2f): the revision-tracking state machine — value-type
/// tests for change detection, pinned-mode/Off gating, interval coercion,
/// and the poll-loop cadence resolution.
@MainActor
@Suite("M2.12 revision tracking (FR-17 extension)")
struct RevisionTrackingTests {
    // MARK: - UpdateInterval (the persisted cadence)

    @Test func updateIntervalRawValuesRoundTrip() {
        #expect(UpdateInterval(rawValue: "auto") == .auto)
        #expect(UpdateInterval(rawValue: "5") == .every5Seconds)
        #expect(UpdateInterval(rawValue: "30") == .every30Seconds)
        #expect(UpdateInterval(rawValue: "off") == .off)
        #expect(UpdateInterval.allCases.count == 4)
    }

    @Test func updateIntervalCoercionFallsBackToAuto() {
        // Unknown/corrupt/absent persisted tokens coerce to the default —
        // the DistributionMethod discipline (forward-compat).
        #expect(UpdateInterval.coerce(nil) == .auto)
        #expect(UpdateInterval.coerce("") == .auto)
        #expect(UpdateInterval.coerce("every-5") == .auto)
        #expect(UpdateInterval.coerce("15") == .auto, "un-offered cadences never load")
        #expect(UpdateInterval.coerce("auto") == .auto)
        #expect(UpdateInterval.coerce("off") == .off)
    }

    @Test func updateIntervalFixedCadenceAndComparisonGating() {
        // Auto/Off ride the healthy-cadence loop (nil fixed interval);
        // the fixed cadences are backoff-free; only Off pauses comparison.
        #expect(UpdateInterval.auto.fixedInterval == nil)
        #expect(UpdateInterval.off.fixedInterval == nil)
        #expect(UpdateInterval.every5Seconds.fixedInterval == 5)
        #expect(UpdateInterval.every30Seconds.fixedInterval == 30)
        #expect(UpdateInterval.auto.comparesRevisions)
        #expect(UpdateInterval.every5Seconds.comparesRevisions)
        #expect(UpdateInterval.every30Seconds.comparesRevisions)
        #expect(!UpdateInterval.off.comparesRevisions)
        // Menu/Settings titles are distinct and human.
        let titles = UpdateInterval.allCases.map(\.title)
        #expect(Set(titles).count == 4)
        #expect(titles.allSatisfy { !$0.isEmpty })
    }

    @Test func updateIntervalPersistsAndLoadsThroughDefaults() {
        // The ONE model path: AppConfig.updateInterval — persisted via the
        // injected defaults suite, coerced on load.
        let suiteName = "aglog-tests-update-interval-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let fresh = AppConfig(defaults: defaults)
        #expect(fresh.updateInterval == .auto, "first launch defaults to Auto")

        let chosen = AppConfig(defaults: defaults)
        chosen.updateInterval = .every30Seconds
        let reloaded = AppConfig(defaults: defaults)
        #expect(reloaded.updateInterval == .every30Seconds, "the choice survives a relaunch")

        // A corrupt stored token loads as Auto, never crashes.
        defaults.set("nonsense", forKey: "updates.interval")
        #expect(AppConfig(defaults: defaults).updateInterval == .auto)
    }

    // MARK: - RevisionTracker (change detection + gating semantics)

    @Test func firstObservationIsABaselineNotAChange() {
        var tracker = RevisionTracker()
        #expect(tracker.observe("aaa", comparisonEnabled: true) == .baseline("aaa"))
        #expect(tracker.lastSeen == "aaa")
    }

    @Test func differentRevisionIsAChangeSameRevisionIsNot() {
        var tracker = RevisionTracker()
        _ = tracker.observe("aaa", comparisonEnabled: true)
        #expect(tracker.observe("bbb", comparisonEnabled: true) == .changed(from: "aaa", to: "bbb"))
        #expect(tracker.lastSeen == "bbb")
        #expect(tracker.observe("bbb", comparisonEnabled: true) == .none)
        #expect(tracker.observe("ccc", comparisonEnabled: true) == .changed(from: "bbb", to: "ccc"))
    }

    @Test func emptyRevisionIsNoSignalAndNeverResetsTheBaseline() {
        // Spec §3.2: empty = unreadable log / no commits — never an event,
        // and the baseline stands so the next real revision still compares.
        var tracker = RevisionTracker()
        _ = tracker.observe("aaa", comparisonEnabled: true)
        #expect(tracker.observe("", comparisonEnabled: true) == .none)
        #expect(tracker.lastSeen == "aaa")
        #expect(tracker.observe("bbb", comparisonEnabled: true) == .changed(from: "aaa", to: "bbb"))
    }

    @Test func pausedObservationTracksSilentlyWithoutEvents() {
        var tracker = RevisionTracker()
        _ = tracker.observe("aaa", comparisonEnabled: true)
        // Pinned (or Off): revisions keep landing, no events fire, but the
        // tracker still tracks — unpinning must not later fire a stale
        // "changed" for revisions that landed while paused (the explicit
        // Return-to-Latest refresh already reloaded at head).
        #expect(tracker.observe("bbb", comparisonEnabled: false) == .none)
        #expect(tracker.observe("ccc", comparisonEnabled: false) == .none)
        #expect(tracker.lastSeen == "ccc")
        // Unpause: the CURRENT head is not a change.
        #expect(tracker.observe("ccc", comparisonEnabled: true) == .none)
        // The next real change after unpausing still fires.
        #expect(tracker.observe("ddd", comparisonEnabled: true) == .changed(from: "ccc", to: "ddd"))
    }

    @Test func unpinningWithAnUnchangedHeadFiresNoEvent() {
        // A launch straight INTO pinned mode: the revision observed while
        // paused is tracked, so after unpinning the CURRENT head is not a
        // baseline-or-change event (the explicit pin-exit refresh already
        // reloaded at head) — the next real change still fires.
        var tracker = RevisionTracker()
        #expect(tracker.observe("aaa", comparisonEnabled: false) == .none)
        #expect(tracker.lastSeen == "aaa", "paused observation tracks silently")
        #expect(tracker.observe("aaa", comparisonEnabled: true) == .none)
        #expect(tracker.observe("bbb", comparisonEnabled: true) == .changed(from: "aaa", to: "bbb"))
    }

    // MARK: - AppModel (the poll-loop driver)

    /// A meta-only stub whose revision the test controls.
    @MainActor
    final class MetaStubService: AglogServicing {
        var revision = ""
        func meta() async throws -> Meta {
            Meta(product: "aglog", version: "0.1.0", api: 1, database: "admin/agentlog", up: true, revision: revision)
        }
        func revisions(limit: Int?) async throws -> [RevisionInfo] { [] }
        func graph(days: Int?, project: String?, ref: String?) async throws -> GraphPayload {
            GraphPayload(nodes: [], links: [])
        }
        func document(id: String, ref: String?) async throws -> AglogDocument {
            try JSONDecoder().decode(AglogDocument.self, from: try await rawDocument(id: id, ref: ref))
        }
        func rawDocument(id: String, ref: String?) async throws -> Data {
            Data("{\"@id\": \"\(id)\", \"@type\": \"Concept\", \"label\": \"stub\"}".utf8)
        }
        func projects(ref: String?) async throws -> [ProjectSummary] { [] }
        func timeline(project: String, days: Int?, ref: String?) async throws -> Timeline {
            try Fixtures.decode(Timeline.self, from: "timeline.json")
        }
        func workstream(project: String, days: Int?, ref: String?) async throws -> Data { Data() }
        func review(days: Int?, ref: String?) async throws -> ReviewReport {
            try Fixtures.decode(ReviewReport.self, from: "review.json")
        }
        func fetchKnowledge(project: String?, concept: String?, actor: String?, days: Int?, q: String?, ref: String?) async throws -> [KnowledgeEntry] {
            try Fixtures.decode([KnowledgeEntry].self, from: "knowledge.json")
        }

        func cluster(k: Int?) async throws -> ClusterResponse {
            try Fixtures.decode(ClusterResponse.self, from: "cluster.json")
        }
        func link(_ request: LinkRequest) async throws -> LinkResponse {
            try JSONDecoder().decode(LinkResponse.self, from: Data("{\"result\": \"linked\"}".utf8))
        }
    }

    private func makeModel(service: MetaStubService) -> AppModel {
        AppModel(config: AppConfig(defaults: isolatedDefaults()), clientFactory: { _ in service })
    }

    /// A throwaway defaults suite per test — the update-interval setting is
    /// PERSISTED state; writing it through `.standard` would leak between
    /// tests (and runs).
    private func isolatedDefaults() -> UserDefaults {
        let suiteName = "aglog-tests-revision-tracking-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        return defaults
    }

    @Test func probeBaselineDoesNotBumpAndChangeBumpsRevisionEpoch() async {
        let service = MetaStubService()
        let model = makeModel(service: service)
        service.revision = "rev-a"
        await model.probeOnce()
        #expect(model.revisionEpoch == 0, "the first observation is a baseline, not a change")
        #expect(model.state == .connected)

        service.revision = "rev-b"
        await model.probeOnce()
        #expect(model.revisionEpoch == 1, "a head change bumps the epoch the view layer observes")
        #expect(model.latestRevision == "rev-b")
        #expect(model.state == .connected)

        service.revision = "rev-b"
        await model.probeOnce()
        #expect(model.revisionEpoch == 1, "same revision is not a change")
    }

    @Test func pinnedModePausesRevisionComparison() async {
        let service = MetaStubService()
        let model = makeModel(service: service)
        service.revision = "rev-a"
        await model.probeOnce()
        #expect(model.revisionEpoch == 0)

        model.isRevisionComparisonPaused = { true } // HistoryModel.isPinned wiring
        service.revision = "rev-b"
        await model.probeOnce()
        #expect(model.revisionEpoch == 0, "pinned mode pauses comparison")
        #expect(model.state == .connected, "health polling itself is unaffected")

        // Unpin: the current head is not a stale change (the explicit pin-exit
        // refresh owns the reload); a NEW revision after that still fires.
        model.isRevisionComparisonPaused = { false }
        await model.probeOnce()
        #expect(model.revisionEpoch == 0, "no spurious change on unpin")
        service.revision = "rev-c"
        await model.probeOnce()
        #expect(model.revisionEpoch == 1)
    }

    @Test func offIntervalPausesComparisonWhileHealthPollingContinues() async {
        let service = MetaStubService()
        let config = AppConfig(defaults: isolatedDefaults())
        config.updateInterval = .off
        let model = AppModel(config: config, clientFactory: { _ in service })
        service.revision = "rev-a"
        await model.probeOnce()
        #expect(model.revisionEpoch == 0)
        service.revision = "rev-b"
        await model.probeOnce()
        #expect(model.revisionEpoch == 0, "Off pauses revision comparison only")
        #expect(model.state == .connected, "connection state tracking is orthogonal")
        #expect(model.meta != nil, "the health poll keeps updating meta")
    }

    // MARK: - Poll cadence resolution (the pure loop arithmetic)

    @Test func autoAndOffKeepTheHealthyCadenceLoop() {
        // Connected → the 5 s healthy interval; down → doubling backoff to
        // the 30 s cap. Off's HEALTH polling is the same loop (only the
        // comparison pauses).
        for setting in [UpdateInterval.auto, .off] {
            #expect(AppModel.nextPollInterval(setting: setting, connected: true, previous: 30) == 5)
            #expect(AppModel.nextPollInterval(setting: setting, connected: false, previous: 5) == 10)
            #expect(AppModel.nextPollInterval(setting: setting, connected: false, previous: 20) == 30)
            #expect(AppModel.nextPollInterval(setting: setting, connected: false, previous: 30) == 30,
                    "the backoff caps at 30 s")
        }
    }

    @Test func fixedCadencesIgnoreBackoff() {
        #expect(AppModel.nextPollInterval(setting: .every5Seconds, connected: true, previous: 30) == 5)
        #expect(AppModel.nextPollInterval(setting: .every5Seconds, connected: false, previous: 30) == 5)
        #expect(AppModel.nextPollInterval(setting: .every30Seconds, connected: true, previous: 5) == 30)
        #expect(AppModel.nextPollInterval(setting: .every30Seconds, connected: false, previous: 5) == 30)
    }

    // MARK: - Banner copy (the BannerCopy discipline: headless-pinned text)

    @Test func revisionDisplayHelpers() {
        let fixture = try! Fixtures.decode([RevisionInfo].self, from: "revisions.json")
        let newest = fixture[0]
        #expect(newest.shortID == "q7x2v9m4")
        #expect(newest.displayTimestamp == "2026-11-30 12:00:00")
        // The live server stamps nanoseconds — no eyeball needs them.
        let nano = RevisionInfo(
            id: "l8nii1gr4iwp1sq89cehunou2h9a63l",
            timestamp: "2026-12-03T17:52:02.436917066Z",
            author: "hermes",
            message: "m"
        )
        #expect(nano.displayTimestamp == "2026-12-03 17:52:02")
        #expect(nano.shortID == "l8nii1gr")
    }

    @Test func pinnedBannerCarriesShortIDAndTimestampVerbatim() {
        let fixture = try! Fixtures.decode([RevisionInfo].self, from: "revisions.json")
        let text = HistoryBanner.pinnedText(for: fixture[0])
        #expect(text == "Viewing history — q7x2v9m4 (2026-11-30 12:00:00 UTC)")
        // The banner's Copy payload is the same full string (the
        // StateBanner discipline — never a truncated rendering).
        let banner = StateBanner(icon: "clock.arrow.circlepath", text: text, actionTitle: "Return to Latest") {}
        #expect(banner.copyPayload == text)
    }

    @Test func updatedNoticeCarriesTheShortID() {
        let text = HistoryBanner.updatedNoticeText(forRevision: "l8nii1gr4iwp1sq89cehunou2h9a63l")
        #expect(text == "Updated — latest revision l8nii1gr")
        let banner = StateBanner(icon: "arrow.triangle.2.circlepath", text: text, actionTitle: "Dismiss") {}
        #expect(banner.copyPayload == text)
    }
}
