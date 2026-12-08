import Testing
import Foundation
import CoreGraphics
@testable import Aglog

/// FR-11 "Show in Graph" — the anchored reveal: scope set, load, select,
/// recenter, inspector, and the All-Projects fallback when the node is
/// absent from the project-scoped payload.
@MainActor
@Suite("GraphModel anchored reveal (FR-11)")
struct GraphRevealTests {
    @MainActor
    final class RevealService: AglogServicing {
        struct GraphCall {
            let days: Int?
            let project: String?
            let ref: String?
        }

        let projectGraph: GraphPayload
        let allGraph: GraphPayload
        private(set) var graphCalls: [GraphCall] = []

        init(projectGraph: GraphPayload, allGraph: GraphPayload) {
            self.projectGraph = projectGraph
            self.allGraph = allGraph
        }

        func graph(days: Int?, project: String?, ref: String?) async throws -> GraphPayload {
            graphCalls.append(GraphCall(days: days, project: project, ref: ref))
            return project == nil ? allGraph : projectGraph
        }

        func meta() async throws -> Meta { try Fixtures.decode(Meta.self, from: "meta.json") }
        func revisions(limit: Int?) async throws -> [RevisionInfo] { [] }
        func document(id: String, ref: String?) async throws -> AglogDocument {
            try JSONDecoder().decode(AglogDocument.self, from: try await rawDocument(id: id, ref: ref))
        }
        func rawDocument(id: String, ref: String?) async throws -> Data {
            Data(#"{"@id": "\#(id)", "@type": "Concept", "label": "stub"}"#.utf8)
        }
        func projects(ref: String?) async throws -> [ProjectSummary] { [] }
        func fetchKnowledge(project: String?, concept: String?, actor: String?, days: Int?, q: String?, ref: String?) async throws -> [KnowledgeEntry] {
            try Fixtures.decode([KnowledgeEntry].self, from: "knowledge.json")
        }
        func timeline(project: String, days: Int?, ref: String?) async throws -> Timeline {
            try Fixtures.decode(Timeline.self, from: "timeline.json")
        }
        func workstream(project: String, days: Int?, ref: String?) async throws -> Data { Data() }
        func review(days: Int?, ref: String?) async throws -> ReviewReport {
            try Fixtures.decode(ReviewReport.self, from: "review.json")
        }
        func cluster(k: Int?) async throws -> ClusterResponse {
            try Fixtures.decode(ClusterResponse.self, from: "cluster.json")
        }
        func link(_ request: LinkRequest) async throws -> LinkResponse {
            LinkResponse(result: .linked)
        }
    }

    private static func node(_ id: String, _ type: String, _ label: String) -> GraphNode {
        let json = #"{"id": "\#(id)", "type": "\#(type)", "label": "\#(label)"}"#
        return try! JSONDecoder().decode(GraphNode.self, from: Data(json.utf8))
    }

    /// Project-scoped payload deliberately has NO Concept/sacct (the
    /// fallback case); the All-Projects payload does.
    private static func makeService() -> RevealService {
        let projectGraph = GraphPayload(
            nodes: [
                node("Project/xdmod", "Project", "xdmod"),
                node("Session/s1", "Session", "s1"),
                node("Activity/a2", "Activity", "built csv export"),
                node("Knowledge/k2", "Knowledge", "sacct Elapsed counts wall-clock seconds"),
            ],
            links: [
                GraphLink(source: "Session/s1", target: "Project/xdmod", rel: .project),
                GraphLink(source: "Activity/a2", target: "Session/s1", rel: .session),
                GraphLink(source: "Knowledge/k2", target: "Activity/a2", rel: .discoveredIn),
            ]
        )
        let allGraph = GraphPayload(
            nodes: [
                node("Project/xdmod", "Project", "xdmod"),
                node("Activity/a2", "Activity", "built csv export"),
                node("Knowledge/k2", "Knowledge", "sacct Elapsed counts wall-clock seconds"),
                node("Concept/sacct", "Concept", "sacct"),
            ],
            links: [
                GraphLink(source: "Knowledge/k2", target: "Concept/sacct", rel: .about),
            ]
        )
        return RevealService(projectGraph: projectGraph, allGraph: allGraph)
    }

    private static func makeModel(_ service: RevealService) -> GraphModel {
        let model = GraphModel(service: { service })
        // Large canvas: recentering never hits the pan clamp, so the
        // selected node lands exactly at the viewport center.
        model.canvasSize = CGSize(width: 4000, height: 4000)
        return model
    }

    @Test func projectScopedNodeSetsScopeLoadsSelectsRecentersAndOpensInspector() async throws {
        let service = Self.makeService()
        let model = Self.makeModel(service)
        await model.load()
        let viewportBefore = model.viewport

        await model.reveal(id: "Knowledge/k2", projectID: "Project/xdmod")

        #expect(service.graphCalls.map(\.project) == [nil, "Project/xdmod"])
        #expect(model.projectID == "Project/xdmod")
        #expect(model.selection == "Knowledge/k2")
        #expect(model.inspectorPresented)
        #expect(model.viewport != viewportBefore, "the reveal must move the viewport")
        let target = try #require(model.recenterTarget(forSelection: "Knowledge/k2"))
        let screen = model.viewport.toView(target)
        #expect(abs(screen.x - 2000) < 0.5, "the node is centered at the current zoom")
        #expect(abs(screen.y - 2000) < 0.5)
        #expect(abs(model.viewport.scale - viewportBefore.scale) < 1e-12,
                "anchored reveal recenters; it never changes zoom")
    }

    @Test func conceptAbsentFromProjectFallsBackToAllProjects() async throws {
        let service = Self.makeService()
        let model = Self.makeModel(service)
        await model.load()

        await model.reveal(id: "Concept/sacct", projectID: "Project/xdmod")

        // Project scope first, then the honest All-Projects fallback.
        #expect(service.graphCalls.map(\.project) == [nil, "Project/xdmod", nil])
        #expect(model.projectID == nil)
        #expect(model.selection == "Concept/sacct")
        #expect(model.inspectorPresented)
        let target = try #require(model.recenterTarget(forSelection: "Concept/sacct"))
        let screen = model.viewport.toView(target)
        #expect(abs(screen.x - 2000) < 0.5)
        #expect(abs(screen.y - 2000) < 0.5)
    }

    @Test func globalNodeRevealStartsInAllProjects() async throws {
        let service = Self.makeService()
        let model = Self.makeModel(service)
        await model.load()

        await model.reveal(id: "Concept/sacct", projectID: nil)

        #expect(service.graphCalls.map(\.project) == [nil, nil])
        #expect(model.projectID == nil)
        #expect(model.selection == "Concept/sacct")
    }

    @Test func inspectAlsoRecentersTheSelection() async throws {
        let service = Self.makeService()
        let model = Self.makeModel(service)
        await model.load()
        let before = model.viewport
        model.inspect("Knowledge/k2")
        #expect(model.selection == "Knowledge/k2")
        #expect(model.inspectorPresented)
        #expect(model.viewport != before, "the old inspect path must not leave the node off-screen")
    }
}