# aglog-apple roadmap

> Extracted 2026-12-09 from the master plan (Phase 6, Step 2g / 2g-2, POST-REBOOT items), the advisory layout design pass, and the project worklog; refreshed 2026-12-10 after the migration-008 contract adoption landed and the live DB was migrated; refreshed 2026-12-22 after the FR-18 launch affordance, binary picker, perf hotfix, and serve token-transport landings. History stays in the worklog; this file tracks forward work only.
> **State as-of 2026-12-22 ~15:00 EST:** the migration-008 wire contract is ADOPTED (`1c8189c`; NodeType 12, LinkRel 21; the live dogfood DB is 008-migrated). The FR-18 server-launch affordance has landed — Settings > Launch starts a private `aglog serve` on a dynamic port (lifecycle-hardened; runtime endpoint never persisted) — plus the native Settings binary picker, the Xcode-27.2 perf-audit hotfix (missing-class crash guard, populated-only-after-layout, live-update stability), and the serve token transport switch to the `AGLOG_TOKEN` child environment (never argv; inheritance scrub). The fork `queernix/aglog-apple` is pushed through `8f77f4b`; the running bundle is user-verified (2026-12-22). Test posture: 498 tests / 59 suites, one documented load flake (`synthetic1k` timing gate, green isolated). The design docs, glassprobe, and VM harness live in-repo (`docs/design/`, `tools/glassprobe/`, `tools/vm/`).

Scope: the native SwiftUI client (macOS now; universal by design) — everything downstream of the vendored wire contract (`Vendor/aglog-spec/`, pinned per `Vendor/README.md`).

Status markers: **[next]** ready when prerequisites land · **[queued]** scoped, unscheduled · **[open call]** awaiting a user decision · **[designed]** advisory design complete, no code, awaiting go · **[future]** user-directed, deliberately unscheduled · **[standing]** process rule, not a task.

## Now

- **Timeline-recovery follow-ups [queued]** (recorded propose-only after the freeze root-cause): the graph surface does not reload on a poll-driven reconnect; `retryTimeline()` flips a non-preserving loading skeleton over stale content; optional coalescing of epoch/reconnect duplicate fetches.

## Queued

- **Inspector `locator` fact (adoption-review follow-up)** — `AglogDocument` decodes only `path`; post-007 Artifact docs silently lose the inspector "Path" fact (bounded by FR-21 raw-JSON export + the graph-label fallback). Decode `locator`, render it as the artifact Path fact, keep `path` for Repository docs; the unreachable `?? .concept` fallback comments at `GraphAggregation.swift:218/298` ride along.
- **M4 client milestone** (spec desktop-app.md M4, FR-13–FR-20) — remaining scope: review findings, link dialog + apply, empty/error states, a11y + Liquid Glass checklists; the shipped Review destination renders an "in development" placeholder. The server launch affordance (FR-18) has landed (Settings > Launch; commits `505dd55` + `18f540e` + the binary picker `048ae23`; token transport `8f77f4b`). Includes the M4 distribution decision (macOS app distribution — decide at M4 per the master plan).
- **Perf program remainder [open call]** — the crash/loading/live-update hotfix landed (`b088bab`, review-gated). Still proposed from the Xcode 27.2 audit, awaiting a go: cached render snapshot, per-frame pan/hover cost work (Debug 25–31 ms/event measured; reviewer-measured Release `-O`: ~3× per-frame, ~28× layout), perf gates, Release `-O` launcher decision.
- **UITest click/menu-synthesis failures (~6 tests, one class)** — root blocker: screen-space AX-overlay mismatch (synthesized node presses land nowhere near rendered nodes; the popover/escalate families). Remediation directions: state injection for test setup (launch arguments/defaults instead of menu clicks), structural fallback for the dataset menu (enabled-state/position identification, no titles), hardware-session classification for pure popover/window-shape tests.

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
- **UDS serve transport [future]** — the backend landed `--unix-socket` (core PR #11); the client deliberately rides TCP + `AGLOG_TOKEN` env today. Client-side UDS support is now unblocked (user-directed decision).

## Testing infrastructure

- The VM UI-test harness and glassprobe now live in this repo (`tools/vm/`: `vm-uitest.sh`, `start-aglog-ci.sh`; `tools/glassprobe/`); the live-test backend targeting landed with the tunnel contract documented in `docs/testing.md` (endpoint resolves once per run: launch arg > env > byte-identical CI default).
- **Media disposition [open call]** — `tart-vm.ip`, the `vm-*` media, and the glassprobe evidence directory (captures/sweeps/.build) remain in `aglog-artifacts/`; keep or prune.
- **[standing] Glass-fidelity boundary policy** — VM framebuffer verdicts are valid for structure/content/pixels; material claims (vibrancy, translucency) only on real hardware.
