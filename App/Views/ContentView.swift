import SwiftUI

/// Sidebar destinations (FR-1), M2.11 IA: the sidebar is PURE VIEW
/// NAVIGATION — Library (Graph, Timeline, Knowledge) / Curation (Review).
/// Dataset (project) selection is the toolbar's leading Dataset dropdown +
/// the File-menu Dataset submenu, NOT a sidebar section. Graph, Timeline,
/// and Knowledge are live; Review renders its honest "in development"
/// state until M4 (spec §6.3).
enum Destination: String, Hashable, CaseIterable, Identifiable {
    case graph
    case timeline
    case knowledge
    case review

    var id: String { rawValue }

    var title: String {
        switch self {
        case .graph: "Graph"
        case .timeline: "Timeline"
        case .knowledge: "Knowledge"
        case .review: "Review"
        }
    }

    var systemImage: String {
        switch self {
        case .graph: "circle.hexagongrid"
        case .timeline: "calendar.day.timeline.left"
        case .knowledge: "book"
        case .review: "checklist"
        }
    }
}

/// NavigationSplitView shell (spec §6.2): sidebar → destination content →
/// trailing `.inspector` (FR-2). Selection state is shared: picking a graph node
/// presents the inspector; the inspector's drill-down keeps its own stack.
///
/// M2.5a→M2.7 toolbar history (USER-DIRECTED 2026-12-02 course correction):
/// the M2.5a retest removed the window toolbar because its items overlapped
/// the inspector — the wrong call. The standard window toolbar is BACK: the
/// graph controls (and the inspector toggle, which used to be an in-content
/// trailing overlay that stacked over Recenter) are toolbar items declared
/// INSIDE `GraphView` — the inspected detail content. There are no
/// window-level toolbar items outside the narrowed region, and no
/// `.searchable` field (its window-width managed field was the original
/// overlap bug; FR-7's search is a plain toolbar TextField driving the same
/// model text). No custom backgrounds behind the toolbar/inspector (§6.1).
///
/// M2.9→M2.10 INSPECTOR ATTACHMENT + THE TOOLBAR SECTION RULE: the M2.8
/// build attached `.inspector` inside the split view's DETAIL builder and
/// the live trace proved that on this macOS it presents as an OVERLAY (the
/// panel slides at constant width, zero content reflow). M2.9 moved to the
/// OTHER WWDC23-10161 sanctioned construction — the inspector "entirely
/// outside the navigation structure", attached at the split view's ROOT —
/// and the user's trace verified the CONTENT narrows around the column…
/// but the WINDOW TOOLBAR BAND did not: with no toolbar content declared
/// inside the inspector's builder, the inspector claims no toolbar
/// SECTION, so the split view's toolbar spans to the window edge and the
/// full-height panel covers the trailing items (the 5th report).
/// M2.10 completes the construction the way WWDC23-10161 documents: one
/// real item declared WITHIN the inspector's view builder claims the
/// inspector's toolbar section, the main content's toolbar ends at the
/// panel's leading edge, and the detail's items slide left by the panel
/// width on toggle. The column width stays pinned to 270 so the
/// acceptance grep reads a deterministic ~270 delta.
///
/// 2026-12-03→2026-12-08 THE POP-OUT'S HOME + THE SECTION CLAIM: the
/// pop-out escalation belongs to the inspector, not the window toolbar —
/// it lived in the docked panel's own chrome (2026-12-03 directive), moved
/// to the inspector's real toolbar item when the no-claim overlap
/// materialized on the user's 26.7.3 build (2026-12-07), and is BACK in
/// the panel's chrome as of the 2026-12-08 rework. The 2026-12-08 VM
/// diagnostic convicted the toolbar-item construction three ways: the
/// closed toggle's right edge sat 53pt from the window corner (the hidden
/// pop-out's reserved section slot — the value-driven `.hidden()` kept
/// the ~53pt capsule footprint claimed while invisible); the pop-out's
/// frame events fired 6ms after the toggle press at its FINAL slot while
/// the panel started moving ~250ms later (it materialized at the
/// destination before the sidebar arrived — the user's "the pop out
/// button appears before the sidebar slides in"); and the toggle was a
/// `.primaryAction` item, window-trailing OUTSIDE the detail section's
/// narrowing, so its closed-state position depended on the section's
/// animated width (the intermittent "substantial gap" report). The rework
/// is three coordinated moves: (1) the pop-out is re-declared INSIDE the
/// panel's own content — a top-trailing header row above InspectorView —
/// so it rides the panel's slide and needs no hide logic; (2) the section
/// claim is ONE minimal permanent hidden item (`Color.clear` 1×1,
/// `.hidden()` unconditional — the 67324cd mechanism), which keeps the
/// detail section narrowing with the panel while the closed-state
/// reservation drops from ~53pt to ~0; (3) the toggle is a PLAIN
/// `ToolbarItem` after the search + second fixed spacer in GraphView, so
/// automatic placement keeps it inside the detail section — riding
/// the detail layout rather than the window-trailing slot, and flush
/// right (standard inset only) when closed. The full honest history — the
/// no-claim verdict, the glassprobe mechanism, the real-item era, and the
/// 2026-12-08 diagnostics — lives at the `.inspector` below.
struct ContentView: View {
    @Environment(AppModel.self) private var appModel
    /// The graph scene's model, created by `AglogApp` (M2.7) so the menu bar
    /// (`.commands`) drives the SAME model paths as the toolbar/canvas —
    /// pan/zoom, selection, and inspector presentation live in it.
    @Environment(GraphModel.self) private var graphModel
    /// The inspector model is created by `AglogApp` (M2.6) so the docked
    /// column AND the Tier-3 panel window share ONE instance — two
    /// presentations of the same selection and drill-down stack.
    @Environment(InspectorModel.self) private var inspectorModel
    /// The M3 library model (projects + timeline + knowledge + export), also
    /// created by `AglogApp` — the sidebar, both Library views, the timeline
    /// toolbar button, and the File-menu ⌘E command all drive the same paths.
    @Environment(LibraryModel.self) private var libraryModel
    /// M2.12 history (plan Step 2f): the revision list + pinned-mode state.
    /// `HistoryModel.pinnedRef` is the single revision pin every
    /// document-backed read consults (wired into the fetch models by
    /// `AglogApp`); ContentView observes it to refetch in place.
    @Environment(HistoryModel.self) private var historyModel
    /// Tier 3 (M2.6): opens/focuses the pop-out inspector panel; wired into
    /// `graphModel.openInspectorPanel` so the View menu and context menus
    /// (which cannot reach this environment) drive the same path.
    @Environment(\.openWindow) private var openWindow

