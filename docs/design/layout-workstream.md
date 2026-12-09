# 2026-12-03 — ADVISORY DESIGN PASS: manual-layout + force-model workstream

Advisory only — no repo commits, no app code changes. This document designs the five
POST-REBOOT CONSIDERATIONS items (plan `2026-11-30_104919-agent-activity-graph.md`, §POST-REBOOT
CONSIDERATIONS): gravity-weighted layout, elastic drag-with-neighborhood, multi-select, selectable
orientation bias, sequential edge navigation. Every mechanism below was designed against the ACTUAL
source, not memory: `ForceLayout.swift`, `GroupedArrangement.swift`, `DistributionMethod.swift`,
`GraphModel.swift`, `GraphView.swift`, `GraphEventCatcher.swift`, `PanSession.swift`,
`GraphViewport.swift`, `AglogTrace.swift`, `AppConfig.swift`, `AglogApp.swift`, `ContentView.swift`
(refresh path), `UITests/AglogUITests.swift`, `Models.swift`. The honesty ledger (§9) lists what
could NOT be verified from source.

---

## 0. Verified ground truth (what the design builds on)

Facts read from the code, with consequences for this workstream:

1. **Rendering is one `Canvas`; nodes are not views.** `GraphView.canvasBody` draws every node/edge
   as `Path` fill/stroke in a single `Canvas`; hit-testing is the view's own `hitTest(location:slop:)`
   over `displayPositions`. **Consequence:** marquee/multi-select must be a gesture + Canvas-draw
   feature (a marquee rect drawn in the same Canvas pass, membership = pure rect-vs-position math),
   never per-node SwiftUI views. The only per-node views are `accessibilityChildren` buttons driving
   Tier-1 quick-look (NFR-4b) — those stay untouched.
2. **Drag classification latches once per gesture** (`dragGesture.onChanged`: hit on a node's drawn
   body → node drag, else `panSession.begin`). Plain-drag PANS on empty canvas — the recorded
   tension is real. **Consequence:** the marquee must be distinguishable AT CLASSIFY TIME, which
   requires modifier state SwiftUI gestures do not expose (see §4.2).
3. **SwiftUI gestures carry no modifier flags.** `DragGesture.Value` and `SpatialTapGesture.Value`
   expose location/translation only. The existing `GraphEventCatcher` (app-local `NSEvent` monitors:
   scrollWheel, rightMouseDown) is the established pattern for exactly this class of wiring.
   **Consequence:** ⌘+click and ⇧+drag need a catcher extension (a `flagsChanged` monitor
   maintaining live modifier state, sampled at classify/tap time) — or mode toggles.
4. **`drag_node` already exists** as a trace event (`ev=drag_node id= ptr= target=`, one per event,
   emitted in `dragGesture.onChanged`). The task framing listed it as new — it is not. This design
   EXTENDS it (§2.4/§4.4), it does not invent it.
5. **Positions have a three-store precedence chain** (`GraphModel.position(of:)`):
   `dragPositions` (live/session drags) → `explodedPositions` (member rings) → `layoutPositions`
   (the distribution output). `moveNode` writes `dragPositions` only; nothing persists anywhere.
6. **The M2.12 refresh path** (`AppModel` poll → `revision_change` → `ContentView.refreshActiveView`
   → `GraphModel.refreshInPlace(source:)` → `fetch(preservingPhase:true, fillSource:)` → `runLayout`
   → `fillVisibleViewport`) **replaces `layoutPositions` wholesale and then RESCALES both
   `layoutPositions` AND `dragPositions`** by the uniform cover-scale (`dragPositions.mapValues(transform)`).
   **Consequence:** today's session drags survive a refresh only in rescaled form; a pinned-positions
   map must be inserted at this seam with deliberate rescale-vs-verbatim semantics (§2.3).
7. **The fill-view rule is positional, not viewportal:** `fillVisibleViewport` transforms POSITIONS to
   cover the visible rect; the `GraphViewport` value is never touched on grouping/refresh epochs
   (only ⌘0 Fit / once-per-picture initial fit / explicit Recenter mutate it, each with its own
   `viewport src=` trace tag). **Consequence:** every item here operates on positions or selection
   state and leaves `model.viewport` alone by construction; the one exception (traversal stepping,
   §6.3) must be argued explicitly.
8. **Grouped bands are mass-blind — verified.** `GroupedArrangement.arrange` sizes each class band's
   annulus by NODE COUNT (`bandBounds` uses `classOf[c]!.count` × `bandAreaPerNodeScale`), ranks
   within bands by force-radius order, and relaxes separation uniformly. The underlying `ForceLayout`
   on the aggregated graph does weight by AGGREGATED degree (`weight = 1 + 0.5·ln(1+degree)`,
   spring length `k·√(w·w)` capped at 2.5k, hub ring init), but a super-node's aggregated degree counts
   only inter-group display edges — NOT its member count — and Strict Bands then discards all of the
   force result except bearings and radius ranks. **Consequence:** the user's "gravity" ask lands
   almost entirely in the arrangement pass, not the force pass (§1).
