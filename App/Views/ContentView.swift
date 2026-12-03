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
/// M2.10 completes the construction the way WWDC23-10161 documents:
/// toolbar content declared WITHIN the inspector's view builder is placed
/// "in the section of the toolbar above the inspector" — one real item
/// (the Tier-3 pop-out escalation, declared WHILE PRESENTED — see the
/// user-catch note at the `.toolbar` below) claims that section, the main
/// content's toolbar now ends at the panel's leading edge, and the detail's
/// items slide left by the panel width on toggle. The column width stays pinned
/// to 270 so the acceptance grep reads a deterministic ~270 delta.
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
            // FR-1: the dynamic projects list loads on (re)connect.
            if appModel.state == .connected {
                await libraryModel.loadProjects()
            }
        }
        .onChange(of: appModel.state) { _, state in
            if state == .connected {
                Task { await libraryModel.loadProjects() }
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
        .onChange(of: appModel.revisionEpoch) { _, _ in
            guard let revision = appModel.latestRevision else { return }
            Task { @MainActor in
                let refreshed = await refreshActiveView(source: "live-refresh")
                await libraryModel.loadProjects(preservingPhase: true)
                if refreshed {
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
                await refreshActiveView(source: "history")
                await libraryModel.loadProjects(preservingPhase: true)
                if libraryModel.hasSelectedProject {
                    await libraryModel.loadTimeline(preservingPhase: true)
                }
                await inspectorModel.refreshStack()
            }
        }
    }

    /// M2.12: the ACTIVE view's in-place refresh — the one path both the
    /// live-update revision change and the history pin/unpin drive. The
    /// graph keeps its picture on screen (no loading skeleton); the other
    /// destinations refresh through their own models the same way. Review
    /// is the M4 placeholder (nothing to refresh). Returns whether the
    /// active view's refresh LANDED (the notice gating; failures surface
    /// through their own error states).
    private func refreshActiveView(source: String) async -> Bool {
        switch destination {
        case .graph:
            await graphModel.refreshInPlace(source: source)
            if case .failed = graphModel.phase { return false }
            return true
        case .timeline, .knowledge:
            guard libraryModel.hasSelectedProject else { return true }
            await libraryModel.loadTimeline(preservingPhase: true)
            if case .failed = libraryModel.timelinePhase { return false }
            return true
        case .review, nil:
            return true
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
        // M2.10 — THE TOOLBAR SECTION RULE, the piece the M2.9 build was
        // missing (the 5th-report conviction: "The inspector is on top of
        // the toolbar container instead of compressing the width of the
        // toolbar container"). WWDC23-10161, verbatim mechanics: "The
        // toolbar item will appear in the section of the toolbar above the
        // inspector because it's declared within the inspector's view
        // builder"; "If the inspector has toolbar content, that content
        // will be placed in a toolbar section specifically for the
        // inspector." An inspector that declares NO toolbar content claims
        // NO section — so the split view's toolbar spans to the window's
        // trailing edge and the full-height panel covers its trailing
        // items (the exact conviction; the same rule holds for split-view
        // columns, where a column without toolbar content gets no section
        // of its own). Declaring one real item BELOW claims the section:
        // the main content's toolbar now ENDS at the panel's leading edge,
        // so presenting the inspector narrows the toolbar band by the
        // panel width and the items declared inside the detail (search,
        // recenter, toggle-inspector) slide left by ~270 — the user's
        // binding spec, natively ("the toolbar's width should reduce by
        // the same amount as the panel slides in").
        .inspector(isPresented: $model.inspectorPresented) {
            InspectorView(model: inspectorModel, rootID: model.selection)
                .inspectorColumnWidth(270)
                // The section claim (see above): one real ToolbarItem —
                // the Tier-3 escalation, which the mouse-first rule wants
                // visible while the study surface is on screen ("if it
                // isn't obvious, it isn't there").
                //
                // FALSIFICATION RESULT (2026-12-02→03, the OVERTURNED-BY
                // -EXPERIMENT entry in the skill): with the item UNCONDI
                // TIONAL, the user's trace shows the toolbar animating
                // BOTH toggle directions — the d91cd95 conditional (a
                // structural `if`) was the un-animated-pop culprit all
                // along. The item therefore stays declared PERMANENTLY:
                // the section is permanently claimed and nothing
                // structurally flips on toggle. Structural `if` in
                // toolbar builders never returns.
                //
                // THE FOLLOW-UP (superseded by the content-swap below):
                // the opacity-only treatment delivered the d91cd95
                // preference but its DISCLOSED RISK materialized on the
                // 2026-12-03 retest — macOS 26 draws the glass capsule
                // behind the ITEM, so alpha-0 content left an empty pill
                // ("empty capsule remaining where the pop out button
                // was"). The Branch-A docs-check claim ("no native
                // per-state toolbar-item mechanism") was INCOMPLETE:
                // `ToolbarContent.hidden(_:)` exists — Apple's "Adopting
                // Liquid Glass" overview names this exact symptom and
                // prescribes hiding the ITEM, not the view. It was
                // evaluated and NOT taken: whether a hidden item keeps
                // the section CLAIMED (the falsification win requires
                // the claim in BOTH states), and whether hide/show
                // animates rather than snaps, are unverified — a hidden
                // item is one GUI-session probe away (the glassprobe
                // scratch app carries a `hiddenitem` treatment ready to
                // run). The shipped treatment is the pre-approved
                // content-swap (see `inspectorSectionItem`): both
                // controls permanently mounted, state-driven rendering,
                // real content in the capsule at all times. The frame
                // probe still emits `inspector.toolbar.popout` events
                // in BOTH states — the trace signature of "structure
                // alive, rendering state-driven".
                .toolbar {
                    ToolbarItem {
                        inspectorSectionItem
                    }
                }
                // M2.8 evidence: the inspector panel's global frame (the
                // geometry the toolbar no-overlap gates and the trace
                // compare the toolbar items against), + the XCUI identifier
                // the UI tests query.
                .accessibilityIdentifier("inspector.panel")
                .background(
                    GeometryReader { geo in
                        Color.clear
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
        // view"), and the pop-out action — REAL content of the inspector
        // surface — is declared in the inspector's own builder, which is
        // what materializes the inspector's toolbar SECTION. The one
        // developer seam — the CONDITIONAL d91cd95 added to the item —
        // stands convicted by the ANIMATION evidence, not by the
        // visibility catch it fixed: the user's ms trace (taken on the
        // conditional construction) shows the close direction snapping
        // the toolbar in 4-6ms while the panel animates ~220ms
        // separately, while the open direction — which structurally
        // MATERIALIZES the item — animates the toolbar reflow
        // (interleaved frames). Structural insertion/removal is
        // un-animated; dematerializing the item on close is the one
        // asymmetry between the directions. The FALSIFICATION
        // EXPERIMENT (this change) removes it: the item is unconditional
        // again, the section permanently claimed, nothing structurally
        // flips on toggle. The d91cd95 visibility conviction still stands
        // as a fact (macOS 26 keeps dismissed builder content mounted in
        // the main toolbar; no `.inspector` ToolbarPlacement case;
        // toolbarVisibility(_:for:) has no inspector section placement)
        // — the pop-out item WILL render in the closed-state toolbar
        // again, accepted for this pass; if the hypothesis holds, the
        // follow-up hides that affordance WITHOUT structural flips, and
        // if the snap persists instead, the machinery is convicted and
        // Construction B (NSSplitViewController) proceeds.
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
        //   closed" jank, and the content-swap crossfade (see
        //   `inspectorSectionItem`) would pop instead of fading.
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

    // MARK: - M2.10 the inspector's own toolbar section

    /// The item that CLAIMS the inspector's toolbar section (WWDC23-10161:
    /// content declared in the inspector's view builder lands in "the
    /// section of the toolbar above the inspector" — without it the split
    /// view's toolbar spans the window and the panel covers its trailing
    /// items, the 5th-report conviction). Declared UNCONDITIONALLY,
    /// permanently (the falsification result: the d91cd95 structural
    /// conditional was the un-animated-pop culprit; with the item always
    /// declared the section stays claimed and both toggle directions
    /// animate).
    ///
    /// THE CONTENT-SWAP (2026-12-03 retest: "when the docked inspector is
    /// closed, there is an empty capsule remaining where the pop out button
    /// was" — the Branch-A DISCLOSED RISK materialized). macOS 26 draws
    /// the Liquid Glass capsule behind the TOOLBAR ITEM, not the content:
    /// Apple's "Adopting Liquid Glass" overview names exactly this symptom
    /// ("If you see an empty toolbar item without any content, your app
    /// might be hiding the view in the toolbar item instead of the item
    /// itself") and WWDC25-310 confirms "NSToolbar automatically puts the
    /// glass material behind every toolbar item". So alpha-0 content keeps
    /// a drawn-but-empty capsule. The pre-approved fallback replaces the
    /// invisible-nothing with a REAL closed-state affordance: the item
    /// permanently hosts BOTH controls in a ZStack, one visible per
    /// state, each with the full state-driven rendering treatment
    /// (opacity + hit-testing + accessibilityHidden + disabled) — NO
    /// structural flips anywhere, and the capsule hosts real content at
    /// ALL times, mid-crossfade included (the crossfade rides the
    /// presentation-host transaction). The item's frame is the ZStack
    /// union, CONSTANT across states — the section band keeps its width
    /// through the toggle (no extra geometry churn for the animation).
    ///
    /// - OPEN: the pop-out escalation, exactly as before (the Tier-3
    ///   affordance, driving `showInspectorPanel()`).
    /// - CLOSED: a "Show Inspector" affordance (the `sidebar.trailing`
    ///   glyph + label, driving `inspectorPresented.toggle()` — the SAME
    ///   model path as the trailing Toggle Inspector button and ⌘I). This
    ///   duplicates the trailing toggle's action, disclosed: the capsule
    ///   constraint means the closed state cannot show nothing (the
    ///   documented item-level alternative — `ToolbarContent.hidden(_:)`
    ///   — was evaluated and NOT taken: whether a hidden item keeps the
    ///   section CLAIMED, and whether its hide/show animates rather than
    ///   snapping, are both unverified, and the falsification win requires
    ///   the claim to hold in BOTH states; see the comment above the
    ///   `.animation` line). The payoff: the one-action-way-back rule —
    ///   the trailing slot where the inspector went offers the obvious way
    ///   back, labeled ("if it isn't obvious, it isn't there").
    ///
    /// The trace keeps `inspector.toolbar.popout` frame events in BOTH
    /// states (the probe mounts on the ZStack, outside both opacity
    /// treatments) — structure alive, rendering state-driven.
    private var inspectorSectionItem: some View {
        let presented = graphModel.inspectorPresented

        // OPEN-state content — the pop-out button, byte-for-byte the
        // pre-swap treatment's payload.
        let popout = Button {
            graphModel.showInspectorPanel()
        } label: {
            Label("Show Inspector as Panel", systemImage: "rectangle.on.rectangle")
        }
        .accessibilityLabel("Show inspector as panel")
        .help("Open the inspector in a new window")
        // Open: enabled by payload (unchanged). Closed: always disabled —
        // the hidden control must not take keyboard focus, payload or not.
        .disabled(!presented || !graphModel.hasPayload)
        .accessibilityIdentifier("inspector.toolbar.popout")
        .opacity(presented ? 1 : 0)
        .allowsHitTesting(presented)
        .accessibilityHidden(!presented)

        // CLOSED-state content — the re-open affordance (the content-swap
        // half). Mirrors the trailing Toggle Inspector button's glyph and
        // model path; labeled so the capsule reads as a button, not a
        // blank pill with a stray icon.
        let reopen = Button {
            graphModel.inspectorPresented.toggle()
        } label: {
            Label("Show Inspector", systemImage: "sidebar.trailing")
        }
        .accessibilityLabel("Show inspector")
        .help("Show the docked inspector")
        .disabled(presented) // inactive (invisible) while open — no focus
        .accessibilityIdentifier("inspector.toolbar.reopen")
        .opacity(presented ? 0 : 1)
        .allowsHitTesting(!presented)
        .accessibilityHidden(presented)

        return ZStack {
            popout
            reopen
        }
        .background(
            // Same evidence loop as the GraphView toolbar tags: the section
            // item's frame is the before/after the inspector-toggle grep
            // reads for the inspector's own band. Mounted OUTSIDE both
            // opacity treatments, so it keeps emitting in BOTH states —
            // the trace's proof that structure stayed claimed while the
            // rendering went state-driven.
            GeometryReader { geo in
                Color.clear
                    .onAppear { AglogTrace.frame("inspector.toolbar.popout", geo.frame(in: .global)) }
                    .onChange(of: geo.frame(in: .global)) { _, rect in
                        AglogTrace.frame("inspector.toolbar.popout", rect)
                    }
            }
        )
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
                onRevealInTimeline: { activityID in
                    // The discovered-in link: reveal the session in the
                    // timeline (the model's request drives the table
                    // selection), then switch the destination.
                    libraryModel.reveal(activityID: activityID)
                    destination = .timeline
                },
                onShowInGraph: { id in
                    // Chip escalation: select the node, present the study
                    // surface (the established inspect path), switch over.
                    graphModel.inspect(id)
                    destination = .graph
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
    func workstream(project: String, days: Int?, ref: String?) async throws -> Data { throw URLError(.cannotConnectToHost) }
    func review(days: Int?, ref: String?) async throws -> ReviewReport { throw URLError(.cannotConnectToHost) }
    func revisions(limit: Int?) async throws -> [RevisionInfo] { throw URLError(.cannotConnectToHost) }
    func cluster(k: Int?) async throws -> ClusterResponse { throw URLError(.cannotConnectToHost) }
    func link(_ request: LinkRequest) async throws -> LinkResponse { throw URLError(.cannotConnectToHost) }
}
