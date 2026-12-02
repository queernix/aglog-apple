import SwiftUI

/// Frame-only trace tag (no accessibility identifier): reports the tagged
/// region's global frame to the evidence trace on every change (deduped in
/// `AglogTrace.frame` — only CHANGES land).
///
/// Shared by the M2.9 canvas/toolbar tags (GraphView) and the M2.6
/// quick-look evidence pair: `quicklook.anchor` (the popover's 2×2 anchor —
/// the node's on-screen rect) and `quicklook.popover` (the popover content's
/// global rect). Together the two lines are the user's one-line grep for
/// "the popover spawns AT the node, not from the top of the window".
struct TraceFrame: ViewModifier {
    let id: String
    func body(content: Content) -> some View {
        content
            .background(
                GeometryReader { geo in
                    Color.clear
                        .onAppear { AglogTrace.frame(id, geo.frame(in: .global)) }
                        .onChange(of: geo.frame(in: .global)) { _, rect in
                            AglogTrace.frame(id, rect)
                        }
                }
            )
    }
}
