// glassprobe — the M2.9 inspector-overlap experiment, recreated 2026-12-07.
//
// THE CONVICTION THIS PROBE CHASES (aglog-apple, user hardware + att5 AX
// dump + UITests:1209): with the inspector presented, macOS 26 renders
// the trailing toolbar items INSIDE the inspector's x-range instead of
// narrowing the toolbar around the panel.
//
// MEASUREMENT: the panel is solid yellow; toolbar controls either sit
// LEFT of the yellow edge (correct reflow) or render ON/INSIDE the
// yellow (the overlap bug). Pixel evidence via screencapture — zero AX
// plumbing, no test bundle.
//
// VERDICTS SO FAR (macOS 26.6.2, VM, 2026-12-07):
//   baseline   (split view at window root, simple toolbar, no claim):
//              CORRECT — glyphs narrow left of the panel. The plain
//              WWDC23-10161 construction reflows on this OS build.
//   hidden     (ToolbarItem{...}.hidden() claim): CORRECT reflow, no
//              glyph rendered.
//   visible    (visible claim): CORRECT — claim glyph renders inside
//              the panel's own toolbar band (the instrument sees the
//              section mechanics).
//   vstack     (VStack{visible banner; core}): CORRECT — but the
//              panel drops below the banner (child-scoped, not
//              window-level).
//   inset      (safeAreaInset banner): CORRECT.
//   realapp    (VStack{EmptyView×3; core} + minWidth + contentMinSize
//              + defaultSize — the shipping root wrapper): CORRECT —
//              the root wrapper is exonerated.
//   realapp2   (realapp wrapper + FULL port of GraphView body shape,
//              real toolbar mix, real inspector content shape, real
//              .animation): OVERLAP REPRODUCED — Recenter/Toggle/search
//              render inside the yellow region.
//   nospacer   (realapp2 minus ToolbarSpacer+search field): STILL
//              OVERLAP — the spacer is not the culprit.
//   simplebar  (real body/inspector/animation + the SIMPLE toolbar):
//              STILL OVERLAP — the toolbar mix is not the culprit.
//   => the culprit is inside the three remaining deltas: the GraphView
//      BODY SHAPE, the INSPECTOR CONTENT SHAPE, or the .animation
//      modifier. This pass isolates each one alone:
//   t-anim     plain body + core inspector + .animation ONLY
//   t-body     real body shape ONLY
//   t-insp     real inspector shape ONLY

import SwiftUI

@main
struct GlassProbeApp: App {
    @State private var presented: Bool
    private let windowWidth: CGFloat

    init() {
        let args = ProcessInfo.processInfo.arguments
        func value(after flag: String, default def: String) -> String {
            guard let i = args.firstIndex(of: flag), args.count > i + 1 else { return def }
            return args[i + 1]
        }
        let treatment = value(after: "--treatment", default: "baseline")
        let open = value(after: "--open", default: "1")
        let width = Double(value(after: "--width", default: "1280")) ?? 1280
        UserDefaults.standard.set(treatment, forKey: "probe.treatment")
        _presented = State(initialValue: open == "1")
        windowWidth = CGFloat(width)
    }

    var body: some Scene {
        WindowGroup {
            ProbeRoot(presented: $presented)
                // WIDTH IS A CONTROLLED VARIABLE (the 2026-12-07 evening
                // bisect lesson: macOS restores window frames between
                // launches, and the overlap correlates with the toolbar
                // content NOT FITTING beside the panel — not with any
                // structural wrapper). A FIXED content frame makes the
                // window deterministic per launch; the width sweeps the
                // fit threshold.
                .frame(width: windowWidth, height: 600)
        }
        .windowResizability(.contentMinSize)
    }
}

struct ProbeRoot: View {
    @Binding var presented: Bool
    @AppStorage("probe.treatment") private var treatment: String = "baseline"