    @State private var destination: Destination? = .graph
    /// Guard for the transient export-confirmation timer (a newer success
    /// must never be dismissed by an older timer).
    @State private var exportConfirmationEpoch = 0
    /// M2.12: the transient live-update notice ("Updated — latest revision
    /// …") shown after a poll-detected revision change refreshed the active
    /// view. The epoch guards its 4 s auto-dismiss the same way the export
    /// confirmation's does (a newer refresh must never be dismissed by an
    /// older timer; pinning dismisses outright).
    @State private var updatedNotice: String?
    @State private var updatedNoticeEpoch = 0

    /// The inspector toggle's transaction spring, tuned to the panel's
    /// NATIVE slide (see the `.animation` comment for the derivation):
    /// `.smooth`'s predefined duration is 0.5s (SDK interface:
    /// `spring(duration: 0.5, bounce: 0)`), but the platform's own
    /// inspector transition measures ~220ms on the user's ms trace —
    /// the same spring family, duration-matched to the surface it must
    /// stay in lockstep with. A single named constant: the measured
    /// number is evidence, not a magic value, and the next trace re-
    /// tunes exactly here.
    private static let inspectorToggleAnimation =
        Animation.smooth(duration: 0.22)

    var body: some View {
        // M3 (FR-10): the export result is an APP-LEVEL action result (the
        // File menu's ⌘E works from any destination), so its surface lives
        // here — in a VSTACK, not an overlay: the banner PUSHES the split
        // view down instead of z-fighting any view-local banner (the
        // one-surface-per-purpose rule holds by construction, not by luck).
        //
        // M2.10 WINDOW MINIMUM WIDTH (user-directed 2026-12-02): the root's
        // min frame + `.windowResizability(.contentMinSize)` (AglogApp) is
        // the documented pair that makes the window's minimum size match
        // the content's minimum — `GraphToolbarMetrics.minimumWindowWidth`
        // is DERIVED (sidebar budget + the toolbar's intrinsic content at
        // the smallest useful layout + margin; unit-tested), never a magic
        // number. Below what this window can offer, the search field
        // degrades to a button instead of being dropped (GraphView).
        VStack(spacing: 0) {
            historyBanner
            updatedNoticeBanner
            exportBanner
            splitView
        }
        .frame(minWidth: GraphToolbarMetrics.minimumWindowWidth)
        .task {
            await appModel.run()
        }
        .task {
            // FR-1: the dynamic projects list loads on (re)connect — the
            // full library recovery sequence (see resyncLibrarySurfaces()).
            if appModel.state == .connected {
                await resyncLibrarySurfaces()
            }
        }
        .onChange(of: appModel.state) { _, state in
            if state == .connected {
                // (Re)connect: the FULL library resync, not the projects
                // list alone — projects-only left the timeline and the
                // All-Projects corpus frozen at their pre-outage payloads
                // (the 2026-12-09 daemon-outage report; see
                // resyncLibrarySurfaces()).
                Task { await resyncLibrarySurfaces() }
            }
        }
        .onChange(of: destination) { old, new in
            // M3.1 LOCALIZATION INSTRUMENT (the dead-sidebar-rows report):
            // one line per ACTUAL binding change, naming the source the
            // mutation came through implicitly (sidebar row buttons and the
            // Knowledge view's cross-links both land here — the trace's
            // sibling-path role). A row click that produces NO line means
            // the click never reached the binding; a line with no content
            // switch would mean the detail `switch` failed to render.
            AglogTrace.event(
                "destination_change",
                "old=\(old?.rawValue ?? "nil")",
                "new=\(new?.rawValue ?? "nil")"
            )
        }
        .onChange(of: libraryModel.selectedProjectID) { _, projectID in
            // FR-1: selecting a project re-queries the GRAPH (the timeline
            // refetch lives in LibraryModel.selectProject itself).
            Task { await graphModel.setProject(projectID) }
        }
        .onChange(of: libraryModel.exportPhase) { _, phase in
            guard case .succeeded = phase else { return }
            exportConfirmationEpoch += 1
            let epoch = exportConfirmationEpoch
            Task {
                try? await Task.sleep(for: .seconds(4))
                guard epoch == exportConfirmationEpoch else { return }
                libraryModel.dismissExportConfirmation()
            }
        }
        // M2.12 FR-17 REVISION POLLING (plan Step 2f): the /meta loop
        // detected a head-revision change — re-fetch the ACTIVE view's
        // payload IN PLACE (zoom/pan/grouping/search/filters preserved, no
        // auto-fit) plus the projects list (a commit may add/rename a
        // project), and show the subtle transient notice — ONLY when the
        // refresh actually landed; a failed refresh surfaces through its
        // own established error state, and an "Updated" notice over a
        // failure banner would lie. Never fires while pinned (comparison
        // paused) or with the interval Off.
        // 2026-12-09 daemon-outage report: the refresh ALSO re-reads the
        // stale-able surfaces the ACTIVE view is not showing — the shared
        // timeline whenever a project is selected, the All-Projects corpus
        // when that scope is active — so a head change landing while
        // another destination is visible still leaves fresh data at every
        // surface (the timeline's on-arrival fetch skips when a payload
        // exists; a stale payload otherwise survives until a manual retry).
        // 2026-12-10 follow-up (the duplicate-fetch coalescing): each sweep
        // is GUARDED by the active pass's result — a surface refreshActiveView
        // already reloaded is not fetched twice (the refreshedCorpus flag
        // replaces the old `destination != .knowledge` guard, same intent,
        // uniform across destinations).
        .onChange(of: appModel.revisionEpoch) { _, _ in
            guard let revision = appModel.latestRevision else { return }
            Task { @MainActor in
                let result = await refreshActiveView(source: "live-refresh")
                await libraryModel.loadProjects(preservingPhase: true)
                if libraryModel.hasSelectedProject, !result.refreshedTimeline {
                    await libraryModel.loadTimeline(preservingPhase: true)
                }
                if libraryModel.knowledgeScope == .allProjects, !result.refreshedCorpus {
                    await libraryModel.loadAllKnowledge(preservingPhase: true)
                }
                if result.landed {
                    showUpdatedNotice(for: revision)
                }
            }
        }
        // M2.12 HISTORY PIN (plan Step 2f): pinning, re-pinning, or
        // returning to latest switches the revision EVERY document-backed
        // read carries (the fetch models read HistoryModel.pinnedRef at
        // fetch time), so every surface re-reads at the new ref — the
        // active view, the projects dropdown, the shared timeline, and
        // the inspector's drill-down stack (shape preserved, content
        // re-resolved; entries absent at the commit drop out).
        .onChange(of: historyModel.pinnedRef) { _, _ in
            dismissUpdatedNotice()
            Task {
                let result = await refreshActiveView(source: "history")
                await libraryModel.loadProjects(preservingPhase: true)
                if libraryModel.hasSelectedProject, !result.refreshedTimeline {
                    await libraryModel.loadTimeline(preservingPhase: true)
                }
                // FR-11: a pin change re-reads the All-Projects corpus too
                // (even when another destination is active), so returning to
                // Knowledge never shows the previous revision's set.
                if libraryModel.knowledgeScope == .allProjects, !result.refreshedCorpus {
                    await libraryModel.loadAllKnowledge(preservingPhase: true)
                }
                await inspectorModel.refreshStack()
            }
        }
    }