9. **`GraphNode` carries only `id`/`type`/`label`** (verified in `Models.swift`). There is NO
   content-size field on the wire. **Consequence:** "nodes with more edges OR CONTENT have a higher
   gravity" has no client-side content signal today; the honest mass is degree (+ member count for
   super-nodes). A content-bearing field is a SERVER SPEC CHANGE, out of this advisory's scope
   (§8 Q1).
10. **Trace grammar:** one line `aglog seq= t= launch= ev=<name> key=value …` with `pt/sz/rect/num/vp`
    formatters; the event registry lives in `AglogTrace`'s header doc. UITests parse with
    single-token `key=` field scans (`field(_:in:)`), so every new field must be whitespace-free.
11. **XCUI synthesis facts (verified in `AglogUITests.swift`):** the default window is 1280×800
    (`AglogApp.swift` `.defaultSize`); synthesized drags land on the canvas via
    `press(forDuration:thenDragTo:withVelocity:)` and are gate-read from the trace; toolbar buttons
    are clicked with `.click()` in some tests and `press(forDuration: 0.3)` ("PROBE: held press vs
    instant click") where instant clicks proved unreliable; menus are opened via the verified-open
    `openMenuBarMenu` retry helper; the trace is the shared contract via `-trace-path`.
    **Consequence:** anything driven by held keyboard modifiers during a synthesized drag is NOT
    directly synthesizable (`press(forDuration:thenDragTo:)` has no modifier parameter) — this is a
    first-order input to the gesture-vs-mode decisions (§4.2, §8 Q3).
12. **Aspect-native output already exists**: `GroupedArrangement.arrange(aspect:)` anisotropically
    STRETCHES the larger axis only (both factors ≥ 1 — no pairwise separation ever shrinks; the 24pt
    gate holds by construction), fed by `runLayout` from `canvasSize` w/h, clamped to aspect
    [0.25, 4]. **Consequence:** orientation bias (§5) generalizes a PROVEN mechanism rather than
    inventing force-damping.

---

## 1. Item 1 — Gravity-weighted layout (mass-based arrangement)

**The recorded ask (verbatim):** "the clustering is still not quite right. There's a lot of jumble
and overlap and the added distribution options basically just bring back prior bad behavior. Maybe
we should consider something like gravity, were nodes with more edges or content have a higher
gravity and the weight of their edges to other nodes is a factor in their distance". Test case: the
7-mega-hub graph (degree 47/40/27/25/25/23/22).

**Framing from source:** this is a MASS MODEL layered on arrangement. "Force Only" gestures at it
(degree-weighted FR) and the user has already rejected it ("prior bad behavior") — so the design
must NOT route through the raw force output. The mass-blind spot is the band pass (ground truth #8).

### 1.1 Mass function (candidates, all deterministic pure math)

Let `d(v)` = display-graph degree, `m_count(v)` = super-node member count (1 for individuals).

- **M-A (degree log — the existing ForceLayout shape):** `mass(v) = 1 + g·ln(1 + d(v))`, `g = 0.5`.
  Already proven in the ungrouped path; hubs reach ~2.9× base. Fails the user's ask in one way: a
  folded 30-member super-node with 4 inter-group edges reads mass ≈ 2 — the "content" half is absent.
- **M-B (degree + membership):** `mass(v) = 1 + g·ln(1 + d(v)) + c·ln(1 + m_count(v))`, `g = 0.5`,
  `c = 0.35` (recommended default). In grouped mode the super-node IS the content concentration; the
  member term makes big groups heavy without exploding their radius (member count 30 → +1.2×).
- **M-C (raw degree):** `mass = d(v)` — rejected: the 47-hub would dominate band geometry 47:1 and
  re-create the hairball inside class 0.

Recommended: **M-B**. All constants live in one `MassModel` enum (the `ForceLayout.Constant`
discipline: no external knobs; tuned once against the density-matched fixture).

### 1.2 Gravity layered ONTO the bands vs replacing them

**Recommendation: LAYER, do not replace.** Reasons from measurement already in the repo: the band
pass cut crossing pressure 293→242 / 378→340 / 378→305 and got satellite spokes radial 75/75, and the
angular-restructuring variants were measured WORSE than rank-preserved bands (GroupedArrangement
header + gate comments). The band structure (category inward, satellites middle, rest outward) is
the radial-edge win the user's earlier directive produced; the jumble the user now reports is
WITHIN-band packing and band sizing, which is exactly where mass is absent. Mass enters at three
points, in this order:

1. **Band sizing by mass, not count** (`bandBounds`): annulus area per class ∝ `Σ mass(class) ×
   bandAreaPerNodeScale / π` instead of `count × …`. Heavy hubs' bands get more room; the
   inter-band gap target unchanged. One-line change to the bounds function; band ordering by
   construction unaffected (gaps still exceed clamp slack).
2. **Within-band mass radius:** a node's rank position inside its band weights its mass rank —
   heavier nodes sit toward the band's INNER edge (closer to what they're structurally about):
   `base = rank_linear(force radius) blended 50/50 with rank_desc(mass)` (deterministic: sort by
   (class, hasParent, −mass, forceRadius, id)). Prevents the observed "hub buried mid-band at same
   radius as leaves".
3. **Hub-contraction pass (the "gravity" the user asked for):** after band fill, before separation —
   for every edge (u,v) with `mass(u) ≥ hubMassFloor` (the existing `hubDegreeFloor = 12` analogue,
   on mass), move `v` a bounded fraction toward the mass-weighted ideal distance:
   `ideal = clamp(currentDist, k·√(mass(u)·mass(v)) × contractionScale, bandLow(v), bandHigh(v))`,
   `contractionScale = 0.8` — satellites of heavy hubs sit NEARER (gravity pulls neighbors in) while
   staying inside their band (band clamp preserved, so band ordering survives BY CONSTRUCTION, same
   argument as the existing relaxation). This is the literal form of "the weight of their edges to
   other nodes is a factor in their distance."

What this does NOT do: no live iterative gravity sim, no timers, no convergence machinery. The app's
layout discipline is deterministic static passes; gravity here is 3 bounded transforms inside the
existing `GroupedArrangement.arrange` pipeline (still pure, seeded, Sendable, byte-identical per
input). See §7 for the unified-sim call.

### 1.3 Interaction / persistence

No new gestures. Surfaces: the existing Distribution submenu gains the resolved state unchanged —
gravity is a QUALITY change to Strict Bands and Auto, not a fourth method (adding `Gravity` as a
separate method would re-create the "distribution options bring back prior bad behavior" zoo the
user just complained about). Auto's crossing-pressure comparison evaluates the mass-weighted strict
candidate against raw force exactly as today.

Persistence: none (it is an internal quality improvement, default-on once gated).

### 1.4 Trace

No new event needed — this rides the existing epoch line. `grouping_epoch` gains one field:
`mass=on` (or `mass=off` if a kill-switch ships first). Same grammar, single token, UITest-parseable.

### 1.5 Test contracts

- **Unit (extend `GroupedArrangementTests` over the density-matched fixture):**
  - crossing pressure under mass-weighted Strict Bands ≤ current (242/340/305 baselines);
  - minimum separation ≥ 24pt at every step (the standing readability gate — mass must not buy
    crossings with overlap);
  - NEW mass gates: (a) mean distance from each mega-hub to its direct satellites strictly decreases
    vs the mass-blind bands; (b) every band's annulus area ∝ Σmass within 5%; (c) hubSpreadDegrees
    for the 7 mega-hubs does not regress (fans stay spread).
- **XCUI (1280×800, live server):** the `grouping_epoch` line after a grouped fetch carries
  `mass=on` and `pick=` as before — a one-line trace gate, same plumbing as the pan gates.

---

## 2. Item 2 — Elastic drag-with-neighborhood + the pinning prerequisite

**The recorded ask (verbatim):** "it would be convenient to have a way to bring directly connected
nodes along, perhaps with some stretch of some kind, when dragging a node. if I want to lay out the
graph better visually by hand, it would be tedious to move hundreds of nodes."

### 2.1 PREREQUISITE — the pinned-positions map (design first; elastic drag is useless without it)

Mechanism: a fourth position store in `GraphModel`:

```
private(set) var pinnedPositions: [String: CGPoint]   // keyed by DISPLAY id (wire id or group: id)
```

- **Precedence chain becomes:** `dragPositions` (live gesture) → `pinnedPositions` →
  `explodedPositions` → `layoutPositions`. `position(of:)` is the single lookup (one-line change).
- **Commit semantics:** a node drag that ends while pinning is armed writes
  `pinnedPositions[id] = dragPositions[id]` and clears the live drag override (the pin IS the
  committed hand position; the live store stays gesture-only). One commit per drag end — not per
  event (trace volume discipline: `drag_node` already logs per event).
- **The M2.12 consumer (the whole point):** in `runLayout`'s post-fill path, pins are re-applied
  VERBATIM — `fillVisibleViewport` must NOT rescale them (unlike today's `dragPositions.mapValues`).
  Concretely: `fetch(preservingPhase:)` → `runLayout` replaces `layoutPositions` → `fillVisibleViewport`
  transforms layout + live-drag positions → **then `pinnedPositions` re-assert themselves via the
  precedence chain, untouched.** The honest consequence, stated up front: when the fill's
  cover-scale moves the unpinned mass, pins stay where the user put them ON SCREEN and the rest may
  drift relative to them — that is what "preserve hand-laid positions" means; `release_layout`
  (below) is the one-action way back, and the `layout_epoch`/`grouping_epoch src=live-refresh` lines
  keep the drift auditable in the trace. (The alternative — rescaling pins with the fill — was
  rejected: it moves the user's hand placement on screen at every refresh, which is the exact
  behavior pinning exists to stop. If the user disagrees, this is §8 Q4.)
- **Invalidation:** a grouping-MODE change (not an explode/collapse) clears the map — the display
  universe changes (`group:project:…` ids don't exist in kind mode). Time-window/filter changes
  that keep the mode keep pins (missing nodes' pins are inert; `position(of:)` is only queried for
  `displayNodes`).
- **Release Hand Layout:** a View-menu + canvas-context-menu command ("Release Hand Layout…"):
  clears `pinnedPositions` + `dragPositions`, re-runs `runLayout` + `fillVisibleViewport` with a NEW
  source tag `release-layout`, i.e. the recorded "re-runs the distribution". Disabled-honestly when
  the map is empty (`model.hasPins`).
- **Persistence scope:** SESSION ONLY in this design (the map lives in `GraphModel`, dies with the
  process). Persisting hundreds of coordinates across relaunches — against payloads that change —
  is a real decision with staleness semantics; deferred to §8 Q5.

### 2.2 Elastic drag mechanism (closed-form falloff — NOT a live sim)

On drag START (armed mode / modifier), capture once: the dragged node's DIRECT display-graph
neighbors and their positions. Per drag event, each neighbor moves a FALLOFF-scaled share of the
pointer delta:

- **F-A (linear falloff — recommended default):** `w_i = max(0, 1 − r_i / R)`, `r_i` = current
  distance from the dragged node, `R = 240` graph pts (≈ 4× the base spring k=60 at typical zoom —
  "some stretch": neighbors ride almost fully when near, decouple at the ring edge).
- **F-B (inverse-square):** `w_i = 1 / (1 + (r_i/R)²)` — longer tail, everything tugs a little.
  Rejected as default: on a 47-neighbor hub it visibly drags the world.
- **F-C (exponential):** `w_i = exp(−r_i/λ)`, `λ = 120`. Sharpest; drops neighbors too fast to be
  useful for the "carry the neighborhood" intent.

**Degree-awareness (the mega-hub constraint — recorded open question, here resolved by design):**
total carried weight is CAPPED. Let `W = Σ w_i · min(1, cap / Σ w_i)` with `cap = 12` (≈ the mass
of a dozen near neighbors). A degree-47 hub drag carries its nearest ~12 neighbors' worth of
weight, distributed by falloff — never the whole graph; a degree-4 node carries all four fully.
Per-event cost: O(neighbors), bounded by degree — trivially main-actor-safe at event rate.

Implementation shape (the PanSession discipline — a pure seam type the tests can drive):
`ElasticDragSession` value type: `begin(anchor:neighbors:)` → `update(delta:) -> [String: CGPoint]`
→ the view's `onChanged` forwards exactly like `PanSession.update`. Deterministic per event stream;
no timers; neighbors CLAMPED by the existing `viewport.clampedNode` when they leave the canvas.

**Trace:** `drag_node` EXTENDS (ground truth #4): existing `id= ptr= target=` plus
`mode=elastic` (absent on plain drags — grammar stays additive), `carried=<n>` (neighbors with
w>0.05), `wsum=<num>` (after capping — the audit number for "did the cap bind"). `drag_end`
extends: `classified=node-drag-elastic`. New event `pin` — one line per COMMIT at drag end:
`pin id= n=<map size> src=drag`. New event `release_layout` — `n=<pins dropped> dist=<method>` (a
`grouping_epoch src=release-layout` line follows it).

### 2.3 Interaction spec

- **Plain drag: UNCHANGED** — node-only, the recorded requirement ("plain-drag stays node-only" was
  the recorded stance; the current behavior is already exactly that).
- **The arm surface — three candidates, deliberately NOT decided (§8 Q2):**
  - **(a) ⌥+drag** (recommended): a modifier the canvas doesn't otherwise use; needs the
    `flagsChanged` catcher extension (§4.2); macOS-idiomatic (⌥-drag = "transient mode" in
    Illustrator/Figma lineage the user is invoking).
  - **(b) mode toggle** ("Drag Neighborhood" toolbar/menu toggle): testable by synthesized drags
    WITHOUT modifier synthesis (XCUI cannot hold ⌥ through `press(forDuration:thenDragTo:)` —
    ground truth #11); heavier interactionally.
  - **(c) ⇧+drag**: conflicts with the marquee candidate (§4.2) — listed for completeness, not
    recommended.
- Multi-selection drags (§4) move RIGIDLY (all selected nodes 1:1) — explicit selection is the
  deliberate act; elastic is for the implicit neighborhood grab. Per gesture, never mixed.

### 2.4 Test contracts

- **Unit/seam:** `ElasticDragSessionTests` — (a) falloff monotonicity (nearer neighbor moves more);
  (b) the CAP: a synthetic 47-neighbor star's `wsum` ≤ cap regardless of degree; (c) determinism:
  same event stream → identical position stream (fast/slow sequences land identically — the
  PanSession seam-test pattern); (d) band-clamp: no carried node leaves canvas+slop.
- **Pin map unit:** refresh-in-place re-applies pins VERBATIM (assert byte-equal positions before/
  after a `refreshInPlace` with a stub service returning a different payload); grouping-mode change
  clears; release-layout empties and re-runs the distribution (`appliedDistributionMethod` set,
  `grouping_epoch src=release-layout` emitted).
- **XCUI (mode-toggle path (b) makes this synthesizable):** arm the toggle (menu item, verified-open
  helper), `performDrag` the existing helper, assert from the trace: `drag_classify … mods=`/
  mode field, a `drag_node … mode=elastic carried=>0` line, and a `pin` line on drag end; then a
  second drag WITHOUT the arm produces no `mode=elastic` (plain contract unbroken). All at 1280×800
  on the live server, exactly the pan-gate plumbing.

---

## 3. Shared section — the force-model unification (or: why there isn't one)

Which items share a simulation:

| Item | Time of action | Shared mechanism |
|---|---|---|
| Gravity (§1) | layout time | `MassModel` inside `GroupedArrangement`'s static passes |
| Elastic drag (§2) | interaction time | `ElasticDragSession` closed-form falloff — same mass function, no sim |
| Orientation bias (§5) | layout time | `arrange(aspect:)`'s anisotropic STRETCH, generalized |
| Multi-select (§4) | interaction time | selection math only — no forces |
| Sequential nav (§6) | interaction time | ordering function only — no forces |

**The deliberate call: DO NOT build a live/iterative force sim.** A running spring simulation (the
d3-style approach) would touch every frame, break the determinism discipline (seeded PRNGs,
byte-identical outputs, no wall-clock — `ForceLayout`/`GroupedArrangement` headers both declare it
NON-NEGOTIABLE), and re-introduce exactly the "distribution options bring back prior bad behavior"
instability the user rejected. All five items are satisfiable with: ONE shared `MassModel` function
(degree + membership, §1.1), ONE shared anisotropic stretch (already in `arrange(aspect:)`), and
closed-form interaction math. The unification that matters is that `MassModel` is written ONCE and
consumed by both the arrangement pass and the drag falloff — the same "gravity" the user described
then means the same thing at rest and under the hand.

**Execution order:** §1's spike FIRST (it is the highest-uncertainty mechanism and it might change
what the bands even are — elastic drag's neighborhood capture and the orientation stretch both want
to know). Then pinning (small, independent, immediately useful), then elastic drag, then multi-select
(elastic's composition partner), orientation bias parallelizable any time after the spike (pure
math + a persisted setting), sequential nav last (independent, smallest).

**The spike (validate before committing to the full §1 design):** prototype ONLY step §1.2-3
(hub-contraction) + mass-sized bands against `Tests/DensityMatchedGraph.swift`'s fixture with the 7
mega-hubs, measuring: crossings, min separation, hub-satellite mean distance, hub spread. Decision
rule: if hub-contraction at ANY contractionScale ∈ [0.6, 1.0] beats the current bands on
hub-satellite distance WITHOUT regressing crossings/separation/spread, the design holds and steps
1–2 follow; if it cannot (the band clamp fights the contraction), the fallback is mass-WEIGHTED
force-only for dense graphs as a fourth Auto candidate (measured, not shipped) — and that result
goes back to the user before anything lands. This is a half-day of pure-math spike in a test file;
no app surface changes.

---

## 4. Item 3 — Multi-select (marquee + ⌘+click)

**The recorded ask:** "perhaps a multiple select (select box and cmd+click) as well".

### 4.1 Selection model

`GraphModel.selection: String?` stays THE single selection (inspector tiers, Recenter fallback,
quick-look — all its consumers stay untouched). A parallel layout-level set is added:

```
private(set) var multiSelection: Set<String>    // display ids
```

- **⌘+click** toggles membership in `multiSelection` (and sets `selection` to the clicked id — the
  primary follows the click, the macOS idiom).
- **Marquee** selects all display nodes whose center (± drawn radius) intersects the rect.
  Plain marquee REPLACES the set; marquee with ⌘ held ADDS (both deterministic; both traced).
- Canvas rendering: multi-selected nodes get the same 2.5pt primary stroke as `isSelected` today
  (one extra condition in the existing stroke color/width ternary); the live marquee rect draws as
  a dashed `Path` in the same Canvas pass (drawn after nodes, before labels — no new layers).
- **Composition rule (recorded): explicit selection moves RIGIDLY; implicit neighborhood moves
  elastically — per gesture.** A drag START on a multi-selected node translates every selected
  node 1:1 (`moveNode` per member, each clamped); a drag on an unselected node uses the elastic
  session (§2) if armed, else moves only itself.

### 4.2 Gestures (the deliberate call the plan flagged)

- **⇧+drag = marquee** (recommended): plain-drag stays pan (recorded requirement). BUT both ⇧-drag
  and ⌘-click need modifier state at classify/tap time, and SwiftUI gestures don't expose it
  (ground truth #3). Mechanism: extend `GraphEventCatcher` with a `flagsChanged` app-local monitor
  maintaining `currentModifiers` (sampled INSIDE the canvas frame, same guard as the wheel monitor),
  read by `dragGesture`'s classify block and `tapGesture`. This is verified-idiomatic for this
  codebase (the catcher already exists for exactly this class of AppKit-only wiring); whether
  `flagsChanged`-maintained state is always fresh at classify time on macOS 26 is the one thing the
  spike for THIS item must prove (honesty ledger §9-3).
- **Fallback if the monitor proves flaky:** a canvas context-menu / View-menu "Select Box" mode
  toggle — synthesizable by XCUI, heavier for users. (§8 Q3 asks the user to pick, with the
  testability trade spelled out: a modifier-only design cannot be end-to-end gated by synthesized
  drags, because `press(forDuration:thenDragTo:)` carries no modifiers — the gate would read the
  trace only after manual or menu-path arming.)

### 4.3 Persistence / downstream

`multiSelection` is session view state (like `dragPositions` today — no persistence). The recorded
downstream unlocks — align/distribute commands, M4 batch curation, set-level inspector — are NOT
designed here; the model surface (`multiSelection`, `moveSet`, marquee math as a pure function)
is shaped so they attach later.

### 4.4 Trace

- `select_marquee` — one per gesture END: `rect= hits= add=1|0 total=<set size>` (a start line with
  the anchor is optional; END-only keeps volume down).
- `select_toggle` — per ⌘+click: `id= member=1|0 total=`.
- `select_clear` — `total=` (canvas empty-tap clears, like today's `selection = nil`).
- `drag_node` gains `multi=<n>` on rigid multi-drags.

### 4.5 Test contracts

- **Unit:** marquee hit math as a pure function (rect ∩ node positions at a viewport — portability
  note: compute in GRAPH space by transforming the rect corners with `viewport.toGraph`); toggle
  semantics; rigid-move clamps every member.
- **XCUI:** ⌘+click IS synthesizable (`element.click()` does not carry modifiers either — but
  `typeKey` does; the reliable path is a right-click context-menu item "Toggle Selection" as the
  test surface, or the mode-toggle fallback). Gate: with selection established, a plain drag on a
  selected node produces `drag_node … multi=>1` lines and both nodes' `target=` moved by the same
  delta (trace-verified, 8pt tolerance — the pan gate's tolerance).

---

## 5. Item 4 — Selectable orientation bias (anisotropic axis weights)

**The recorded ask (verbatim):** "selectable orientation biases would be helpful too. For instance,
I have an ultrawide monitor so the ability to prefer a horizontal distribution would be useful".

### 5.1 Mechanism — stretch the proven path, don't damp forces

Two candidate implementations:

- **O-A (force damping — REJECTED):** scale dx/dy differently inside `ForceLayout`'s iteration 2d
  (`x += dx·wx`, `y += dy·wy`). Problem: damping one axis SHRINKS separations along it — the 24pt
  readability gate (measured on the square canvas) is violated by construction, and the
  separation-relaxation pass would fight the damping every sweep.
- **O-B (anisotropic output stretch — RECOMMENDED):** generalize the ASPECT-NATIVE OUTPUT already in
  `GroupedArrangement.arrange(aspect:)`: today's aspect comes from `canvasSize` (clamped [0.25, 4]);
  the bias setting REPLACES that input with a user-chosen target. Both stretch factors stay ≥ 1
  (the larger axis stretches, the other unchanged) so NO pairwise separation ever shrinks — the
  existing gate holds by the existing argument, and the fill transform's uniform cover-scale maps
  the anisotropic cloud on just as it does the aspect-native one. On the 5120-wide canvas
  (aspect ≈ 3.5, inside the clamp) Auto already goes horizontal; the bias matters when the window
  is squarer than the monitor's usage or the user wants it ALWAYS.

Setting: `OrientationBias { auto, horizontal, vertical }` —
`auto` = today's canvas-aspect behavior; `horizontal` = aspect = max(canvasAspect, 2.4); `vertical` =
aspect = min(canvasAspect, 1/2.4). (2.4 ≈ 1280/533 … the constant should be fixed by the spike
against the readability fixture at aspect 2.4 — the ultrawide-driving case, plus the 1280×800 test
window where horizontal bias must still gate cleanly.) Persisted via `AppConfig` — the exact
`distributionMethod` pattern (stored property + `didSet` write + unknown-value fallback), and routed
through `GraphModel.setOrientationBias` → `runLayout` → `fillVisibleViewport` (one source of truth;
the model path mirrors `setDistributionMethod` including the ungrouped-inert rule… see §8 Q6:
whether ungrouped layouts also take the bias — ForceLayout has no aspect parameter today, so
ungrouped bias needs its own stretch step; recommended YES for symmetry, as a post-compute
normalization stretch before the existing square normalize).

### 5.2 Interaction surface

View menu ("Orientation: Auto / Horizontal / Vertical", checkmark idiom — the `distributionSubmenu`
pattern) + the Distribution submenu in the Group-by control (the user's discovery surface). Honest
disable rule: enabled with a payload, like Distribution.

### 5.3 Fill-view interaction (the recorded constraint)

The bias rides POSITIONS (the arrangement's output frame), never the viewport — the fill transform
and the `grouping_epoch` unchanged-viewport record stay exactly as they are; no `viewport src=fit`
line can ever ride an orientation change. ⌘0 Fit remains the only scale reset; the bias is NOT a
zoom. This is the same invariant the aspect fix already proved (ground truth #12).

### 5.4 Trace + persistence

`grouping_epoch` gains `orient=auto|h|v`. AppConfig key `graph.orientationBias`, the
`distributionMethod` storage decision verbatim (UserDefaults — non-secret, per-user).

### 5.5 Test contracts

- **Unit:** `arrange(aspect:)` gates at aspect 2.4 and 1/2.4 (min separation ≥ 24 — the by-
  construction claim, pinned); determinism byte-identical per (positions, classes, aspect, seed);
  AppConfig round-trip + unknown-token fallback (`AppConfigTokenTests` pattern).
- **XCUI:** View-menu item (verified-open helper) → `grouping_epoch … orient=h` in the trace at
  1280×800; the line's `viewport=` field UNCHANGED across the epoch (the no-fit proof, the same
  assertion shape the grouping gates use).

---

## 6. Item 5 — Sequential edge navigation

**The recorded ask (verbatim):** "a way to start at a node and then sequentially navigate via its
edges to other nodes would also be interesting".

### 6.1 Mechanism — a traversal cursor, focus+context

A `TraversalState` in `GraphModel`: `cursor: String?`, `trail: [String]`, `incomingBearing: Double?`.

- **Begin:** context-menu "Navigate from Here" on a node (the established per-node menu surface),
  or ⌘⏎ with a selection. Sets cursor = node, trail = [node], incomingBearing = nil.
- **Step (⌘→ / ⌘←):** candidates = cursor's display-graph neighbors with positions. Ordering
  (deterministic, the discipline of every ordering in this codebase):
  `sort by (angular deviation from incomingBearing — continue-straight first, ±90° window), then
  degree desc, then id asc`. One ⌘→ advances to the next candidate; repeated ⌘→ cycles; ⌘← pops the
  trail (back). Esc ends. Every step sets `selection` = the new cursor (the inspector tiers follow
  — the existing consumers do the context presentation for free).
- **Visual:** traversed trail edges get the hover treatment (opacity 1, width 2.5 — the same
  styling constants, no new visual language), trail nodes keep a persistent ring until Esc.
- **Why this shape:** on dense graphs the user's problem is WALKING the structure, not seeing it —
  the 7-hub universe has hundreds of nodes but every node is ≤ a few hops from everywhere; a
  keyboard walk with bearing-continuation turns the graph into a readable path without moving
  anything. It composes with everything above (pins, elastic drags, gravity) because it moves
  NOTHING — the one item that only reads.

### 6.2 Fill-view interaction (the one item that wants to move the viewport — argued)

Stepping may take the cursor outside the visible rect. Options:
- **(a) No viewport motion:** trail walks off-view; user pans/⌘0s manually. Purest, worst UX on a
  2,000-node graph.
- **(b) Auto-fit on step:** VIOLATES the fill-view rule outright (never auto-fit). Rejected.
- **(c) Keep-in-view nudge (RECOMMENDED):** only when the cursor's on-screen point exits the
  canvas rect minus a 40pt inset, apply `viewport.centered(on: cursor)` — the EXISTING Recenter
  transform, the explicit-command path, trace-tagged `viewport src=nav-follow`. The rule's letter
  ("fit is an explicit command") is respected: no scale change ever, and the motion is the same
  one ⇧⌘R performs, attached to an explicit user action (the step key). If the user reads the rule
  more strictly, (a) is the fallback — §8 Q7.

### 6.3 Trace

`nav_begin id=`, `nav_step from= to= rel= bearing= pick=` (pick = candidate rank chosen),
`nav_end hops=`. Registered in the `AglogTrace` header (the event registry).

### 6.4 Test contracts

- **Unit:** the candidate-ordering function pure (bearing window, degree tiebreak, id determinism);
  trail push/pop; back-step restores the prior cursor exactly.
- **XCUI (the BEST-synthesizable item — `typeKey` with ⌘ works, ground truth #11):** select a node
  (click), fire ⌘⏎ via `typeKey` (or menu "Navigate from Selection" — verified-open helper), then
  `typeKey("→", modifierFlags: [.command])` N times; assert N `nav_step` lines with monotonically
  growing seq, `selection` observable via the inspector surfacing, and — if (c) — a
  `viewport src=nav-follow` line ONLY when the step left the inset rect (the negative case asserted
  on a small first step). Fully at 1280×800.

---

## 7. Phased implementation proposal (advisory — for approval/amendment)

**Phase 0 — SPIKE (pure math, one test file, no app surface):** the §3 spike — mass-sized bands +
hub-contraction vs current bands on the density fixture. Deliverable: the measured table + the
hold/fallback decision. *Blocks nothing, informs §1 and the mass function §2 shares.*

**Phase 1 — Pinning (small, independent, user-visible value alone):** `pinnedPositions` + precedence
chain + verbatim re-apply in the M2.12 path + `release_layout` command + `pin`/`release_layout`
trace events + unit gates (the refresh contract is THE gate). Ships without elastic drag.

**Phase 2 — Elastic drag:** `ElasticDragSession` + `MassModel` (shared with §1) + `drag_node`
field extensions + the arm surface chosen in §8 Q2 + seam tests + the XCUI trace gate. Depends on
Phase 1 (an elastic hand layout without pins is a session throwaway — the recorded tedium
complaint stays unsolved).

**Phase 3 — Multi-select:** catcher modifier extension (spike: `flagsChanged` freshness — §9-3),
`multiSelection` + marquee + ⌘-click + rigid multi-drag + `select_*` events + gates. Depends on
Phase 2's per-gesture composition rule only for the elastic/ rigid contract wording; mechanically
independent.

**Phase 4 — Orientation bias (parallelizable after Phase 0):** `OrientationBias` + aspect input
override + AppConfig + View-menu/Distribution surfaces + `orient=` field + gates.

**Phase 5 — Sequential navigation (independent, any time):** `TraversalState` + ordering + trail
rendering + `nav_*` events + the (a)/(c) viewport decision from §8 Q7 + gates.

Each phase: RED-first tests (the standing discipline), trace events registered in the `AglogTrace`
header (the registry), UITest gates at 1280×800 against the live server with the `-trace-path`
contract.

---

## 8. Open questions for the user (the decisions this design will not make)

1. **Content mass:** `GraphNode` carries only id/type/label — "more … content" has no wire signal.
   Accept degree+membership mass (this design), or is a server-side content-weight field worth a
   spec change?
2. **Elastic-drag arm surface:** ⌥+drag (recommended — idiomatic, but only trace-gatable via a menu
   path since XCUI cannot hold modifiers through synthesized drags) vs a visible mode toggle
   (synthesizable end-to-end, heavier). Pick one; a hybrid (⌥ + a hidden toggle for tests) is also
   available.
3. **Marquee gesture:** ⇧+drag (recommended) with the `flagsChanged` catcher risk, or a "Select Box"
   mode? Same testability trade as Q2.
4. **Pin rescale semantics:** pins re-apply VERBATIM after a live refresh (recommended — the rest
   drifts around them; `release_layout` is the escape) or pins rescale WITH the fill (they stay
   relative to the graph but move on screen — the thing pinning exists to prevent)?
5. **Pin persistence scope:** session-only (this design) vs persisted across relaunch (needs a
   payload-staleness story: pins for deleted nodes, revision-pinned graphs…).
6. **Ungrouped orientation bias:** should ungrouped (plain force) layouts take the bias too
   (recommended, via a post-normalization stretch — a new small step in `ForceLayout`'s output
   contract), or grouped-only like Distribution today?
7. **Traversal viewport:** keep-in-view nudge via the existing Recenter transform (`src=nav-follow`,
   recommended) vs strict no-motion (purest fill-view reading)?
8. **Gravity default:** once gated, mass-weighted bands default-ON (replacing Strict Bands silently)
   or default-off behind the `mass=off` token until live-verified?

---

## 9. Honesty ledger — what was NOT verifiable from source

1. **`flagsChanged` monitor freshness on macOS 26:** whether an app-local flagsChanged monitor's
   state is always current when the DragGesture classify block samples it (event ordering between
   AppKit monitors and SwiftUI gesture recognizers). Established AppKit technique, unproven in THIS
   app — Phase 3's spike, explicitly.
2. **XCUI modifier-held drags:** the repo's harness never synthesizes a drag with keyboard modifiers
   held (`press(forDuration:thenDragTo:)` has no such parameter, and no workaround appears in
   `AglogUITests.swift`); the claim "⌥/⇧-drag cannot be end-to-end synthesized" is inference from
   the API surface + the harness's own held-press probe, not a recorded failure.
3. **The "held presses vs instant clicks" toolbar fact:** the suite contains both working `.click()`
   sites and the `press(forDuration: 0.3)` "PROBE: held press vs instant click" fallback; the precise
   rule for WHICH buttons need held presses is not documented in-repo beyond that probe comment.
4. **Gravity parameter values** (`g`, `c`, `contractionScale`, cap=12, R=240, bias constant 2.4):
   engineering starting points shaped by the existing constants (k=60, weightGain=0.5, hub floor
   12, 2.5k stretch cap), NOT measurements — that is what the Phase 0 spike is for.
5. **Whether `GroupedArrangement`'s band clamp tolerates the hub-contraction pass without fighting
   the relaxation** — the design argues ordering survives by construction (gap > slack), but the
   interaction of contraction + banded separation at high density is exactly the spike's decision
   rule; unmeasured as of this document.
6. **Live-revision poll internals** (`AppModel`'s cadence/scheduling) were read only at the seam the
   pin map consumes (`revision_change` → `refreshActiveView` → `refreshInPlace`); no claim is made
   about poll timing beyond that seam.