    var body: some View {
        switch treatment {
        case "realapp2", "nospacer", "simplebar", "t-anim", "t-body", "t-insp":
            // The shipping app's root wrapper for all bisect arms.
            VStack(spacing: 0) {
                EmptyView() // historyBanner (unpinned)
                EmptyView() // updatedNoticeBanner (nil)
                EmptyView() // exportBanner (idle)
                switch treatment {
                case "realapp2": bisectCore() // full port
                case "nospacer": bisectCore(spacer: false)
                case "simplebar": bisectCore() // simple toolbar is the default below
                case "t-anim": bisectCore(bodyShape: false, inspectorShape: false, spacer: false)
                case "t-body": bisectCore(inspectorShape: false, animation: false, spacer: false)
                case "t-struct": bisectCore(bodyShape: false, inspectorShape: false, animation: false, spacer: false)
                case "s-switchdetail": switchDetailCore(presented: $presented)
                case "b-plain": staticProbeWindow(presented: $presented, detail:
                    Text("DETAIL")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .toolbar { simpleToolbarItems })
                case "b-bg": staticProbeWindow(presented: $presented, detail:
                    Text("DETAIL")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .toolbar { simpleToolbarItems }
                        .background(GeometryReader { _ in Color.clear }))
                case "b-bgcolor": staticProbeWindow(presented: $presented, detail:
                    Text("DETAIL")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .toolbar { simpleToolbarItems }
                        .background(Color.clear))
                case "b-struct": staticProbeWindow(presented: $presented, detail:
                    PlainDetailContent()
                        .toolbar { simpleToolbarItems })
                default: bisectCore(bodyShape: false, animation: false, spacer: false) // t-insp
                }
            }
            .frame(minWidth: 1180)
        case "realapp":
            VStack(spacing: 0) {
                EmptyView()
                EmptyView()
                EmptyView()
                core
            }
            .frame(minWidth: 1180)
        case "vstack":
            VStack(spacing: 0) {
                probeBanner
                core
            }
        case "inset":
            core
                .safeAreaInset(edge: .top, spacing: 0) {
                    probeBanner
                }
        default:
            core
        }
    }

    private var probeBanner: some View {
        Text("BANNER")
            .font(.callout.bold())
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
            .background(Color.red.opacity(0.35))
    }

    /// The ORIGINAL probe core (baseline family): split view at window
    /// root, plain detail, simple trailing toolbar, the probe panel.
    private var core: some View {
        NavigationSplitView {
            List { Text("Sidebar") }
        } detail: {
            Text("DETAIL")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .toolbar {
                    ToolbarItemGroup(placement: .primaryAction) {
                        Button { presented.toggle() } label: {
                            Image(systemName: "sidebar.right")
                        }
                        .accessibilityIdentifier("probe.toggle")
                        Button {} label: {
                            Image(systemName: "line.3.horizontal.decrease.circle")
                        }
                        Button {} label: {
                            Image(systemName: "square.and.pencil")
                        }
                        Button {} label: {
                            Image(systemName: "arrow.clockwise")
                        }
                    }
                }
        }
        .inspector(isPresented: $presented) {
            VStack(spacing: 8) {
                Text("INSPECTOR")
                    .font(.title2.bold())
                    .foregroundStyle(.black)
                Text("treatment: \(treatment)")
                    .font(.caption.monospaced())
                    .foregroundStyle(.black.opacity(0.7))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.yellow.opacity(0.95))
            .inspectorColumnWidth(270)
            // The already-settled section-claim variants (hidden/visible
            // treatments route here; the bisect treatments never do).
            .toolbar {
                if treatment == "hidden" {
                    ToolbarItem(placement: .primaryAction) {
                        Image(systemName: "wrench.and.screwdriver")
                    }
                    .hidden()
                } else if treatment == "visible" {
                    ToolbarItem(placement: .primaryAction) {
                        Image(systemName: "wrench.and.screwdriver")
                    }
                }
            }
        }
    }