    /// The active-view refresh result (2026-12-10 follow-up): `landed`
    /// keeps the existing notice-gating meaning (the active view's
    /// refresh did not fail); the flags name the library surfaces this
    /// pass already reloaded, so the handlers' stale-surface sweeps skip
    /// them (no duplicate sequential fetch of the surface the user is
    /// looking at). The flags are DELIBERATELY true even when the
    /// refresh FAILED — the sweep must not re-attempt a just-failed
    /// fetch; the failure surfaces through the surface's own banner.
    private struct ActiveRefresh: Sendable {
        let landed: Bool
        let refreshedTimeline: Bool
        let refreshedCorpus: Bool
    }

    /// M2.12: the ACTIVE view's in-place refresh — the one path both the
    /// live-update revision change and the history pin/unpin drive. The
    /// graph keeps its picture on screen (no loading skeleton); the other
    /// destinations refresh through their own models the same way. Review
    /// is the M4 placeholder (nothing to refresh). Returns which surfaces
    /// this pass refreshed (`ActiveRefresh`): `landed` is false when the
    /// active view's refresh failed (the notice gating; failures surface
    /// through their own error states).
    private func refreshActiveView(source: String) async -> ActiveRefresh {
        switch destination {
        case .graph:
            await graphModel.refreshInPlace(source: source)
            if case .failed = graphModel.phase {
                return ActiveRefresh(landed: false, refreshedTimeline: false, refreshedCorpus: false)
            }
            return ActiveRefresh(landed: true, refreshedTimeline: false, refreshedCorpus: false)
        case .timeline:
            guard libraryModel.hasSelectedProject else {
                return ActiveRefresh(landed: true, refreshedTimeline: false, refreshedCorpus: false)
            }
            await libraryModel.loadTimeline(preservingPhase: true)
            if case .failed = libraryModel.timelinePhase {
                return ActiveRefresh(landed: false, refreshedTimeline: true, refreshedCorpus: false)
            }
            return ActiveRefresh(landed: true, refreshedTimeline: true, refreshedCorpus: false)
        case .knowledge:
            if libraryModel.knowledgeScope == .allProjects {
                // FR-20: no needs-project state — the corpus refresh is
                // meaningful with no selected project.
                await libraryModel.loadAllKnowledge(preservingPhase: true)
                if case .failed = libraryModel.allKnowledgePhase {
                    return ActiveRefresh(landed: false, refreshedTimeline: false, refreshedCorpus: true)
                }
                return ActiveRefresh(landed: true, refreshedTimeline: false, refreshedCorpus: true)
            }
            guard libraryModel.hasSelectedProject else {
                return ActiveRefresh(landed: true, refreshedTimeline: false, refreshedCorpus: false)
            }
            await libraryModel.loadTimeline(preservingPhase: true)
            if case .failed = libraryModel.timelinePhase {
                return ActiveRefresh(landed: false, refreshedTimeline: true, refreshedCorpus: false)
            }
            return ActiveRefresh(landed: true, refreshedTimeline: true, refreshedCorpus: false)
        case .review, nil:
            return ActiveRefresh(landed: true, refreshedTimeline: false, refreshedCorpus: false)
        }
    }

    /// 2026-12-09 daemon-outage report (the frozen timeline): a poll-loop
    /// reconnection reloaded ONLY the projects list — the graph, the
    /// timeline, and the All-Projects corpus kept their last good (now
    /// stale) payloads forever, with no failure banner and no timer to
    /// ever notice (the user read the frozen surface as "logging
    /// stopped"). The (re)connect recovery sequence reloads EVERY
    /// stale-able Library surface (the sidebar groups Graph under
    /// Library): the GRAPH first (2026-12-10 follow-up — the default
    /// destination, with no dependency on the projects reload;
    /// GraphModel.fetch shows its honest loading skeleton when there is
    /// no payload), then the projects list (a selection that vanished
    /// while the server was down clears there, so the timeline guard
    /// below reads the honest selection), then the timeline when a
    /// project is selected and the All-Projects corpus when that scope
    /// is active — those IN PLACE
    /// (`preservingPhase: true`): the visible content stays up with no
    /// loading flip, and a still-down server surfaces through each
    /// surface's own failure state (stale content under its banner). The
    /// reads carry the current revision pin by construction
    /// (`loadTimeline`/`loadAllKnowledge` read `revisionRef()` at fetch
    /// time), so a reconnect while pinned re-reads at the pin — this adds
    /// NO new path around pins (the pinnedRef onChange handler remains
    /// the only pin-triggered refetch).
    private func resyncLibrarySurfaces() async {
        await graphModel.refreshInPlace(source: "reconnect")
        await libraryModel.loadProjects()
        if libraryModel.hasSelectedProject {
            await libraryModel.loadTimeline(preservingPhase: true)
        }
        if libraryModel.knowledgeScope == .allProjects {
            await libraryModel.loadAllKnowledge(preservingPhase: true)
        }
    }

    // MARK: - M2.12 history + live-update banners (app-level surfaces; the
    // export banner's siblings in the one defined stack — nothing z-fights)

