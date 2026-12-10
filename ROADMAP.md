# aglog-apple roadmap

> Extracted 2026-12-09 from the master plan (Phase 6, Step 2g / 2g-2, POST-REBOOT items), the advisory layout design pass, and the project worklog; refreshed 2026-12-10 after the migration-008 contract adoption landed and the live DB was migrated. History stays in the worklog; this file tracks forward work only.
> **State as-of 2026-12-10 ~14:00 EST:** the migration-008 wire contract is ADOPTED — `1c8189c` (NodeType 12, LinkRel 21; the vendored pin is the post-trailer-sweep `9caf56f`) — and the live dogfood DB is 008-migrated (user go, full §6.4 discipline; the wire census verified Provider/Model/ModelUsage/AgentHarness live with `provider`/`model`/`instance_of` on `/api/v1/graph`). The design docs, glassprobe, and VM harness live in-repo (`docs/design/`, `tools/glassprobe/`, `tools/vm/`).

Scope: the native SwiftUI client (macOS now; universal by design) — everything downstream of the vendored wire contract (`Vendor/aglog-spec/`, pinned per `Vendor/README.md`).

Status markers: **[next]** ready when prerequisites land · **[queued]** scoped, unscheduled · **[open call]** awaiting a user decision · **[designed]** advisory design complete, no code, awaiting go · **[future]** user-directed, deliberately unscheduled · **[standing]** process rule, not a task.

## Now

- **Timeline-recovery follow-ups [queued]** (recorded propose-only after the freeze root-cause): the graph surface does not reload on a poll-driven reconnect; `retryTimeline()` flips a non-preserving loading skeleton over stale content; optional coalescing of epoch/reconnect duplicate fetches.

## Queued

- **Inspector `locator` fact (adoption-review follow-up)** — `AglogDocument` decodes only `path`; post-007 Artifact docs silently lose the inspector "Path" fact (bounded by FR-21 raw-JSON export + the graph-label fallback). Decode `locator`, render it as the artifact Path fact, keep `path` for Repository docs; the unreachable `?? .concept` fallback comments at `GraphAggregation.swift:218/298` ride along.
- **M4 client milestone** (spec desktop-app.md M4, FR-13–FR-20) — review findings, link dialog + apply, server launch affordance, empty/error states, a11y + Liquid Glass checklists; the shipped Review destination renders an "in development" placeholder. Includes the M4 distribution decision (macOS app distribution — decide at M4 per the master plan).
- **UITest click/menu-synthesis failures (~6 tests, one class)** — root blocker: screen-space AX-overlay mismatch (synthesized node presses land nowhere near rendered nodes; the popover/escalate families). Remediation directions: state injection for test setup (launch arguments/defaults instead of menu clicks), structural fallback for the dataset menu (enabled-state/position identification, no titles), hardware-session classification for pure popover/window-shape tests.
- **README refresh** — the Status section still describes M2; the shipped surface is far past it (Knowledge viewer, type-aware inspector, revision pinning, identity display, the 008 node types).

## Designed — awaiting go (`docs/design/layout-workstream.md` — in-repo, advisory, no code)

- Gravity-weighted layout
- Elastic drag-with-neighborhood ("bring directly connected nodes along, with some stretch")
- Multi-select: marquee + ⌘-click
- Selectable orientation bias (horizontal preference for ultrawide displays)
- Sequential edge navigation

## Planned features (user-directed, unscheduled)

- **Temporal timeline graph view** (plan Step 2g-2) — a new view distinct from the M3 Timeline table: time axis plus a second dimension TBD (lanes by session/actor/project/kind, or a continuous coordinate), PCB-style orthogonal/45° routed edges, edge pruning independent of node visibility, user-selectable horizontal/vertical orientation (persisted). Open design questions: second dimension, undated-node lanes, routing algorithm, destination vs mode, performance at live corpus sizes, accessibility. Design pass + routing spikes before any spec/TDD.
- **Timeline table expansion** — rows expand to the type-aware detail surface (mouse + keyboard; expansion state survives refresh); double-clicking a knowledge callout opens the Knowledge destination and reveals/selects the entry.
- **3D graph view** (plan Step 2g) — RealityKit via SwiftUI `RealityView` (SceneKit deprecated at macOS 26.0); hybrid placement: embedded nodes as PCA anchors, non-embedded via deterministic structural gravity; a 2D/3D toggle inside the existing Graph destination. Full design: `docs/design/3d-view.md` (in-repo).
- **Client-side caching** (POST-REBOOT board) — cache by commit id and/or (endpoint, revision, params), invalidated honestly on writes (a revision change invalidates atomically); ETag as an alternative. Design pass before code.
- **Parent-child client-side edge styling** — directed-edge styling or a containment presentation for the parent-child project relationships once the backend lands them (tracked backend-side under Future).

## Testing infrastructure

- The VM UI-test harness and glassprobe now live in this repo (`tools/vm/`: `vm-uitest.sh`, `start-aglog-ci.sh`; `tools/glassprobe/`); the live-test backend targeting landed with the tunnel contract documented in `docs/testing.md` (endpoint resolves once per run: launch arg > env > byte-identical CI default).
- **Media disposition [open call]** — `tart-vm.ip`, the `vm-*` media, and the glassprobe evidence directory (captures/sweeps/.build) remain in `aglog-artifacts/`; keep or prune.
- **[standing] Glass-fidelity boundary policy** — VM framebuffer verdicts are valid for structure/content/pixels; material claims (vibrancy, translucency) only on real hardware.