    /// The FULL PORT of the shipping app's construction, parametrized
    /// for the bisect. Defaults = the full realapp2 port; each bisect
    /// arm turns OFF deltas until the overlap disappears.
    ///
    ///   bodyShape      GraphView's ZStack/overlay/background body
    ///   inspectorShape the real panel content shape (header VStack +
    ///                  column width + background geometry probe)
    ///   animation      .animation(.smooth(duration: 0.22), value:)
    ///                  after .inspector (ContentView ~588)
    ///   spacer         ToolbarSpacer(.fixed) + the trailing search item
    ///                  (the real far-trailing toolbar tail)
    ///   simpleToolbar  true = the probe's simple four-button toolbar
    ///                  (default, matching simplebar); false = the real
    ///                  toolbar mix
    private func bisectCore(
        bodyShape: Bool = true,
        inspectorShape: Bool = true,
        animation: Bool = true,
        spacer: Bool = true,
        simpleToolbar: Bool = true
    ) -> some View {
        NavigationSplitView {
            List { Text("Sidebar") }
        } detail: {
            Group {
                if bodyShape {
                    // GraphView's body shape: ZStack{content; banners},
                    // .frame(max), .overlay(bottomTrailing).
                    ZStack(alignment: .top) {
                        Text("DETAIL")
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                        EmptyView() // GraphView's banners (empty state)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .overlay(alignment: .bottomTrailing) { EmptyView() } // zoomOverlay (hidden)
                } else {
                    Text("DETAIL")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .toolbar {
                if simpleToolbar {
                    ToolbarItemGroup(placement: .primaryAction) {
                        Button { presented.toggle() } label: {
                            Image(systemName: "sidebar.right")
                        }
                        .accessibilityIdentifier("probe.toggle")
                        Button {} label: { Image(systemName: "line.3.horizontal.decrease.circle") }
                        Button {} label: { Image(systemName: "square.and.pencil") }
                        Button {} label: { Image(systemName: "arrow.clockwise") }
                    }
                } else {
                    // ContentView's detail toolbar: the two .navigation items.
                    ToolbarItem(placement: .navigation) {
                        Menu("Dataset") { Button("All Projects") {} }
                    }
                    ToolbarItem(placement: .navigation) {
                        Button {} label: {
                            Label("History", systemImage: "clock.arrow.circlepath")
                        }
                    }
                    // graphToolbar: the filters group.
                    ToolbarItemGroup {
                        Picker("Time window", selection: .constant(0)) {
                            Text("7d").tag(0)
                            Text("30d").tag(1)
                        }
                        .pickerStyle(.segmented)
                        .frame(width: 232)
                        Menu {
                            Button("Select All") {}
                        } label: {
                            Label("Filter", systemImage: "line.3.horizontal.decrease.circle")
                        }
                        Menu {
                            Button("By actor") {}
                        } label: {
                            Label("Group", systemImage: "square.grid.2x2")
                        }
                    }
                    // graphToolbar: the view-actions group.
                    ToolbarItemGroup {
                        Button {} label: { Label("Recenter", systemImage: "scope") }
                            .accessibilityIdentifier("probe.recenter")
                        Button { presented.toggle() } label: {
                            Label("Toggle Inspector", systemImage: "sidebar.trailing")
                        }
                        .accessibilityIdentifier("probe.toggle")
                    }
                    // The Liquid Glass capsule split (macOS 26).
                    if spacer {
                        ToolbarSpacer(.fixed)
                        // The search field, far trailing, fixed 170pt.
                        ToolbarItem {
                            TextField("Search labels or ids", text: .constant(""))
                                .textFieldStyle(.automatic)
                                .frame(width: 170)
                                .accessibilityIdentifier("probe.search")
                        }
                    }
                }
            }
            // ContentView detail's geometry probe background (part of
            // the real detail construction — rides the bodyShape flag).
            .background(
                Group {
                    if bodyShape {
                        GeometryReader { geo in
                            Color.clear.onAppear {
                                print("detail frame", geo.frame(in: .global))
                            }
                        }
                    }
                }
            )
        }
        .inspector(isPresented: $presented) {
            if inspectorShape {
                // The real inspector content shape: header row VStack +
                // column width + background geometry probe.
                VStack(spacing: 0) {
                    HStack {
                        Spacer(minLength: 8)
                        Button {} label: {
                            Label("Show Inspector as Panel", systemImage: "rectangle.on.rectangle")
                        }
                        .padding(EdgeInsets(top: 6, leading: 12, bottom: 6, trailing: 12))
                    }
                    Text("INSPECTOR")
                        .font(.title2.bold())
                        .foregroundStyle(.black)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                }
                .background(Color.yellow.opacity(0.95))
                .inspectorColumnWidth(270)
                .background(
                    GeometryReader { _ in Color.clear }
                )
            } else {
                VStack(spacing: 8) {
                    Text("INSPECTOR")
                        .font(.title2.bold())
                        .foregroundStyle(.black)
                    Text("treatment: \(treatment)")
                        .font(.caption.monospaced())
                        .foregroundStyle(.black.opacity(0.7))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.yellow.opacity(0.95))
                .inspectorColumnWidth(270)
            }
        }
        // The real toggle transaction (ContentView ~588) — applied
        // conditionally via a modifier wrapper (a bare conditional
        // cannot appear in a modifier chain).
        .modifier(ConditionalAnimation(enabled: animation, presented: presented))
    }
}

/// Applies the real app's value-scoped toggle animation when enabled —
/// the one modifier the shipping app adds to the platform `.inspector`
/// construction.
private struct ConditionalAnimation: ViewModifier {
    let enabled: Bool
    let presented: Bool
    func body(content: Content) -> some View {
        if enabled {
            content.animation(.smooth(duration: 0.22), value: presented)
        } else {
            content
        }
    }
}

/// The real app's DESTINATION SWITCH theory (2026-12-07 bisect verdict:
/// t-struct — pure structure, no real features — still overlaps; the
/// structural element the real app DOES have is `detail` as a ViewBuilder
/// `switch` over destination, with the trailing toolbar items declared
/// INSIDE the switch's graph branch (GraphView) while DatasetMenu/History
/// are declared OUTSIDE it — matching att5, where only the
/// GraphView-declared items were caught inside the panel's x-range).
///
/// This arm ports EXACTLY that shape, with visually distinct glyph sets:
///   INSIDE-branch items: sidebar.trailing + scope (the real app's
///                        Toggle Inspector + Recenter)
///   OUTSIDE-switch items: funnel + square.and.pencil (standing in for
///                        DatasetMenu/History's placement class)
/// PREDICTION if the theory holds: outside items sit LEFT of the yellow
/// panel; inside-branch items render ON the yellow.
private enum ProbeDestination { case graph, timeline }

/// The `detail` switch as its own view — exactly how the real app
/// structures it (a ViewBuilder `switch` referenced as a value, with
/// modifiers chained on the reference). The INSIDE-branch toolbar items
/// ride the branch's content (GraphView's position); the OUTSIDE items
/// are chained on the switch reference (ContentView's position).
private struct SwitchDetailContent: View {
    let toggle: () -> Void

    var body: some View {
        switch ProbeDestination.graph {
        case .graph:
            // GraphView's position: the trailing items declared inside
            // the switch's branch, on the branch's content.
            Text("DETAIL")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .toolbar {
                    ToolbarItemGroup(placement: .primaryAction) {
                        Button { toggle() } label: {
                            Image(systemName: "sidebar.trailing")
                        }
                        .accessibilityIdentifier("probe.toggle")
                        Button {} label: { Image(systemName: "scope") }
                            .accessibilityIdentifier("probe.recenter")
                    }
                }
        case .timeline:
            Text("TIMELINE")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

private func switchDetailCore(presented: Binding<Bool>) -> some View {
    return NavigationSplitView {
        List { Text("Sidebar") }
    } detail: {
        SwitchDetailContent(toggle: { presented.wrappedValue.toggle() })
            // ContentView's position: items declared OUTSIDE the switch,
            // on the detail reference (like DatasetMenu/History on
            // `detail`), + the geometry-probe background.
            .toolbar {
                ToolbarItemGroup(placement: .primaryAction) {
                    Button {} label: { Image(systemName: "line.3.horizontal.decrease.circle") }
                        .accessibilityIdentifier("probe.filter")
                    Button {} label: { Image(systemName: "square.and.pencil") }
                        .accessibilityIdentifier("probe.edit")
                }
            }
            .background(GeometryReader { _ in Color.clear })
    }
    .inspector(isPresented: presented) {
        VStack(spacing: 8) {
            Text("INSPECTOR")
                .font(.title2.bold())
                .foregroundStyle(.black)
            Text("treatment: s-switchdetail")
                .font(.caption.monospaced())
                .foregroundStyle(.black.opacity(0.7))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.yellow.opacity(0.95))
        .inspectorColumnWidth(270)
    }
}

/// The b-* isolation arms: a FULLY STATIC window (no conditional
/// structure anywhere — the lesson of the t-struct bisect round), with
/// the detail view passed in pre-built by each arm. The harness itself
/// is controlled by b-plain (expected CORRECT — the same shape as the
/// verified-correct realapp arm).
private func staticProbeWindow(presented: Binding<Bool>, detail: some View) -> some View {
    return NavigationSplitView {
        List { Text("Sidebar") }
    } detail: {
        detail
    }
    .inspector(isPresented: presented) {
        VStack(spacing: 8) {
            Text("INSPECTOR")
                .font(.title2.bold())
                .foregroundStyle(.black)
            Text("treatment: b-arm")
                .font(.caption.monospaced())
                .foregroundStyle(.black.opacity(0.7))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.yellow.opacity(0.95))
        .inspectorColumnWidth(270)
    }
}

/// The simple four-button toolbar content shared by the b-* arms
/// (static ToolbarContent — no conditionals).
@ToolbarContentBuilder
private var simpleToolbarItems: some ToolbarContent {
    ToolbarItemGroup(placement: .primaryAction) {
        Button {} label: { Image(systemName: "line.3.horizontal.decrease.circle") }
            .accessibilityIdentifier("probe.filter")
        Button {} label: { Image(systemName: "square.and.pencil") }
            .accessibilityIdentifier("probe.edit")
        Button {} label: { Image(systemName: "scope") }
            .accessibilityIdentifier("probe.recenter")
        Button { } label: { Image(systemName: "sidebar.trailing") }
            .accessibilityIdentifier("probe.toggle")
    }
}

/// A plain detail content wrapped in its own View struct — isolates
/// whether the struct wrapper itself severs the toolbar's region
/// association (no switch, no background: just Text in a struct).
private struct PlainDetailContent: View {
    var body: some View {
        Text("DETAIL")
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