    /// The persistent pinned-mode banner: "Viewing history — <short id>
    /// (<timestamp> UTC)" with the ONE-ACTION exit (Return to Latest).
    /// Rides the existing StateBanner machinery (copyable text included).
    @ViewBuilder
    private var historyBanner: some View {
        if let text = historyModel.pinnedBannerText {
            StateBanner(
                icon: "clock.arrow.circlepath",
                text: text,
                actionTitle: "Return to Latest"
            ) {
                historyModel.returnToLatest()
            }
            .padding(.top, 8)
            .accessibilityIdentifier("banner.historyPinned")
        }
    }

    /// The transient live-update notice: subtle, auto-dismissing (4 s,
    /// epoch-guarded), dismissed outright by a history pin (the two modes
    /// never coexist on screen).
    @ViewBuilder
    private var updatedNoticeBanner: some View {
        if let text = updatedNotice {
            StateBanner(
                icon: "arrow.triangle.2.circlepath",
                text: text,
                actionTitle: "Dismiss"
            ) {
                dismissUpdatedNotice()
            }
            .padding(.top, 8)
            .accessibilityIdentifier("banner.updatedNotice")
        }
    }

    private func showUpdatedNotice(for revision: String) {
        updatedNotice = HistoryBanner.updatedNoticeText(forRevision: revision)
        updatedNoticeEpoch += 1
        let epoch = updatedNoticeEpoch
        Task {
            try? await Task.sleep(for: .seconds(4))
            guard epoch == updatedNoticeEpoch else { return }
            updatedNotice = nil
        }
    }

    private func dismissUpdatedNotice() {
        updatedNoticeEpoch += 1 // invalidate any in-flight auto-dismiss
        updatedNotice = nil
    }

