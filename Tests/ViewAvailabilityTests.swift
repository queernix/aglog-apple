import Testing
@testable import Aglog

/// M2.11 sidebar IA restructure gates (the dataset/views separation).
///
/// Two value types carry the new rules and are pinned here:
/// - `ViewAvailability` — the per-view greying computation from the FETCHED
///   payload for the selected dataset (the user's addition: "views not
///   available for the selected project render greyed with a tooltip /
///   clickable notice icon explaining why").
/// - `DatasetMenuState` — the toolbar dropdown's disable-honestly rules
///   (disconnected / loading / failed / empty / populated).
@Suite("View availability (M2.11 greying)")
struct ViewAvailabilityTests {
    // MARK: - No project selected (All Projects)

    @Test func allProjectsGreysTimelineAndKnowledgeWithGuidance() {
        let availability = ViewAvailability.compute(
            hasSelectedProject: false,
            timelineActivityCount: nil,
            knowledgeEntryCount: nil
        )
        #expect(availability.graph == .available)
        #expect(availability.review == .available)

        // Timeline: the reason must say WHY (one project at a time) and
        // point at the dataset affordance (the toolbar dropdown / menu).
        guard case .unavailable(let reason) = availability.timeline else {
            Issue.record("Timeline must be unavailable with no project selected")
            return
        }
        #expect(reason.contains("one project"))
        #expect(reason.contains("Dataset"))

        guard case .unavailable(let knowledgeReason) = availability.knowledge else {
            Issue.record("Knowledge must be unavailable with no project selected")
            return
        }
        #expect(knowledgeReason.contains("Dataset"))
    }

    // MARK: - Fetched payload cases (a project IS selected)

    @Test func populatedPayloadWithKnowledgeIsFullyAvailable() {
        let availability = ViewAvailability.compute(
            hasSelectedProject: true,
            timelineActivityCount: 12,
            knowledgeEntryCount: 3
        )
        #expect(availability.status(for: .graph) == .available)
        #expect(availability.status(for: .timeline) == .available)
        #expect(availability.status(for: .knowledge) == .available)
        #expect(availability.status(for: .review) == .available)
    }

    @Test func zeroActivitiesGreysTimelineWithHonestReason() {
        let availability = ViewAvailability.compute(
            hasSelectedProject: true,
            timelineActivityCount: 0,
            knowledgeEntryCount: 0
        )
        guard case .unavailable(let reason) = availability.status(for: .timeline) else {
            Issue.record("Timeline must be greyed for a fetched project with zero activities")
            return
        }
        #expect(reason.contains("No activities"))
    }

    @Test func zeroKnowledgeGreysKnowledgeWithTheUsersWording() {
        // The user's example verbatim: "No knowledge entries in this
        // project" — the notice tooltip's exact text.
        let availability = ViewAvailability.compute(
            hasSelectedProject: true,
            timelineActivityCount: 8,
            knowledgeEntryCount: 0
        )
        #expect(availability.status(for: .timeline) == .available)
        guard case .unavailable(let reason) = availability.status(for: .knowledge) else {
            Issue.record("Knowledge must be greyed for a fetched project with zero entries")
            return
        }
        #expect(reason == "No knowledge entries in this project.")
    }

    @Test func payloadNotYetFetchedNeverGreys() {
        // `nil` counts = loading / failed / not-yet-arrived: the
        // destination's own state matrix (FR-20) carries those — a
        // transient state must never read as "unavailable" in the sidebar.
        let availability = ViewAvailability.compute(
            hasSelectedProject: true,
            timelineActivityCount: nil,
            knowledgeEntryCount: nil
        )
        #expect(availability == .allAvailable)
    }

    // MARK: - Notice copy pinned VERBATIM (the truncation regression gate)

