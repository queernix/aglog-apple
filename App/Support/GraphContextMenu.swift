import Foundation

/// M2.7 context menus (USER-DIRECTED 2026-12-02: "the context menu should also
/// be taken advantage of"): the secondary-click TARGET, resolved by hit-testing
/// where the right-click landed.
enum GraphContextTarget: Equatable, Hashable, Sendable {
    /// A rendered node (wire node or exploded-group member).
    case node(id: String)
    /// A group super-node.
    case group(id: String)
    /// Empty canvas (no node under the cursor).
    case canvas
}

/// One secondary-click action: what it is, how it's titled (titles state the
/// CURRENT toggle state, e.g. "Collapse Group" while exploded), and whether
/// it's enabled. Pure value — the menu construction in the view is a thin
/// mapping over this list.
struct GraphContextAction: Equatable, Hashable, Sendable, Identifiable {
    enum Kind: Equatable, Hashable, Sendable {
        /// Select the node and present the study surface — the SAME path the
        /// popover's "Open in Inspector" escalation drives (M2.6 Tier 2).
        case inspect
        /// Select the node and open the Tier-3 inspector panel (M2.6).
        case inspectInPanel
        case copyID
        /// Copy the verbatim `/doc` payload bytes (the FR-21 mechanism the
        /// inspector's Copy JSON uses).
        case copyJSON
        /// Recenter on this node at the current zoom.
        case recenterHere
        /// Explode ⇄ collapse the group (title reflects the current state).
        case toggleExplode
        /// Select the super-node's representative member (the click path).
        case inspectRepresentative
        case copyGroupID
        case fitToView
        case recenter
        case setGrouping(GroupByMode)
        case selectAllTypes
        case deselectAllTypes
        /// Open the Tier-3 pop-out inspector panel (M2.6).
        case showInspectorPanel
    }

    let kind: Kind
    let title: String
    let isEnabled: Bool

    var id: String { "\(kind)|\(title)|\(isEnabled)" }
}

/// M2.7: which actions exist and are enabled, per target + app state. Every
/// action routes through an EXISTING model function (selection, copy
/// mechanism, explode/collapse, viewport commands, filters, grouping) — this
/// model invents no new state paths. `payloadLoaded: false` disables
/// everything (the affordance stays visible-honest rather than vanishing).
enum GraphContextMenu {
    static func actions(
        target: GraphContextTarget,
        payloadLoaded: Bool,
        isGroupExploded: Bool = false
    ) -> [GraphContextAction] {
        switch target {
        case .node:
            return [
                GraphContextAction(kind: .inspect, title: "Inspect", isEnabled: payloadLoaded),
                GraphContextAction(kind: .inspectInPanel, title: "Inspect in Panel", isEnabled: payloadLoaded),
                GraphContextAction(kind: .copyID, title: "Copy ID", isEnabled: payloadLoaded),
                GraphContextAction(kind: .copyJSON, title: "Copy JSON", isEnabled: payloadLoaded),
                GraphContextAction(kind: .recenterHere, title: "Recenter Here", isEnabled: payloadLoaded),
            ]
        case .group:
            return [
                GraphContextAction(
                    kind: .toggleExplode,
                    title: isGroupExploded ? "Collapse Group" : "Explode Group",
                    isEnabled: payloadLoaded
                ),
                GraphContextAction(kind: .inspectRepresentative, title: "Inspect Representative", isEnabled: payloadLoaded),
                GraphContextAction(kind: .copyGroupID, title: "Copy Group ID", isEnabled: payloadLoaded),
            ]
        case .canvas:
            var actions: [GraphContextAction] = [
                GraphContextAction(kind: .fitToView, title: "Fit to View", isEnabled: payloadLoaded),
                GraphContextAction(kind: .recenter, title: "Recenter", isEnabled: payloadLoaded),
                GraphContextAction(kind: .showInspectorPanel, title: "Show Inspector as Panel", isEnabled: payloadLoaded),
            ]
            for mode in [GroupByMode.none, .project, .session, .kind, .semantic] {
                actions.append(GraphContextAction(kind: .setGrouping(mode), title: mode.rawValue, isEnabled: payloadLoaded))
            }
            actions.append(GraphContextAction(kind: .selectAllTypes, title: "Select All Types", isEnabled: payloadLoaded))
            actions.append(GraphContextAction(kind: .deselectAllTypes, title: "Deselect All Types", isEnabled: payloadLoaded))
            return actions
        }
    }
}
