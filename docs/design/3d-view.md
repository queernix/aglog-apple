# Aglog Client — Optional 3D Graph View
## Advisory Design Document (not scheduled; parent owns the plan entry)

**Prepared by:** Apple-platform advisor (research + design only — no code, no repo changes)
**Platform:** macOS 26 (Tahoe), SwiftUI document-style app (aglog-apple, GPL-3.0)
**Scope trigger:** User request: "Add an optional 3D view of the graph, using the 3D embedding space to scope the dimensions… native Apple 3D libraries at the highest practical level of abstraction, only falling back to low-level Metal code if required. Follow Apple's guidelines on this." Mid-flight scope addition: hybrid placement as the core layout (embedded = PCA, non-embedded = structural gravity), and an explicit analysis of expanding embedding coverage as a separate follow-up.

Legend: **[DOC]** = documented fact (citation given). **[INF]** = inference/design judgment. **[GAP]** = docs silent; needs spike.

---

## 1. The abstraction ladder: RealityKit vs SceneKit vs Metal

### 1.1 The decisive fact: SceneKit is deprecated at macOS 26

- **[DOC]** The SceneKit framework and its view types are marked **deprecated at 26.0** on all platforms, including macOS, in Apple's own API metadata (developer.apple.com/documentation/scenekit; developer.apple.com/documentation/scenekit/scnview). SwiftUI's `SceneView` is likewise **deprecated (macOS 11.0–26.0)** (developer.apple.com/documentation/scenekit/sceneview).
- **[DOC]** WWDC25 session 288 *"Bring your SceneKit project to RealityKit"* (https://developer.apple.com/videos/play/wwdc2025/288/), verbatim: *"this year Apple is officially deprecating SceneKit across all platforms… This is a soft deprecation… **if you're planning a new app or a significant update, SceneKit is not recommended**. Secondly, SceneKit is now entering maintenance mode. Apple will only fix critical bugs…"*
- This feature is new code by definition (not-yet-scheduled), so Apple's own guidance excludes the SceneKit/`SceneView` rung of the ladder.

### 1.2 The recommended rung: RealityKit via `RealityView` (SwiftUI)

- **[DOC]** WWDC25-288 describes RealityKit as *"a modern, general-purpose, high-level 3D engine… Apple's recommended high-level 3D engine,"* supported on visionOS, iOS, iPadOS, macOS, and (new in 2025) tvOS, with `RealityView` *"designed from the ground up for all the conveniences we're so used to with SwiftUI."*
- **[DOC]** `RealityView` is available on **macOS 15.0+** (developer.apple.com/documentation/realitykit/realityview), with dedicated "Creating a reality view for iOS and macOS" initializers (`init(make:update:)`, `init(make:update:placeholder:)`).
- **[DOC]** Directly relevant precedent: WWDC25-288 states *"**Swift Charts use RealityKit to deliver a third dimension to their data visualizations**"* — i.e., Apple's own flagship data-visualization stack renders 3D data views with RealityKit, not with Metal, not with SceneKit. An optional 3D graph view in a data tool is exactly this class of feature.
- **[DOC]** WWDC24-10103 *"Discover RealityKit APIs for iOS, macOS, and visionOS"* (https://developer.apple.com/videos/play/wwdc2024/10103/): *"RealityView is available on iOS, iPadOS and macOS with new enhancements, including **controls for camera mode**, post processing, and more"*; cross-platform support includes *"RealityView, ShaderGraph, particle emitters, portal, hover effects, text, and more."*
- **[DOC]** RealityKit is not visionOS-first for our purposes: it shipped on macOS 10.15 (developer.apple.com/documentation/realitykit) and its macOS-capable surface includes everything this feature needs (verified per-symbol in §4): virtual camera + orbit target, entity-targeted gestures, hover effects, text, instancing, custom mesh buffers, raycast.

### 1.3 Metal's run in the ladder: escape hatch only, and it lives *inside* RealityKit

- **[DOC]** RealityKit's own low-level-rendering article: *"Drive the renderer directly to build custom drawing pipelines, meshes, buffers, and textures **when higher-level rendering does not give you the control you need**"* (developer.apple.com/documentation/realitykit/low-level-rendering). This is Apple's own statement of the "highest practical abstraction first, drop down only if required" rule the user asked us to follow.
- **[DOC]** The drop-down path for this feature, if ever needed, is RealityKit's `LowLevelMesh` (macOS 15+; *"a container for vertex data that you can use to create and update meshes using your own format"*, developer.apple.com/documentation/realitykit/lowlevelmesh), plus post-processing hooks via Metal Performance Shaders (WWDC25-287: `customPostProcessing` supported on *"iOS, iPadOS, macOS, and tvOS"*). No standalone Metal app target is warranted for a node/link visualization.

### 1.4 Recommendation

**[INF]** Use **RealityKit behind SwiftUI's `RealityView`** as the sole 3D stack for this feature. SceneKit is excluded by Apple's deprecation guidance for new work; raw Metal is excluded because nothing in a ≤1k-node point/link visualization requires it, and RealityKit documents the sanctioned fallback path anyway. HIG note: **[DOC][GAP]** the HIG has no macOS-specific 3D-visualization page (its 3D-content guidance lives in visionOS platform sections; `developer.apple.com/design/human-interface-guidelines/3d-content` does not exist as a macOS-applicable page) — so HIG compliance here means the macOS interaction conventions (§4), not 3D-specific visual rules.

---

## 2. Dimensionality design: deterministic projection of the 768-dim space

### 2.1 Method choice: PCA (top-3 principal components)

**[DOC]** There is no first-party Swift API for PCA/manifold learning: Accelerate provides vDSP ("large-scale mathematical computations… optimized for high performance and low energy consumption", developer.apple.com/documentation/accelerate) but not PCA itself; no t-SNE/UMAP equivalent exists in Apple's frameworks. **[INF]** So the projection is hand-implemented either way — the question is only *which* algorithm, and the project's hard rules decide it:

| Criterion | PCA top-3 | t-SNE / UMAP |
|---|---|---|
| Determinism | Deterministic linear algebra; pure function of the input matrix. Satisfies "same input → same scene; seeded only" with **no seed at all**. **[DOC-math]** | Stochastic; reproducible only with pinned seeds, pinned library versions, pinned hardware/threading. Violates the spirit of the rule. **[INF]** |
| Third-party deps | None (pure Swift, optionally Accelerate — a first-party system framework, not a third-party dependency). **[DOC]** | No credible maintained Swift port; would drag in C/C++/Python dependencies. Violates the no-third-party rule. **[INF]** |
| Cost | O(n·d²) to form covariance + trivial eigensolver; ≈10⁸ FLOPs at n≈300, d=768 → sub-second even un-vectorized. **[INF]** (measure in spike) | Heavier (UMAP ~O(n log n) but with graph passes; t-SNE O(n²) naive). **[INF]** |
| What it preserves | **Global** variance structure: semantic "continents" and clusters sit apart; axis 1/2/3 are the highest-variance semantic directions. Local neighborhoods only partially preserved. **[INF]** | Local neighborhoods at the cost of global geometry; cluster distances in t-SNE are famously non-metric. **[INF]** |

**Recommendation: deterministic PCA.** For a "scope the dimensions by the embedding space" view, the top-3 principal components *are* the canonical reading of "the 3D embedding space" — the best linear 3-D summary of the 768-D cloud — and it is the only option compatible with both hard rules.

### 2.2 PCA pipeline (algorithm sketch)

1. **Input set E** = embedded nodes (Activities, Knowledge) with 768-d float32 vectors, fetched through the *existing* bulk-embedding endpoint already used by semantic clustering (no new server work; **[INF]** per parent's context).
2. **Canonical order:** sort E by stable node ID. All reductions iterate in this order → bit-stable summation. **[INF]**
3. **Center:** μ = mean(E).
4. **Covariance:** C = XᵀX/(n−1) (768×768; ~0.6M floats). Forming it costs O(n·d²) (≈1.8×10⁸ FLOPs at n=300; ≈6×10⁸ at n=1k) — background thread; vDSP `sgemm` optional. **[INF]** (cost estimate)
5. **Top-3 eigenvectors** of C via **orthogonal (block) iteration**: maintain a 768×3 block; per sweep: M ← C·M, then Gram–Schmidt orthonormalization (deterministic, fixed order). **Fixed sweep count (e.g., 128)** + fixed tolerance with a deterministic convergence test; **no data-dependent early exit that could vary across runs** except a tolerance test computed identically each run. **[INF]**
6. **Sign canonicalization:** flip each eigenvector so its largest-magnitude coordinate (tie → lowest index) is positive → the scene's handedness is stable across runs/builds. **[INF]**
7. **Project:** pᵢ = (v₁·xᵢ′, v₂·xᵢ′, v₃·xᵢ′), normalized to a unit bounding sphere in scene units.
8. **Explained-variance readout:** λ₁..₃/Σλ displayed in the 3D HUD ("PC1 12% · PC2 7% · PC3 4%") so the view never overstates its fidelity. **[INF]** (Honest-UI requirement; the HIG is silent on this — label it a product rule.)

**Determinism guarantee (statement for the spec):** *3D node positions are a pure function of (graph, embedding set, explicit seed) — PCA contributes no randomness; the seed is used only by the structural stage (§2.3). Recomputation from identical inputs yields an identical scene.* Cross-build floating-point differences are bounded by code changes, the same contract class as the existing seeded-deterministic 2D layouts. **[INF]**

### 2.3 Non-embedded nodes: structural gravity (the hybrid placement rule — core, not fallback)

Six of eight node types have no vectors. The 2D answer is bands; the 3D answer must be *connectivity-honest*: a non-embedded node's only semantics is its links, so its position is derived from its neighbors — the same seeded-deterministic particle discipline as the 2D force layout, one dimension up.

**Algorithm sketch (deterministic, closed-form per round):**

1. **Round 0 (anchors):** every embedded node sits at its PCA point (§2.2). Fixed.
2. **BFS layering:** compute r(v) = graph distance from the embedded set (multi-source BFS over the link structure). Nodes at distance r are placed in round r; r ≤ 3 rounds typically covers everything (verify with real data in the spike).
3. **Round r placement:** for each non-embedded node v (processed in stable-ID order): position = **weighted centroid of its already-placed neighbors** (all placed neighbors from rounds < r; weights = link weights if the schema has them, else 1) **+ deterministic outward offset**: a small radial push away from the anchor centroid, with direction and magnitude derived from a hash of (global seed, stable node ID) — hash-based jitter is fully deterministic, needs no RNG state, and satisfies "seeded only."
4. **Orphans/no-placed-neighbors:** placed on a seeded jittered point on a sphere of radius r·Δ beyond the current cloud (a shell — the 3D analog of the 2D bands), so they stay visible and outside the semantic cloud rather than collapsing at the origin.
5. **Optional cosmetic relaxation:** fixed K damping passes (springs toward placed neighbors, mild node-node repulsion, fixed step count, stable-ID iteration order) if the spike shows ugly overlaps. K is a constant; convergence-dependent loops are forbidden so determinism holds. **[INF]**

Cost: O(V + E) for BFS + O(E) per round; trivial at this scale. **[INF]**

**Determinism guarantees:** fixed rounds (no convergence loops in the core stage), canonical processing order, hash-of-(seed,ID) jitter, closed-form centroids → same inputs, same scene, same render. **[INF]**

**What this buys visually:** non-embedded nodes form *streamers/shells flowing out of the semantic clusters they connect to* — an Actor sits with the Activities it connects; a Repository leans toward its Projects. Unlike type-bands in 2D, this encodes real adjacency while still visually distinguishing "has embedding" (inside cloud) from "structural only" (outside cloud). **[INF]**

**Node shape/visual distinction (recommendation):** embedded nodes = solid spheres; non-embedded = a distinct silhouette (lower-poly sphere or wireframe-ish material), so the coverage boundary is legible at a glance. **[INF]**

### 2.4 Links across the two placement families

- Links render for all three family combinations: embedded↔embedded (semantic interior), embedded↔structural (spokes crossing the cloud boundary), structural↔structural (within shells). Same 2D color semantics (type/relation coloring) carry over. **[INF]**
- **[GAP]** RealityKit's `MeshResource` ("a high-level representation of a collection of vertices and edges that define a shape", developer.apple.com/documentation/realitykit/meshresource) does **not** document a line primitive with controllable width (SceneKit had `SCNGeometryPrimitiveType.line`; RealityKit has no documented analog). **[INF]** Therefore links are thin geometry: either (a) per-link thin box/cylinder entities scaled between endpoints (~640 entities — fine at current scale), or (b) **one `LowLevelMesh`** holding all link segments as camera-facing thin quads with per-vertex colors — one draw call, cheap to rebuild on layout/filter changes. **Recommend (b)**, with (a) as the simpler first spike.
- **[DOC]** At macOS 26, `MeshInstancesComponent` "performs GPU instancing on the model of the same entity" (developer.apple.com/documentation/realitykit/meshinstancescomponent); WWDC25-287: instancing *"can improve performance by reducing the amount of data that needs to be sent to the GPU"*, with the caveat that instances in one entity are culled as one (*"break it up into several smaller entities to allow culling to take place"*). **[INF]** Use it for the node population (one sphere mesh, N instance transforms) once entity count grows past ~1k; not needed at ~305.

### 2.5 Making clustering visible in 3D (the 2D hulls' replacement)

The 2D convex-hull overlays don't translate (3D hull meshes would need a Qhull-style dep — forbidden — and are unreadable anyway). **Recommendation — semantic-cluster centroid markers:**

1. **Centroid marker per cluster:** the app already has server-side semantic clusters for embedded nodes (existing feature). In 3D, render each cluster as a large translucent sphere (or wireframe shell) centered on the cluster's projected centroid — a "continent outline" reading. **[INF]**
2. **In-scene label per cluster:** `TextComponent` ("draws 2D text at an entity's location", macOS 15+; developer.apple.com/documentation/realitykit/textcomponent) + `BillboardComponent` ("orients an entity… to continuously point toward the active camera", macOS 15+; developer.apple.com/documentation/realitykit/billboardcomponent). Both documented for macOS 15+.
3. **Group-by coloring carries over** (nodes colored by type/cluster as in 2D); hull geometry does not. Group-by = a 3D *color/orientation* mechanism, not a geometry mechanism. **[INF]**
4. **Distribution readout:** the explained-variance HUD (§2.2.8) + per-cluster node counts give the "way to determine distribution and clustering in 3D" the user asked for, without inventing new server queries. **[INF]**

---

## 3. Interaction design (mouse-first, per the app's standing rules)

Standing rules applied: every affordance needs **mouse + scroll + keyboard** paths; **one-action way back**; **selection drives the existing inspector tiers** (popover/dock/panel — unchanged).

**HIG anchor [DOC]:** Pointing devices (developer.apple.com/design/human-interface-guidelines/pointing-devices): *"On a Mac, people typically expect to combine a pointing device with a keyboard as they navigate apps"* and *"Provide a consistent experience in your app, whether people are using gestures, eyes, a pointing device, or a keyboard. People expect to move fluidly between multiple types of input."*

### 3.1 Camera: orbit / pan / zoom

- **[DOC]** RealityView on macOS ships a camera system: `RealityViewCamera.virtual` ("The camera that displays virtual RealityKit content", macOS 15+), `RealityViewCameraContent.camera` ("The active camera for the RealityKit scene") and — key for us — `RealityViewCameraContent.cameraTarget`: **"The entity which an orbit camera targets"** (macOS 15+; developer.apple.com/documentation/realitykit/realityviewcameracontent/cameratarget). I.e., the built-in virtual camera is an **orbit camera around a target entity**; we set the target to the graph root.
- **[GAP]** The docs do not enumerate the default mouse gestures of that orbit camera on macOS (drag-to-orbit, scroll-to-zoom, pan). **Spike #1** must verify. If defaults are insufficient, the **fallback is the "turntable" pattern**: keep the camera fixed and rotate/translate/scale the content root via SwiftUI gestures — fully documented building blocks: `DragGesture` (macOS 10.15+), `MagnificationGesture`/`MagnifyGesture` (macOS 10.15+; developer.apple.com/documentation/swiftui/magnificationgesture). **[INF]**
- **Scroll-wheel path:** **[GAP]** SwiftUI has no documented scroll-wheel gesture for non-scrolling content on macOS (the HIG pointing-devices page documents the scroll gesture as a system behavior, not a SwiftUI API). **[INF]** Plan an `NSViewRepresentable` event catcher (`scrollWheel(with:)` via AppKit, the framework the HIG itself links for macOS input: developer.apple.com/documentation/appkit/mouse-keyboard-and-trackpad) layered over/behind the RealityView to feed zoom; treat as Spike #2.
- **Keyboard paths:** menu-bar commands with shortcuts (per HIG macOS conventions): arrow keys orbit, ⌘↑/↓ or +/− zoom, option+arrows pan. Implemented as ordinary SwiftUI `.commands`/keyboard handling driving the same camera state — identical to the mouse path's model. **[INF]**
- **[DOC]** If custom camera math is ever needed: `PerspectiveCameraComponent` "defines a virtual camera and its controls" (macOS 10.15+; developer.apple.com/documentation/realitykit/perspectivecameracomponent); `Scene.raycast(origin:direction:length:query:mask:relativeTo:)` exists on macOS 10.15+ for manual picking if ever required (developer.apple.com/documentation/realitykit/scene). **[GAP]** Whether a custom `PerspectiveCameraComponent` entity is honored as the active camera by `RealityView` on macOS is not documented — this is Spike #1's second question.

### 3.2 Node picking (hit-testing)

- **[DOC]** The documented RealityView pattern: entities receive input via **`InputTargetComponent`** + **`CollisionComponent`**; SwiftUI gestures with **`targetedToEntity(_:)` / `targetedToAnyEntity()`** (both macOS 15+; developer.apple.com/documentation/swiftui/gesture/targetedtoentity(_:)) resolve the entity under the pointer; add **`HoverEffectComponent`** (macOS 15+) for hover highlight. Apple's Q&A: "the entity must have an InputTargetComponent… a CollisionComponent… the gesture must be targeted" (developer.apple.com/news/?id=prl6dp5r). WWDC25-274: *"on any entity that's the target of a gesture, also add both InputTargetComponent and CollisionComponent. This advice applies to both GestureComponent and the targeted gestures API."*
- **[DOC]** At macOS 26 there is also `GestureComponent` ("a component attaching a UI gesture to an entity", macOS 26+; developer.apple.com/documentation/realitykit/gesturecomponent) — per-entity gestures without view-level modifiers. Either API satisfies the rule; the targeted-gesture API (macOS 15+) is sufficient.
- **Design:** every node entity gets a small sphere collision shape (`ShapeResource`/`CollisionComponent`, macOS 10.15+) + `InputTargetComponent`; click = select (single), ⇧click = extend selection (parity with 2D); hover = `HoverEffectComponent` highlight. **[INF]**

### 3.3 Fit / Recenter — the "one-action way back"

- A **Fit** command (toolbar button + keyboard shortcut, e.g. ⌘0/F — matching the 2D Recenter/Fit) recenters the orbit target on the visible-graph centroid and restores the default distance/framing — the exact 3D analog of the 2D Fit. **[INF]**
- The 2D/3D toggle itself is the ultimate escape hatch (§5): one action returns to the familiar 2D layout with selection/filters intact. **[INF]**
- Popover tier: **[DOC]** `PresentationComponent`/`ViewAttachmentComponent` (in-scene popovers, WWDC25-274) are visionOS-26 components, **not available on macOS** — so the existing popover tier stays a plain SwiftUI popover anchored at the click point; dock/panel tiers are driven by app selection state, unchanged. **[INF]** (No scene-space API is needed for any tier.)

### 3.4 Performance envelope (300–1k nodes, ~2× links)

- **[GAP]** Apple documents **no numeric entity/draw-call limits** for RealityKit ("Improving the performance of a RealityKit app" is a *measurement* workflow — CPU/GPU utilization, plus `LevelOfDetailComponent` for LOD; developer.apple.com/documentation/realitykit/improving-the-performance-of-a-realitykit-app). Say so in the plan; don't promise numbers on Apple's behalf.
- **[INF]** What the docs do give us: instancing via `MeshInstancesComponent` (GPU data sent once — WWDC25-287), single-mesh links via `LowLevelMesh`, per-entity frustum culling, and antialiasing control via `RealityViewRenderingEffects` (macOS 15+). A ~305-node/~640-link scene of primitive spheres and one link mesh is far below any plausible ceiling; a 1k-node projection remains a trivial GPU load and a sub-second CPU layout.
- **[INF]** The real cost center is the *projection* (§2.2: ≈6×10⁸ FLOPs at n=1k, background thread) and rebuilding link geometry on filter/layout changes (debounced; recompute cached by content hash).

---

## 4. Integration scoping

### 4.1 View mode of the existing Graph destination — recommended

**[INF]** A **2D/3D toggle inside the existing Graph destination** (segmented control in the toolbar), not a new sidebar destination:

- Same data, same filters, same selection, same inspector tiers — a view *mode*, consistent with the HIG's expectation that people move fluidly between contexts without relearning navigation (Pointing devices, cited above).
- A new destination would duplicate the filter/search/selection plumbing and fragment inspector state for zero user gain; this is an optional lens on one document, and the document-style app pattern keeps it that way.

### 4.2 Feature carry-over matrix

| Feature | Carries to 3D? | Reasoning |
|---|---|---|
| Search | **Yes** — highlight matching nodes + Fit-to-match | Selection/search are view-independent app state. **[INF]** |
| Filters | **Yes** — dim/hide non-matching nodes & their links | Same state, different renderer. **[INF]** |
| Selection → popover/dock/panel | **Yes, unchanged** | Tiers are driven by selection state, not by the canvas. **[INF]** |
| Type coloring / group-by *coloring* | **Yes** | Color semantics port directly. **[INF]** |
| Group-by **hull overlays** | **No — stays 2D-only** | No 3D hull analog without a third-party convex-hull dep; replaced by cluster centroid markers + labels (§2.5) when grouping = semantic cluster. **[INF]** |
| 2D **bands** for non-embedded types | **No — replaced** | Hybrid structural placement (§2.3) is the 3D answer; bands are a 2D layout artifact. **[INF]** |
| Force-layout physics knobs | **No** | 3D positions are embedding-driven, not physics-driven; knobs would lie about what the view shows. **[INF]** |

### 4.3 Spec implications (draft text only — parent owns numbering)

- **New FR (draft) — "3D Semantic-Space View (optional)":**
  1. The Graph destination offers a 2D/3D view-mode toggle; default remains 2D. All 3D behavior in this FR is optional-at-runtime.
  2. Embedded nodes (Activities, Knowledge) are positioned by deterministic PCA (top-3 principal components) of their 768-dim embeddings; non-embedded nodes by seeded, deterministic structural gravity (§2.3). *3D layout is a pure function of (graph, embeddings, seed).*
  3. Every camera affordance (orbit, pan, zoom, fit) has mouse, scroll/trackpad, and keyboard paths; a single Fit action restores the default framing; the 2D toggle is always one action away.
  4. Node selection in 3D uses the same selection model as 2D and drives the same inspector tiers (popover/dock/panel), unchanged.
  5. Search and filters apply to the 3D view identically to 2D; group-by colors nodes but renders no hull geometry; semantic clusters render centroid markers + labels and an explained-variance readout.
  6. The 3D view must not depend on embedding coverage beyond the current embedded types.
- **Amendments (draft):** extend the determinism rule to 3-D layout ("same input → same scene; seeded only"); extend the interaction-rules FR with the camera-control paths; add an NFR for background projection compute (never on main thread; ≤~1s at 1k nodes; cached by content hash).

---

## 5. Embedding-coverage expansion — analyzed as a SEPARATE follow-up (not a prerequisite)

The user asked whether coverage should change. Analysis, **[INF]** throughout (domain judgment; no Apple docs bear on this):

**Per-type value of an embedding:**

| Type | Content available to embed | Signal quality | Verdict |
|---|---|---|---|
| Concept | label + description (real prose) | High — genuinely semantic text; typically hub nodes | **Worth embedding** (follow-up) |
| Project | label + description (prose) | Medium-high | **Worth embedding** (follow-up) |
| Artifact | Mostly a path string | Weak — a path embeds to near-arbitrary semantics | Not worth it; keep structural placement |
| Actor / Repository / Session | Thin identifiers/timestamps | Near-arbitrary — an embedding would *fabricate* a semantic position | Keep structural placement regardless |
| Activity / Knowledge | (already embedded) | — | Unchanged |

**Costs of expansion (per parent's context):** schema migration (003 via the existing migration framework) + TerminusDB vector-index reindex + write-path cost (embedding generation on every create/update of those types) + larger bulk-fetch payloads. **[INF]**

**A risk specific to PCA:** adding weak-signal vectors is not neutral — they participate in the covariance and can smear or rotate the principal components, degrading the *embedded* nodes' layout too. This argues for expanding only where text carries real signal (Concept, Project) and never for identifier-ish types. **[INF]**

**Recommendation:** **Do not make the 3D view depend on coverage.** The hybrid layout (§2.3) is designed so the view is complete and honest at today's coverage. As a **separate, later follow-up** — only after the 3D view ships and the hybrid layout proves itself on real data — expand to **Concept + Project only**, then A/B the projection quality (explained variance, cluster separation) before/after. The user's leaning (Concept + Project, after the 3D view proves the layout) is sound and this analysis supports it.

---

## 6. Risks + open questions (spike list)

1. **PCA fidelity [INF]:** top-3 PCs of 768-d text-embedding clouds often explain only ~10–30% of variance; neighborhoods can interpenetrate. Mitigations built into the design: cluster continent markers, explained-variance HUD, links always drawn (structure never disappears), and selection parity with 2D. **Spike:** compute variance profile on the real embedding dump before committing visuals.
2. **Geometry dissonance vs 2D:** the same node lives in different places in 2D (force) and 3D (semantic). The user gains: semantic neighborhoods become spatially visible — the thing force layout cannot show. Mitigation: one-toggle return, Fit, selection highlighting in both modes. **[INF]**
3. **Coverage reality:** only 2/8 types embedded; if non-embedded nodes dominate the graph, the "cloud" may be a minority of the scene. **Spike:** measure the embedded fraction on the current ~305-node graph; adjust shell/streamer visuals accordingly.
4. **RealityView orbit-camera defaults on macOS [GAP]:** docs define `cameraTarget` for an "orbit camera" but not its default mouse gestures; also unclear whether a custom `PerspectiveCameraComponent` entity is honored on macOS. **Spike #1** (small: one RealityView + sphere).
5. **Scroll-wheel zoom plumbing [GAP]:** no documented SwiftUI scroll gesture on macOS; plan the AppKit event-catcher. **Spike #2.**
6. **Link rendering:** no documented line primitive in RealityKit; LowLevelMesh segment approach must be validated for visual weight at 640 links (depth-cued thin quads vs per-link cylinder entities). **Spike #3** (can fold into #1).
7. **Targeted-gesture hit performance at ~1k entities:** entity targeting is documented, but docs are silent on interaction latency with ~1k small collision shapes. **[GAP]** Include in Spike #1's scale test.
8. **Compute policy:** full PCA recompute on graph/embedding change (never incremental — determinism); debounce + background; cache by content hash. **[INF]**
9. **Popover anchoring:** in-scene presentation components are visionOS-only **[DOC]** — popovers anchor at the click point (already the design; no projection math needed). If node-anchored labels/overlays are ever wanted, screen-projection must be hand-computed (no documented RealityKit project-to-screen API on macOS — **[GAP]**, avoid needing it).

---

## 7. Citation index (all verified December 2026)

**Apple documentation (developer.apple.com):**
- SceneKit framework & SCNView deprecated at 26.0 — /documentation/scenekit, /documentation/scenekit/scnview
- SceneView (SwiftUI) deprecated macOS 11–26 — /documentation/scenekit/sceneview
- RealityKit (macOS 10.15+) — /documentation/realitykit
- RealityView (macOS 15+; iOS/macOS initializers) — /documentation/realitykit/realityview
- RealityViewCamera .virtual (macOS 15+), .spatialTracking (iOS/iPadOS only) — /documentation/realitykit/realityviewcamera
- RealityViewCameraContent .camera, .cameraTarget ("the entity which an orbit camera targets"), .animate — /documentation/realitykit/realityviewcameracontent
- PerspectiveCameraComponent (macOS 10.15+) — /documentation/realitykit/perspectivecameracomponent
- Scene.raycast (macOS 10.15+) — /documentation/realitykit/scene
- InputTargetComponent, CollisionComponent, HoverEffectComponent (macOS 15+) — /documentation/realitykit/
- GestureComponent (macOS 26+) — /documentation/realitykit/gesturecomponent
- targetedToEntity(_:)/targetedToAnyEntity() (macOS 15+) — /documentation/swiftui/gesture/
- TextComponent, BillboardComponent (macOS 15+) — /documentation/realitykit/
- MeshResource (macOS 10.15+), MeshResource.generateSphere — /documentation/realitykit/meshresource
- LowLevelMesh (macOS 15+) — /documentation/realitykit/lowlevelmesh
- MeshInstancesComponent (macOS 26+) — /documentation/realitykit/meshinstancescomponent
- Low-level rendering ("when higher-level rendering does not give you the control you need") — /documentation/realitykit/low-level-rendering
- Improving the performance of a RealityKit app — /documentation/realitykit/improving-the-performance-of-a-realitykit-app
- DragGesture, TapGesture (macOS 10.15+); MagnificationGesture (macOS 10.15+, renamed MagnifyGesture 27.3) — /documentation/swiftui/
- Accelerate (macOS 10.3+; vDSP) — /documentation/accelerate, /documentation/accelerate/vdsp
- AppKit mouse/keyboard/trackpad — /documentation/appkit/mouse-keyboard-and-trackpad
- Metal — /documentation/metal

**WWDC sessions (developer.apple.com/videos):**
- WWDC25-288 "Bring your SceneKit project to RealityKit" — SceneKit officially deprecated across platforms; "not recommended" for new apps/updates; maintenance mode; RealityKit = "modern, general-purpose, high-level 3D engine"; Swift Charts renders 3D data visualizations with RealityKit.
- WWDC24-10103 "Discover RealityKit APIs for iOS, macOS, and visionOS" — RealityView on iOS/iPadOS/macOS with camera-mode controls.
- WWDC25-274 "Better together: SwiftUI and RealityKit" — targeted gestures API + GestureComponent; InputTarget+Collision advice; ViewAttachment/Presentation components are visionOS 26.
- WWDC25-287 "What's new in RealityKit" — MeshInstancesComponent GPU instancing + culling caveat; LowLevelMesh/LowLevelTexture; customPostProcessing (incl. Metal Performance Shaders) on macOS.
- WWDC23-10203 / 10080, Apple Q&A (developer.apple.com/news/?id=prl6dp5r) — entity-targeting gesture pattern.

**HIG (developer.apple.com/design/human-interface-guidelines):**
- Pointing devices — Mac users combine pointer + keyboard; consistent experience across input types.
- No macOS 3D-visualization HIG page exists (noted as [GAP]).