    private var splitView: some View {
        @Bindable var model = graphModel
        return NavigationSplitView {
            SidebarView(selection: $destination)
        } detail: {
            detail
                // M2.11 SIDEBAR IA RESTRUCTURE (user-directed 2026-12-03:
                // "we are currently conflating dataset with views of the
                // dataset, which is confusing" — user chose the
                // toolbar-dropdown shape): the DATASET selector is a leading
                // toolbar dropdown, declared HERE on the detail content (the
                // standing toolbar discipline — items live inside the region
                // that narrows with the inspector) so it renders on EVERY
                // destination: the timeline and knowledge views NEED a
                // project (their FR-20 needs-project states point at it), so
                // the affordance cannot be graph-scoped. One source of
                // truth: LibraryModel.selectedProjectID (selectProject
                // re-queries graph + timeline); "All Projects" is the reset
                // (one-action-way-back rule). The menu-bar twin
                // (File ▸ Dataset) lives in AglogApp's `.commands` — the
                // snippet is parent-sequenced (that file is concurrently
                // owned).
                .toolbar {
                    ToolbarItem(placement: .navigation) {
                        DatasetMenu()
                    }
                    // M2.12 HISTORY (plan Step 2f): the History affordance on
                    // EVERY destination (history pins the whole dataset
                    // view, not just the graph) — the toolbar button that
                    // anchors the revision-list popover. The View menu's
                    // "History…" opens the SAME popover through
                    // HistoryModel.popoverPresented (one source of truth;
                    // the commands cannot reach this environment). The
                    // pinned state shows in the button's icon so the mode is
                    // visible at the affordance, not only in the banner.
                    ToolbarItem(placement: .navigation) {
                        @Bindable var history = historyModel
                        return Button {
                            history.popoverPresented.toggle()
                        } label: {
                            Label(
                                "History",
                                systemImage: history.isPinned
                                    ? "clock.badge.checkmark"
                                    : "clock.arrow.circlepath"
                            )
                        }
                        .accessibilityLabel(history.isPinned ? "History — viewing a pinned revision" : "History")
                        .help("Browse the revision history and pin the view to a specific revision")
                        .accessibilityIdentifier("toolbar.history")
                        .popover(isPresented: $history.popoverPresented) {
                            HistoryPopover()
                        }
                    }
                }
                .background(
                    // M2.9 evidence: the detail region's frame — the narrowed
                    // area the toolbar items declared inside it lay out within.
                    // A real column insertion SHRINKS this rect by ~270; the
                    // convicted overlay build left it silent through toggles.
                    GeometryReader { geo in
                        Color.clear
                            .onAppear { AglogTrace.frame("content.detail", geo.frame(in: .global)) }
                            .onChange(of: geo.frame(in: .global)) { _, rect in
                                AglogTrace.frame("content.detail", rect)
                            }
                    }
                )
        }
        // M2.9→M2.10 (see the header): the inspector attaches at the ROOT of
        // the split view — WWDC23-10161's "entirely outside the navigation
        // structure" construction (Apple's own Landmarks macOS sample,
        // WWDC25-323, attaches it here too): a full-height trailing COLUMN
        // the split view lays out around — the user's trace already proved
        // the CONTENT narrows by it (canvas frames track the panel).
        //
        // 2026-12-03 USER DIRECTIVE — THE VISIBLE CLAIM IS RETIRED (an
        // ERA, twice superseded): the pop-out escalation "is an
        // affordance OF the inspector (it tears the inspector off into
        // its own window), so it belongs inside the inspector's
        // sub-view, not the main window's toolbar" — it lived in the
        // docked panel's own chrome until the 2026-12-07 hardware
        // report convicted BOTH the no-claim AND the hidden-claim
        // builds (the verdict below), the user's follow-up directive
        // gave the section its REAL content back (the pop-out IS the
        // claim)… and the 2026-12-08 VM diagnostic convicted THAT
        // construction's timing and closed-state reservation, so the
        // pop-out is BACK in the panel's chrome and the claim is the
        // minimal permanent hidden item below.
        //
        // 2026-12-07 VERDICT — THE DISCLOSED RISK MATERIALIZED: the
        // "unverified consequence" did not stay hypothetical. On user
        // hardware the att5 AX dump and UITests:1209 ("no frame reflow
        // on inspector toggle — the toolbar did not move with the
        // panel") convicted the retired-claim build: with the inspector
        // presented, the trailing toolbar items rendered INSIDE the
        // inspector's x-range — the panel covered them, ZERO toolbar
        // reflow on toggle. WWDC23-10161's rule is CONFIRMED on this
        // OS: an inspector whose content declares NO toolbar content
        // claims NO toolbar section ("the split view's toolbar spans
        // to the window's trailing edge and the full-height panel
        // covers its trailing items" — the 5th report).
        //
        // THE MECHANISM, PROVEN BY THE PROBE (glassprobe — a
        // pure-platform probe whose header carries the full experiment
        // log and verdict table, at
        // /Volumes/Development/hermes-rw/aglog-artifacts/glassprobe/
        // Sources/glassprobe/main.swift): the macOS 26 (Liquid Glass)
        // toolbar engine — the engine a macOS-26-target app like this
        // one runs (Package.swift pins .macOS("26.0")); a deployment
        // target BELOW 26 runs the LEGACY engine, which always reserves
        // the space, and earlier experiments that looked fine were
        // artifacts of that — reserves the inspector's toolbar section
        // ONLY when the inspector's own content declares toolbar
        // content. Probe verdict, hidden treatment: ONE
        // ToolbarItem { Image }.hidden() declared by the inspector's
        // content → section claimed, NOTHING rendered, both states
        // clean (open: the trailing items reflow LEFT of the panel;
        // closed: no phantom glyph at the trailing end).
        //
        // THE FIX, TAKE THREE (2026-12-08 REWORK — the user's three
        // directives, on the first clean 26.7.3 runs of the real-item
        // construction):
        //   (1) "the pop out button appears before the sidebar slides in
        //       (that should be fluid, pop out should always be inside
        //       the sidebar)" — the VM trace: pop-out frame events 6ms
        //       after the toggle press at its FINAL slot, panel moving
        //       ~250ms later. The pop-out is re-declared INSIDE the
        //       panel's own content (the header row below), so it rides
        //       the panel's slide; no hide logic at all.
        //   (2) "when the app first opens, the open inspector button is
        //       nearly but not quite flush with the upper right corner
        //       of the window" — the VM trace: the closed toggle's right
        //       edge sat 53pt from the corner, exactly the hidden
        //       pop-out's reserved section slot (the value-driven
        //       `.hidden()` kept the ~53pt capsule footprint claimed
        //       while invisible). The claim is now ONE minimal
        //       permanent hidden item (Color.clear 1×1, `.hidden()`
        //       unconditional — the 67324cd mechanism): the section
        //       stays claimed (the detail narrows with the panel) with
        //       a ~1pt footprint, and the closed reservation drops to
        //       the platform's standard toolbar inset.
        //   (3) the intermittent "substantial gap" on close — the VM
        //       trace: the toggle was a `.primaryAction` item,
        //       window-trailing OUTSIDE the detail section's narrowing;
        //       open it sat over the panel's band, close it traveled
        //       only ~18pt and its resting position depended on the
        //       section's animated width. The toggle is now a PLAIN
        //       ToolbarItem after the search + second fixed spacer in
        //       GraphView — automatic placement keeps it inside the
        //       detail section, riding the detail layout rather than
        //       the window-trailing slot, and flush right when closed.
        // The 2773489 value-driven `.hidden(!inspectorPresented)` is
        // DELETED (the pop-out is no longer a toolbar item — there is
        // nothing to hide); the claim's structure is CONSTANT, no
        // state-dependent content, no value-driven hidden (the d91cd95
        // conviction, preserved). The XCUI gates arbitrate the geometry
        // on the VM harness (the no-intersection gate, the popout-inside-
        // panel assertion, the toolbar-slide assertions, and the three
        // 2026-12-08 regression pins —
        // testToolbarGeometryNoOverlapSearchTrailingAndBounded,
        // testToolbarItemsShiftByPanelWidthOnInspectorToggle); the
        // user's 26.7.3 rebuild is the DECISIVE gate.
        //
        // TOP ALIGNMENT (2026-12-03 report: "the top of the inspector
        // is also not aligned with the top of the window" — the panel's
        // rounded top started a band below the toolbar while the canvas
        // started flush): NO app-code top padding or spacing exists on
        // the inspector path (the app-level banners sit ABOVE the
        // split view and push canvas and panel EQUALLY; the panel
        // content mounts with no padding of its own) — the band was the
        // platform's rendering for the then-VISIBLE claim glyph.
        // 2026-12-07 probe captures: with the claim HIDDEN the panel
        // hangs flush from the window content's top, and — the
        // load-bearing finding for the real-item era — the 'visible'
        // arm shows the SAME flush top: the claim glyph renders in the
        // section band OVER the panel and the panel runs up under the
        // toolbar (glassprobe-visible-open1.png; the 2026-12-03 band did
        // not reproduce in the probe's visible arm — a 26.6.2 VM capture
        // vs the 2026-12-03 hardware report). The 2026-12-08 rework
        // removes the visible glyph entirely (the claim is a hidden 1×1
        // item; the pop-out is panel content now), so the flush-top
        // construction is the hidden-arm one. The XCUI top-alignment
        // gate (Δy ≤ 12 vs the canvas top) still pins the contract; the
        // user's hardware run arbitrates the residue.
        .inspector(isPresented: $model.inspectorPresented) {
            // THE POP-OUT LIVES INSIDE THE PANEL (2026-12-08 REWORK, the
            // user's directive: "the pop out button appears before the
            // sidebar slides in (that should be fluid, pop out should
            // always be inside the sidebar)"). The 2026-12-07 construction
            // made the pop-out the inspector's real TOOLBAR item — the
            // section claim — and the VM trace convicted its timing: the
            // pop-out's frame events fired 6ms after the toggle press at
            // its FINAL slot while the panel started moving ~250ms later,
            // so it materialized at the destination before the sidebar
            // arrived. Re-declared HERE, in the panel's own content as a
            // top-trailing header row above InspectorView (the pre-5d3e773
            // construction, restored), it rides the panel's own slide:
            // fluid, always inside the sidebar, visible only while the
            // panel is presented — no hide logic at all. InspectorView
            // itself stays chrome-free: the pop-out WINDOW
            // (InspectorPanelView) renders the same view, and a "tear off"
            // button inside the already-torn-off window would be nonsense.
            VStack(spacing: 0) {
                inspectorPanelHeader
                InspectorView(model: inspectorModel, rootID: model.selection, graph: graphModel.payload)
            }
            // THE SECTION CLAIM — A MINIMAL PERMANENT HIDDEN ITEM
            // (2026-12-08, the 67324cd mechanism restored). The ONE
            // unconditional ToolbarItem the INSPECTOR'S OWN CONTENT
            // declares so the v26 toolbar engine reserves the inspector's
            // toolbar SECTION — without it the toolbar spans to the
            // window's trailing edge and the panel COVERS the trailing
            // items (the convicted overlap; WWDC23-10161's rule, confirmed
            // on this OS). `.hidden()` hides the ENTIRE item, so it draws
            // NO capsule, while the section stays claimed with a ~1pt
            // footprint: (a) the detail section narrows with the panel —
            // the constant-claim fluidity, trace-proven in the 67324cd
            // era — and (b) the closed-state reservation drops from the
            // real pop-out's ~53pt capsule footprint to ~0, so the toggle
            // sits flush at the corner (standard inset only — the user's
            // 2026-12-08 "nearly but not quite flush" report). Structure
            // is CONSTANT: no state-dependent content, no value-driven
            // hidden. The 2773489 value-driven
            // `.hidden(!inspectorPresented)` and its doc blocks are
            // DELETED — the pop-out is no longer a toolbar item, so there
            // is nothing to hide.
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Color.clear.frame(width: 1, height: 1)
                }
                .hidden()
            }
            .inspectorColumnWidth(270)
            // M2.8 evidence: the inspector panel's global frame (the
            // geometry the toolbar no-overlap gates and the trace
            // compare the toolbar items against), + the XCUI identifier
            // the UI tests query. The identifier rides the BACKGROUND
            // frame probe, NOT the content VStack: macOS 26 HOISTS a
            // container's accessibilityIdentifier over every
            // descendant's own identifier in the AX tree (VM-suite
            // evidence, three runs: the panel-header popout surfaced
            // as identifier 'inspector.panel' instead of its own
            // 'inspector.toolbar.popout'; .accessibilityElement
            // (children: .contain) did NOT stop the hoist). On the
            // background layer the identifier still maps the panel's full
            // frame for the geometry gates while the content subtree keeps
            // its own identifiers — the pre-5d3e773 panel-header
            // construction proved exactly this arrangement on the VM, and
            // the 2026-12-08 rework restores it: the pop-out is panel
            // content again, so it is back IN this subtree and its
            // 'inspector.toolbar.popout' identifier must survive (the
            // geometry + toggle gates query it). If a future OS hoists the
            // background identifier over the header button again, the
            // popout existence gates fail loudly — the hoist is a
            // regression, not a silent contract change.
            .background(
                GeometryReader { geo in
                    Color.clear
                        .accessibilityIdentifier("inspector.panel")
                        .onAppear { AglogTrace.frame("inspector.panel", geo.frame(in: .global)) }
                        .onChange(of: geo.frame(in: .global)) { _, rect in
                            AglogTrace.frame("inspector.panel", rect)
                        }
                }
            )
        }
        // ONE ANIMATED TRANSACTION FOR THE WHOLE TOGGLE (2026-12-02 user
        // report: "the inspector slide in/out animation is not smooth
        // anymore… the pop out button appears first… then the inspector
        // slides out, pushing the main toolbar left… on hide the button
        // disappears immediately and the toolbar expands to fill before
        // the panel finishes sliding closed").
        //
        // CONSTRUCTION VERIFIED FIRST (the deepened user critique: "not
        // just transactions, but native layout mechanics… the split view's
        // layout engine derives the section, the geometry, the reflow, and
        // the ANIMATION from that relationship"). The shape IS the
        // platform's intended one: the inspector sits at the split view's
        // ROOT (WWDC23-10161's outside-navigation construction; current
        // 2026 guidance: "apply the modifier to the root of the split
        // view"). [2026-12-03: the inspector stopped declaring toolbar
        // content — the pop-out moved into the panel's chrome and the
        // section claim was retired; 2026-12-07: the claim came BACK as
        // one unconditional HIDDEN item, FAILED on the user's 26.7.3
        // hardware, and was retired the same day for the REAL item —
        // the pop-out IS the claim; 2026-12-08: the VM diagnostic
        // convicted the real-item construction's timing (pop-out 6ms
        // after the press at its final slot, panel ~250ms later) and
        // closed-state reservation (53pt), so the pop-out is BACK in
        // the panel's chrome and the claim is ONE minimal permanent
        // hidden item (the verdict note at the `.inspector` above
        // carries the full story).] The one developer seam — the
        // CONDITIONAL d91cd95 added to the item — stands convicted by
        // the ANIMATION evidence, not by the visibility catch it fixed:
        // the user's ms trace (taken on the conditional construction)
        // shows the close direction snapping the toolbar in 4-6ms while
        // the panel animates ~220ms separately, while the open direction
        // — which structurally MATERIALIZES the item — animates the
        // toolbar reflow (interleaved frames). Structural
        // insertion/removal is un-animated; dematerializing the item on
        // close is the one asymmetry between the directions. The
        // FALSIFICATION EXPERIMENT removed it: the item is unconditional
        // again, the section permanently claimed, nothing structurally
        // flips on toggle. The d91cd95 visibility conviction still stands
        // as a fact (macOS 26 keeps dismissed builder content mounted in
        // the main toolbar; no `.inspector` ToolbarPlacement case;
        // toolbarVisibility(_:for:) has no inspector section placement)
        // — and it is exactly why the 2026-12-08 rework takes the
        // pop-out OUT of the toolbar entirely: as panel content it is
        // visible only while presented (no dismissed-content mounting,
        // no hide logic), while the section claim is a minimal
        // permanent HIDDEN item whose structure never flips. The
        // 2773489 value-driven `hidden(Bool)` flip is DELETED with the
        // toolbar-item pop-out; the toggle gate's closed-state
        // non-existence assert is now STRUCTURAL (the button is panel
        // content), not a hide.
        //
        // ONE ANIMATED TRANSACTION FOR THE WHOLE TOGGLE (the verified
        // mechanism, unchanged): ONE value-scoped implicit animation at
        // the presentation host creates the same transaction for EVERY
        // mutation path — toolbar button, ⌘I menu command, escalation,
        // panel handoff, and the binding's own set (divider collapse /
        // state restoration), which withAnimation at call sites would
        // miss. No manual animation code, no custom transitions, no
        // split fades that remove structure early. The END states are
        // what the XCUI gates assert; the transaction only changes how
        // the system gets there.
        //
        // THE RESIDUAL SYNC TUNING (2026-12-03, the "delay between things
        // moving and the panel sliding in" report — the user's trace shows
        // the detail/panel frames leading the toolbar frames by ~3-12ms).
        // Two findings, from the docs + the SDK interface + the trace:
        //
        // 1. THE SPRING MISMATCH (the dominant term): the panel slide is
        //    the NATIVE inspector transition — AppKit-side, not ours to
        //    parameterize (the `.inspector` docs expose no animation
        //    control; WWDC23-10156/SDK interface: `.smooth` is
        //    `spring(duration: 0.5, bounce: 0)`). The user's ms trace
        //    measured the native slide at ~220ms — so the pre-tuning
        //    transaction put the toolbar/detail reflow on a 500ms spring
        //    while the panel arrives in ~220ms: the chrome kept traveling
        //    more than twice as long as the panel, which reads as "things
        //    still moving after the panel has settled." Unification is
        //    only possible from OUR side: match the transaction's spring
        //    to the MEASURED native slide — `.smooth(duration: 0.22)`,
        //    same spring family (no bounce, like the panel's slide),
        //    same transaction mechanism (both-directions animation
        //    preserved — this changes timing characteristics only,
        //    never structure).
        // 2. THE START OFFSET (the residual, not directly fixable): the
        //    few-ms lead is the documented SwiftUI↔AppKit animation seam
        //    ("Unifying your app's animations": the frameworks have
        //    different animation implementations, and timing sync across
        //    the seam is a known troubleshooting category; the remedy it
        //    documents — passing a SwiftUI Animation to AppKit via
        //    NSAnimationContext.animate — only applies to AppKit call
        //    sites WE own, and `.inspector`'s internal transition is not
        //    one). With the durations unified, the residual offset is a
        //    constant few-ms lead of identical curves — below perceptual
        //    threshold; if the next trace still shows it bothering the
        //    eye, the numbers are now in place to revisit.
        //
        // THE VARIANT TEST (2026-12-03 retest: "animation is smoother but
        // still slightly off" — the residual stands, and with the section
        // now PERMANENTLY claimed, the untested lever was REMOVING this
        // modifier entirely: maybe the native inspector transition owns
        // the dependent reflow and the transaction double-animates it).
        // Verdict from the trace record — the reflow is OURS to animate,
        // the modifier STAYS:
        // - The pre-tuning trace is the discriminator: with this
        //   modifier's spring at 0.5s, the user SAW the chrome (toolbar
        //   band + detail) travel ~500ms while the panel arrived in the
        //   native ~220ms — the reflow's duration DEMONSTRABLY followed
        //   OUR spring. The native transition animates the PANEL; it
        //   does not own the dependent layout. (The old conditional
        //   item's close-direction 4-6ms snap was the SECTION's
        //   structural dematerialization — un-animated by ANY system —
        //   not evidence that the band ignores transactions.)
        // - Docs are SILENT on `.inspector`'s animation ownership (its
        //   reference says only "inserts an inspector"; nothing states
        //   the presentation animates dependent layout) — so this is
        //   inference from the trace record, labeled as such.
        // - Therefore removing the modifier would leave the reflow with
        //   NO animator: the band + detail snap to their end states
        //   while the panel still slides — recreating the M2.9-era
        //   "toolbar expands to fill before the panel finishes sliding
        //   closed" jank, and the panel-chrome pop-out control would pop
        //   in off-transaction instead of riding the panel's transition.
        // THE ONE-LINE FLIP (the other variant, for the user's trace):
        // delete the `.animation` line below. If the user's trace shows
        // the reflow STILL animating both directions without it —
        // toolbar.* and inspector.panel frame events interleaved over
        // the same ~220ms with no 4-6ms snap — then the native
        // transition DOES own the reflow, the transaction is redundant,
        // and the no-modifier build ships (fewer modifiers, and the
        // residual seam may shrink to the panel alone).
        //
        // The END states are what the XCUI gates assert; this only changes
        // how the system gets there.
        .animation(Self.inspectorToggleAnimation, value: graphModel.inspectorPresented)
        .task {
            // Tier 3 (M2.6): every surface (menu bar, context menu, popover)
            // escalates through `graphModel.showInspectorPanel()`, which
            // calls this closure — `.commands` cannot capture the
            // environment, so the wiring lives here, once.
            graphModel.openInspectorPanel = { openWindow(id: InspectorPanel.sceneID) }
        }
        // M2.6 tier interplay: selection NO LONGER auto-presents the docked
        // inspector — a click is the Tier-1 quick-look (popover at the node);
        // presenting a study surface is the deliberate ESCALATE act
        // (`GraphModel.inspect`), which sets `inspectorPresented` itself.
        // A presented dock/panel follows the shared selection via its own
        // `.task(id:)`.
        // M2.8 evidence: the toggle moment, marked in the trace so the
        // surrounding `frame` lines (toolbar items + inspector panel) can be
        // read as the before/after of exactly this transition.
        .onChange(of: graphModel.inspectorPresented) { _, presented in
            AglogTrace.event("inspector_toggle", "presented=\(presented ? 1 : 0)")
        }
    }

    // MARK: - M2.6→2026-12-08 the inspector panel's own pop-out header

    /// The panel's own chrome (2026-12-08 REWORK, restoring the
    /// pre-5d3e773 construction): the Tier-3 pop-out escalation lives
    /// INSIDE the docked panel as a top-trailing header row above
    /// InspectorView — one action from the surface it tears off,
    /// reachable in the docked state ("if it isn't obvious, it isn't
    /// there"), and riding the panel's own slide so it can never appear
    /// before the sidebar (the user's 2026-12-08 directive: "the pop out
    /// button appears before the sidebar slides in (that should be
    /// fluid, pop out should always be inside the sidebar)"). The
    /// 2026-12-07 toolbar-item home is retired: its frame events fired
    /// 6ms after the toggle press at the final slot while the panel
    /// started moving ~250ms later (VM diagnostic), and its hidden
    /// reservation held the closed toggle 53pt off the corner.
    ///
    /// The retired-slot era's "Show Inspector" reopen content
    /// (`inspector.toolbar.reopen`) stays deleted — the persistent Toggle
    /// Inspector button (a PLAIN detail-section trailing ToolbarItem in
    /// GraphView since the 2026-12-08 rework; same glyph and model path
    /// it always wore) remains the one-action way back.
    ///
    /// The disabled state stays payload-honest (visible-but-greyed,
    /// never vanishing): with nothing fetched there is nothing to tear
    /// off.
    private var inspectorPanelHeader: some View {
        HStack {
            Spacer(minLength: 8)
            inspectorPopoutButton
        }
        .padding(EdgeInsets(top: 6, leading: 12, bottom: 6, trailing: 12))
    }

    /// The Tier-3 pop-out escalation button. Body BYTE-IDENTICAL across
    /// the 2026-12-08 rework — action (`graphModel.showInspectorPanel()`),
    /// Label, accessibilityLabel, help, disabled state, the STABLE
    /// accessibility identifier `inspector.toolbar.popout` (the "toolbar"
    /// is historical — the UITest contract — not a location claim), and
    /// the TraceFrame evidence tag. Only its declaration site changed:
    /// it lives in `inspectorPanelHeader` now, not the `.inspector`
    /// toolbar builder.
    private var inspectorPopoutButton: some View {
        Button {
            graphModel.showInspectorPanel()
        } label: {
            Label("Show Inspector as Panel", systemImage: "rectangle.on.rectangle")
        }
        .accessibilityLabel("Show inspector as panel")
        .help("Open the inspector in a new window")
        .disabled(!graphModel.hasPayload)
        .accessibilityIdentifier("inspector.toolbar.popout")
        .modifier(TraceFrame(id: "inspector.toolbar.popout"))
    }

    // MARK: - FR-10 export surface (app-level; see the VStack note in `body`)

    @ViewBuilder
    private var exportBanner: some View {
        switch libraryModel.exportPhase {
        case .idle, .fetching:
            EmptyView()
        case .succeeded(let url):
            StateBanner(
                icon: "checkmark.circle",
                text: "Exported workstream to \(url.lastPathComponent)",
                actionTitle: "Dismiss"
            ) {
                libraryModel.dismissExportConfirmation()
            }
            .padding(.top, 8)
            .accessibilityIdentifier("banner.exportSuccess")
        case .failed(let message):
            StateBanner(
                icon: "exclamationmark.triangle",
                text: "Workstream export failed — \(message)",
                actionTitle: "Retry"
            ) {
                Task { await libraryModel.exportWorkstream() }
            }
            .padding(.top, 8)
            .accessibilityIdentifier("banner.exportFailure")
        }
    }

    @ViewBuilder
    private var detail: some View {
        switch destination {
        case .graph:
            GraphView(model: graphModel)
        case .timeline:
            TimelineView()
        case .knowledge:
            KnowledgeView(
                onRevealInTimeline: { activityID, projectID in
                    if libraryModel.knowledgeScope == .allProjects {
                        // Cross-project jump: the derived project is the
                        // honest destination. Empty derived project = no
                        // jump (the row hides the affordance); never fall
                        // back to whatever project happens to be selected.
                        guard let projectID, !projectID.isEmpty else { return }
                        Task {
                            await libraryModel.reveal(activityID: activityID, projectID: projectID)
                            destination = .timeline
                        }
                    } else {
                        libraryModel.reveal(activityID: activityID)
                        destination = .timeline
                    }
                },
                onShowInGraph: { id, projectID in
                    // FR-11 anchored reveal: switch first, then resolve the
                    // scope/load/select/recenter/open-inspector path.
                    destination = .graph
                    Task { await graphModel.reveal(id: id, projectID: projectID) }
                }
            )
        case .review:
            // The plan's M3 note: Review stays a placeholder but renders the
            // honest "in development" state — never a blank canvas.
            ContentUnavailableView(
                "Review",
                systemImage: Destination.review.systemImage,
                description: Text("In development — the curation report (findings grouped by kind, suggested links, and the apply dialog) arrives in milestone M4. Run `aglog review` in your terminal for the report today.")
            )
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .accessibilityIdentifier("review.placeholder")
        case nil:
            Text("Select a destination in the sidebar")
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

#Preview {
    let service = PreviewFixtureService()
    let model = AppModel(config: AppConfig(), clientFactory: { _ in service })
    let history = HistoryModel(service: { model.service })
    let library = LibraryModel(service: { model.service }, revisionRef: { history.pinnedRef })
    return ContentView()
        .environment(model)
        .environment(GraphModel(service: { model.service }, revisionRef: { history.pinnedRef }))
        .environment(library)
        .environment(InspectorModel(service: { model.service }, revisionRef: { history.pinnedRef }))
        .environment(history)
}

#Preview("Disconnected") {
    let model = AppModel(config: AppConfig(), clientFactory: { _ in UnreachablePreviewService() })
    let history = HistoryModel(service: { model.service })
    let library = LibraryModel(service: { model.service }, revisionRef: { history.pinnedRef })
    return ContentView()
        .environment(model)
        .environment(GraphModel(service: { model.service }, revisionRef: { history.pinnedRef }))
        .environment(library)
        .environment(InspectorModel(service: { model.service }, revisionRef: { history.pinnedRef }))
        .environment(history)
}