    /// Every surface that shows a notice (the `.help` tooltip, the click
    /// popover, the accessibility label) renders `ViewAvailability`'s
    /// reason string VERBATIM — the sidebar never shortens it. This pins
    /// the FULL expected text per state so no copy change (or accidental
    /// truncation before display) can land silently; the truncation the
    /// user reported (2026-12-03) was layout-side, and this keeps the
    /// string side honest.
    @Test func noticeMessagesAreTheFullExpectedStringsForEveryState() {
        // All Projects (no dataset selected): both reasons guide to the
        // Dataset menu, naming what each view shows.
        let allProjects = ViewAvailability.compute(
            hasSelectedProject: false,
            timelineActivityCount: nil,
            knowledgeEntryCount: nil
        )
        #expect(
            allProjects.timeline
                == .unavailable(
                    reason: "The timeline shows one project's sessions — choose a project from the Dataset menu."
                )
        )
        #expect(
            allProjects.knowledge
                == .unavailable(
                    reason: "Knowledge entries come from a project's sessions — choose a project from the Dataset menu."
                )
        )

        // A fetched project with no data: the honest per-view reasons.
        let emptyProject = ViewAvailability.compute(
            hasSelectedProject: true,
            timelineActivityCount: 0,
            knowledgeEntryCount: 0
        )
        #expect(
            emptyProject.timeline
                == .unavailable(reason: "No activities in this project in the current time window.")
        )
        #expect(
            emptyProject.knowledge
                == .unavailable(reason: "No knowledge entries in this project.")
        )
    }

    // MARK: - Status plumbing

    @Test func statusLookupCoversEveryDestination() {
        let greyed = ViewAvailability.compute(
            hasSelectedProject: false,
            timelineActivityCount: nil,
            knowledgeEntryCount: nil
        )
        for destination in Destination.allCases {
            // Every case resolves (a missing branch would crash a sidebar
            // render); graph + review stay available regardless of dataset.
            switch destination {
            case .graph, .review:
                #expect(greyed.status(for: destination) == .available)
            default:
                #expect(greyed.status(for: destination).isUnavailable)
            }
        }
    }

    @Test func isUnavailableFlagMatchesShape() {
        #expect(ViewAvailability.Status.available.isUnavailable == false)
        #expect(ViewAvailability.Status.unavailable(reason: "why").isUnavailable == true)
    }
}

@Suite("Dataset dropdown honesty (M2.11)")
struct DatasetMenuStateTests {
    @Test func disconnectedDisablesWithGuidance() {
        let state = DatasetMenuState.compute(projectsState: .disconnected)
        #expect(state.isEnabled == false)
        #expect(state.helpText.contains("server"))
    }

    @Test func loadingDisables() {
        let state = DatasetMenuState.compute(projectsState: .loading)
        #expect(state.isEnabled == false)
        #expect(state.helpText.contains("Loading"))
    }

    @Test func failedDisablesWithoutLosingTheReason() {
        let state = DatasetMenuState.compute(projectsState: .failed)
        #expect(state.isEnabled == false)
        #expect(state.helpText.contains("Couldn't load projects"))
    }

    @Test func emptyDisablesWithFirstRunCopy() {
        let state = DatasetMenuState.compute(projectsState: .empty)
        #expect(state.isEnabled == false)
        #expect(state.helpText.contains("No projects yet"))
    }

    @Test func populatedEnablesAndPointsAtTheViews() {
        let state = DatasetMenuState.compute(projectsState: .populated)
        #expect(state.isEnabled == true)
        #expect(state.helpText.contains("dataset"))
    }

    @Test func everyStateCarriesHelpText() {
        // The dropdown is visible-but-greyed, never vanishing — every
        // state needs a nonempty tooltip (the honest explanation).
        for phase in [
            DatasetMenuState.ProjectsState.disconnected,
            .loading,
            .failed,
            .empty,
            .populated,
        ] {
            let state = DatasetMenuState.compute(projectsState: phase)
            #expect(!state.helpText.isEmpty, "\(phase) needs a help text")
        }
    }
}
