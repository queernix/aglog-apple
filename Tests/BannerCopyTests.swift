import Testing
import Foundation
@testable import Aglog

/// 2026-12-02 user report: "it would also be great if that error banner was
/// copyable." The live incident: the FR-17 banner surfaced the serve daemon's
/// upstream error text (a dial-6363 message) and the user could not copy it
/// into a bug report. The copy affordance is view-level (`.textSelection` +
/// a Copy context-menu action — the standard macOS pattern), but its PAYLOAD
/// is headless-assertable: whatever the banner renders, the pasteboard
/// payload must be the FULL verbatim message — never the two-line truncated
/// rendering, never a rewritten summary. The upstream serve-daemon text
/// must survive the trip end to end.
@MainActor
@Suite("Copyable error banners (2026-12-02 user report)")
struct BannerCopyTests {
    /// The live incident's message shape: a long single-line upstream error
    /// that renders with `lineLimit(2)` truncation — the payload must still
    /// be the WHOLE string.
    private static let upstreamDialError =
        "Get \"http://127.0.0.1:8787/api/v1/graph\": dial tcp 127.0.0.1:6363: connect: connection refused (server unreachable; the serve daemon's outbound TerminusDB link is down)"

    @Test func stateBannerCopyPayloadIsTheFullVerbatimText() {
        let banner = StateBanner(
            icon: "wifi.slash",
            text: Self.upstreamDialError,
            actionTitle: "Reconnect"
        ) {}
        #expect(banner.copyPayload == Self.upstreamDialError,
                "the copy payload must be the full message, not the truncated rendering")
        #expect(banner.copyPayload.contains("dial tcp 127.0.0.1:6363"),
                "the upstream error text must survive into the payload")
    }

    @Test func exportFailureBannerPayloadCarriesTheUpstreamMessage() {
        // ContentView's export-failure banner prefixes its text — the payload
        // is the full displayed line INCLUDING the upstream message.
        let message = "Get \"http://127.0.0.1:8787/api/v1/workstream\": dial tcp 127.0.0.1:6363: connect: connection refused"
        let banner = StateBanner(
            icon: "exclamationmark.triangle",
            text: "Workstream export failed — \(message)",
            actionTitle: "Retry"
        ) {}
        #expect(banner.copyPayload == "Workstream export failed — \(message)")
    }

    @Test func libraryErrorStatePayloadIsTheFullMessage() {
        // The one-surface error state (full-screen failure) renders the same
        // verbatim message; its copy affordance must carry it whole too.
        let state = LibraryErrorState(title: "Couldn't load timeline", message: Self.upstreamDialError) {}
        #expect(state.copyPayload == Self.upstreamDialError)
    }

    /// The FR-17 wiring itself: the disconnect banner's text SOURCE is
    /// `AppModel.lastError` (the verbatim upstream text the probe recorded) —
    /// the banner constructed with the GraphView expression copies it intact.
    @Test func disconnectBannerPayloadEqualsAppModelLastError() async {
        struct DownService: AglogServicing {
            func meta() async throws -> Meta { throw URLError(.cannotConnectToHost) }
            func revisions(limit: Int?) async throws -> [RevisionInfo] { [] }
            func graph(days: Int?, project: String?, ref: String?) async throws -> GraphPayload { throw URLError(.cannotConnectToHost) }
            func document(id: String, ref: String?) async throws -> AglogDocument { throw URLError(.cannotConnectToHost) }
            func rawDocument(id: String, ref: String?) async throws -> Data { throw URLError(.cannotConnectToHost) }
            func projects(ref: String?) async throws -> [ProjectSummary] { throw URLError(.cannotConnectToHost) }
            func timeline(project: String, days: Int?, ref: String?) async throws -> Timeline { throw URLError(.cannotConnectToHost) }
            func workstream(project: String, days: Int?, ref: String?) async throws -> Data { throw URLError(.cannotConnectToHost) }
            func review(days: Int?, ref: String?) async throws -> ReviewReport { throw URLError(.cannotConnectToHost) }
            func fetchKnowledge(project: String?, concept: String?, actor: String?, days: Int?, q: String?, ref: String?) async throws -> [KnowledgeEntry] {
                throw URLError(.cannotConnectToHost)
            }

            func cluster(k: Int?) async throws -> ClusterResponse { throw URLError(.cannotConnectToHost) }
            func link(_ request: LinkRequest) async throws -> LinkResponse { throw URLError(.cannotConnectToHost) }
        }
        let model = await AppModel(config: AppConfig(), clientFactory: { _ in DownService() })
        await model.probeOnce()
        let lastError = await model.lastError
        #expect(lastError != nil, "a failing probe must record an error")
        // The exact expression GraphView/TimelineView/KnowledgeView use for
        // the FR-17 banner's text.
        let banner = StateBanner(
            icon: "wifi.slash",
            text: lastError ?? "Disconnected from server",
            actionTitle: "Reconnect"
        ) {}
        #expect(banner.copyPayload == lastError,
                "the disconnect banner's copy payload must equal the full recorded error text")
    }
}
