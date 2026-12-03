import Testing
@testable import Aglog

/// M3.1 FR-1 sidebar destination gates (the dead-rows report).
///
/// The row/trace/XCUI contract hangs off `Destination.rawValue` tokens in
/// three places: the `sidebar.destination.<rawValue>` accessibility
/// identifiers the UI tests click, the `destination_change` trace event's
/// `old=`/`new=` values (the user's grep), and the ForEach identity. A
/// rename or a case added without a row in the sidebar (or a branch in
/// ContentView's `detail` switch) would silently break the grep and the
/// click gates — this pins the tokens and the renderability of every case.
///
/// Binding propagation itself (row click → selection binding → content
/// switch) is GUI wiring with no unit seam: that path is gated by the XCUI
/// destination-switch test (`testSidebarDestinationRowsSwitchContent`)
/// executed in the user's GUI session, with the `destination_change` trace
/// as the headless localization instrument.
@Suite("Sidebar destinations")
struct DestinationTests {
    /// The stable token set — the exact values the trace grep
    /// (`destination_change old=… new=…`) and the XCUI queries depend on.
    @Test func rawValueTokensAreStableAndComplete() {
        #expect(Destination.allCases.map(\.rawValue) == ["graph", "timeline", "knowledge", "review"])
        #expect(Destination.graph.rawValue == "graph")
        #expect(Destination.timeline.rawValue == "timeline")
        #expect(Destination.knowledge.rawValue == "knowledge")
        #expect(Destination.review.rawValue == "review")
    }

    /// Every case renders a nonempty row (title + SF Symbol) and identifies
    /// by its token — an empty title/icon or a divergent `id` would render a
    /// dead or duplicate row, the unexercised-row bug class.
    @Test func everyCaseRendersARow() {
        for destination in Destination.allCases {
            #expect(!destination.title.isEmpty, "\(destination.rawValue) needs a title")
            #expect(!destination.systemImage.isEmpty, "\(destination.rawValue) needs an SF Symbol")
            #expect(destination.id == destination.rawValue,
                    "Identifiable id must equal the raw token (ForEach + tag identity)")
        }
    }

    /// Hashable is part of the selection contract: the row tag and the
    /// selection binding must agree on value equality for the active
    /// destination's row to highlight.
    @Test func tagsMatchSelectionEquality() {
        #expect(Destination.graph == Destination.graph)
        #expect(Destination.graph != Destination.timeline)
        #expect(Destination?.some(.graph) != Destination?.some(.timeline))
        #expect(Optional(Destination.graph) == Destination?.some(.graph))
    }

    /// M2.11 IA RESTRUCTURE: the sidebar is PURE VIEW NAVIGATION — the
    /// layout renders every destination exactly once (Library rows then
    /// Curation rows) and NOTHING ELSE: dataset selection is the toolbar
    /// dropdown + File ▸ Dataset, and no `sidebar.project.*` row can be
    /// constructed (the projects section is gone by construction; this
    /// pins the layout so a case added without a row — or a leftover
    /// project row — fails here, not in the UI test).
    @Test func sidebarLayoutIsPureViewNavigation() {
        #expect(SidebarLayout.libraryDestinations == [.graph, .timeline, .knowledge])
        #expect(SidebarLayout.curationDestinations == [.review])
        #expect(SidebarLayout.allDestinations == Destination.allCases,
                "every destination renders exactly one sidebar row, in order")
        #expect(Set(SidebarLayout.allDestinations).count == SidebarLayout.allDestinations.count,
                "no destination renders two rows")
    }
}