/// Always-failing service for the disconnected-state preview.
private struct UnreachablePreviewService: AglogServicing {
    func meta() async throws -> Meta { throw URLError(.cannotConnectToHost) }
    func graph(days: Int?, project: String?, ref: String?) async throws -> GraphPayload { throw URLError(.cannotConnectToHost) }
    func document(id: String, ref: String?) async throws -> AglogDocument { throw URLError(.cannotConnectToHost) }
    func rawDocument(id: String, ref: String?) async throws -> Data { throw URLError(.cannotConnectToHost) }
    func projects(ref: String?) async throws -> [ProjectSummary] { throw URLError(.cannotConnectToHost) }
    func timeline(project: String, days: Int?, ref: String?) async throws -> Timeline { throw URLError(.cannotConnectToHost) }
    func fetchKnowledge(project: String?, concept: String?, actor: String?, days: Int?, q: String?, ref: String?) async throws -> [KnowledgeEntry] { throw URLError(.cannotConnectToHost) }
    func workstream(project: String, days: Int?, ref: String?) async throws -> Data { throw URLError(.cannotConnectToHost) }
    func review(days: Int?, ref: String?) async throws -> ReviewReport { throw URLError(.cannotConnectToHost) }
    func revisions(limit: Int?) async throws -> [RevisionInfo] { throw URLError(.cannotConnectToHost) }
    func cluster(k: Int?) async throws -> ClusterResponse { throw URLError(.cannotConnectToHost) }
    func link(_ request: LinkRequest) async throws -> LinkResponse { throw URLError(.cannotConnectToHost) }
}
