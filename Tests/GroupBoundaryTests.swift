import Testing
import Foundation
import CoreGraphics
import SwiftUI
@testable import Aglog

/// M2.7 exploded-group visual binding — the hull value type: membership,
/// determinism (input-order independent, canonical traversal), graceful
/// degradation for small groups (2 members → capsule, 1 → circle, collinear
/// → the two extremes), and the padded/rounded boundary path the canvas
/// draws under the members.
@Suite("Exploded-group hull (GroupBoundary)")
struct GroupBoundaryTests {
    private let drawnPadding: CGFloat = GraphViewport.nodeRadius(at: 1) + 6 // what the canvas passes

    // MARK: - Membership + determinism

    @Test func hullMembershipAdmitsInteriorAndPadding() throws {
        let square = [
            CGPoint(x: 0, y: 0), CGPoint(x: 100, y: 0),
            CGPoint(x: 100, y: 100), CGPoint(x: 0, y: 100),
        ]
        let hull = try #require(GroupBoundary(points: square))
        #expect(hull.vertexCount == 4)
        // Interior points are members; far-outside points are not.
        #expect(hull.contains(CGPoint(x: 50, y: 50)))
        #expect(!hull.contains(CGPoint(x: 150, y: 50)))
        // The drawn boundary sits `padding` OUTSIDE the raw hull: points
        // just outside are inside the padded region; far outside are not.
        #expect(hull.contains(CGPoint(x: 104, y: 50), padding: 8))
        #expect(!hull.contains(CGPoint(x: 120, y: 50), padding: 8))
    }

    @Test func hullIsDeterministicRegardlessOfInputOrder() throws {
        let square = [
            CGPoint(x: 0, y: 0), CGPoint(x: 100, y: 0),
            CGPoint(x: 100, y: 100), CGPoint(x: 0, y: 100),
            CGPoint(x: 50, y: 50),   // interior — never a vertex
            CGPoint(x: 50, y: 0),    // ON an edge — collinear, dropped
        ]
        let hull = try #require(GroupBoundary(points: square))
        #expect(hull.vertexCount == 4, "interior + collinear points drop")
        for permutation in [square, square.reversed(), square.shuffled(), square.shuffled()] {
            #expect(GroupBoundary(points: permutation) == hull, "canonical: input order never matters")
        }
    }

    // MARK: - Graceful small groups (the user's "only a few nodes" case)

    @Test func twoMembersDegradeToACapsule() throws {
        let capsule = try #require(GroupBoundary(points: [CGPoint(x: 0, y: 0), CGPoint(x: 100, y: 0)]))
        #expect(capsule.vertexCount == 2)
        // The padded capsule covers the members and their sides.
        #expect(capsule.contains(CGPoint(x: 50, y: 0), padding: drawnPadding))
        #expect(capsule.contains(CGPoint(x: 50, y: 8), padding: drawnPadding))
        #expect(!capsule.contains(CGPoint(x: 50, y: 40), padding: drawnPadding))
        // And its path is a real fillable shape that covers the members.
        let path = capsule.path(padding: drawnPadding, cornerRadius: drawnPadding / 2)
        #expect(!path.isEmpty)
        #expect(path.contains(CGPoint(x: 50, y: 0)))
        #expect(path.contains(CGPoint(x: 50, y: 8)))
    }

    @Test func oneMemberDegradesToACircle() throws {
        let circle = try #require(GroupBoundary(points: [CGPoint(x: 200, y: 200)]))
        #expect(circle.vertexCount == 1)
        #expect(circle.contains(CGPoint(x: 200, y: 200), padding: drawnPadding))
        #expect(circle.contains(CGPoint(x: 205, y: 200), padding: drawnPadding))
        #expect(!circle.contains(CGPoint(x: 240, y: 200), padding: drawnPadding))
        let path = circle.path(padding: drawnPadding, cornerRadius: drawnPadding / 2)
        #expect(path.contains(CGPoint(x: 200, y: 200)))
    }

    @Test func collinearMembersDegradeToTheTwoExtremes() throws {
        let line = try #require(GroupBoundary(points: [
            CGPoint(x: 0, y: 0), CGPoint(x: 50, y: 0), CGPoint(x: 100, y: 0),
        ]))
        #expect(line.vertexCount == 2, "collinear members: the extremes bound a capsule")
        #expect(line.contains(CGPoint(x: 50, y: 0), padding: 5))
        #expect(!line.contains(CGPoint(x: 50, y: 20), padding: 5))
    }

    @Test func duplicateMembersCollapseGracefully() throws {
        let dot = try #require(GroupBoundary(points: [
            CGPoint(x: 50, y: 50), CGPoint(x: 50, y: 50), CGPoint(x: 50, y: 50),
        ]))
        #expect(dot.vertexCount <= 2)
        #expect(dot.contains(CGPoint(x: 50, y: 50), padding: drawnPadding))
        #expect(!dot.contains(CGPoint(x: 90, y: 90), padding: drawnPadding))
    }

    // MARK: - The drawn boundary (padding + soft corners)

    @Test func paddedPathCoversEveryMemberAndStaysOutsideThem() throws {
        let triangle = try #require(GroupBoundary(points: [
            CGPoint(x: 0, y: 0), CGPoint(x: 120, y: 10), CGPoint(x: 60, y: 90),
        ]))
        let path = triangle.path(padding: drawnPadding, cornerRadius: drawnPadding / 2)
        #expect(!path.isEmpty)
        // Every member center is inside the drawn boundary (the padding is the
        // drawn node radius + margin — the boundary never swallows a node).
        for vertex in triangle.vertices {
            #expect(path.contains(vertex), "member at \(vertex) outside its own boundary")
        }
        // The boundary is bigger than the raw hull: a point `padding` outside
        // an edge is covered.
        let edgeOutside = CGPoint(x: 60, y: -8) // above the top edge, within padding
        #expect(path.contains(edgeOutside))
    }

    @Test func transformedHullCarriesTheSameShape() throws {
        let square = [
            CGPoint(x: 0, y: 0), CGPoint(x: 100, y: 0),
            CGPoint(x: 100, y: 100), CGPoint(x: 0, y: 100),
        ]
        let hull = try #require(GroupBoundary(points: square))
        let scaled = hull.transformed { CGPoint(x: $0.x * 2 + 10, y: $0.y * 2 + 10) }
        #expect(scaled.vertexCount == hull.vertexCount)
        #expect(scaled.contains(CGPoint(x: 110, y: 110)), "the mapped midpoint maps too")
    }
}
