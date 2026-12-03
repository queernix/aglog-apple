import Foundation

/// M2.11 SIDEBAR IA RESTRUCTURE (user-directed 2026-12-03: "we are currently
/// conflating dataset with views of the dataset, which is confusing" + the
/// user's availability addition): per-destination availability for the
/// SELECTED DATASET, computed as a pure value type so the greying rules are
/// unit-testable and the SwiftUI row stays dumb wiring.
///
/// The honest inputs are the FETCHED payload's counts (`nil` = no payload
/// yet — loading/failed fetches NEVER grey a row: the destination's own
/// state matrix carries those, FR-20, and a transient state must not read
/// as "unavailable"). What counts as unavailable per view:
/// - **Graph** — always available (the graph renders All Projects
///   unfiltered; it is the dataset-agnostic overview).
/// - **Review** — always available (the honest "in development" placeholder
///   is a real destination, spec §6.3; never greyed for data reasons).
/// - **Timeline** — needs ONE project (it shows a project's sessions;
///   All Projects has no timeline) and shows activities when fetched.
/// - **Knowledge** — same payload (the knowledge list IS the timeline
///   payload's knowledge set, spec §3.2 exposes no /knowledge endpoint):
///   needs one project and shows entries when fetched.
///
/// Unavailable rows REMAIN NAVIGABLE (the row greys + carries a notice
/// affordance; the FR-20 empty state at the destination is the
/// explanation's destination). The user's wording said "greyed with a
/// tooltip explaining why", not disabled — flipping the sidebar row to
/// `.disabled` is a one-line change if hard-disable is what they meant.
struct ViewAvailability: Equatable, Sendable {
    /// One destination's availability; the associated reason is the
    /// notice icon's tooltip/popover text.
    enum Status: Equatable, Sendable {
        case available
        case unavailable(reason: String)

        var isUnavailable: Bool {
            if case .unavailable = self { return true }
            return false
        }
    }

    let graph: Status
    let timeline: Status
    let knowledge: Status
    let review: Status

    /// Every view navigable (the payload-unaware state: loading, failed
    /// fetches, or a destination whose requirements are met).
    static let allAvailable = ViewAvailability(
        graph: .available,
        timeline: .available,
        knowledge: .available,
        review: .available
    )

    /// The greying rules, from the selected dataset's FETCHED payload.
    ///
    /// - Parameters:
    ///   - hasSelectedProject: `false` = All Projects (no single-project
    ///     dataset is selected).
    ///   - timelineActivityCount: the fetched payload's activity count;
    ///     `nil` = no payload fetched yet (don't grey on transient states).
    ///   - knowledgeEntryCount: the fetched payload's knowledge-entry
    ///     count; `nil` = no payload fetched yet.
    static func compute(
        hasSelectedProject: Bool,
        timelineActivityCount: Int?,
        knowledgeEntryCount: Int?
    ) -> ViewAvailability {
        let timeline: Status
        let knowledge: Status

        if !hasSelectedProject {
            timeline = .unavailable(
                reason: "The timeline shows one project's sessions — choose a project from the Dataset menu."
            )
            knowledge = .unavailable(
                reason: "Knowledge entries come from a project's sessions — choose a project from the Dataset menu."
            )
        } else {
            // A project is selected. `nil` counts = the payload hasn't
            // landed (loading/failed): the destination carries those
            // states itself — never grey on data we don't have.
            switch timelineActivityCount {
            case .none:
                timeline = .available
            case .some(0):
                timeline = .unavailable(
                    reason: "No activities in this project in the current time window."
                )
            case .some:
                timeline = .available
            }
            switch knowledgeEntryCount {
            case .none:
                knowledge = .available
            case .some(0):
                knowledge = .unavailable(reason: "No knowledge entries in this project.")
            case .some:
                knowledge = .available
            }
        }

        return ViewAvailability(
            graph: .available,
            timeline: timeline,
            knowledge: knowledge,
            review: .available
        )
    }

    /// Row lookup: the status the sidebar renders for a destination.
    func status(for destination: Destination) -> Status {
        switch destination {
        case .graph: graph
        case .timeline: timeline
        case .knowledge: knowledge
        case .review: review
        }
    }
}
