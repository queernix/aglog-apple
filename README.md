# aglog-apple

Native SwiftUI client for the **aglog Desktop API** (`aglog serve`), the JSON window onto
the agent-activity knowledge graph maintained by the [`aglog` CLI](https://github.com/queernix/aglog)
on TerminusDB. macOS first; **universal by design** — iPadOS/iOS targets join this
codebase later, so platform-specific code stays isolated (e.g. `Process`-based server
launching will live behind `#if os(macOS)` in `Support/`).

**License: GPL-3.0** (this repo). The vendored contract files under `Vendor/aglog-spec/`
come from the AGPL-3.0 core repo and are pinned at a commit recorded in
[`Vendor/README.md`](Vendor/README.md).

## Status — Milestone M2 (spec §6.3)

M1 scaffold + vendored contract + typed API client + fixture conformance tests + live
connection tests, plus the M2 graph view: force-directed layout (`Support/ForceLayout`,
pure value type, unit-tested incl. a synthetic 1k-node NFR-1 perf bound), Canvas graph
rendering (FR-4: labeled circles colored by node type via asset-catalog colors with dark
variants; edges colored by rel), pan / pointer-anchored zoom / node drag / hover /
select (FR-5), toolbar time-window + type filters (FR-6), `.searchable` label search
with dimming (FR-7), and the trailing `.inspector` drill-down with breadcrumb stack
(FR-2), FR-21 research-telemetry fields (inspector-only) and verbatim raw-JSON
copy/export. Standard components only — Liquid Glass arrives free from
`NavigationSplitView`/system toolbar/`.searchable`/`.inspector` (§6.1).

- `App/Sources/` — typed wire models for every endpoint (spec §3.2), `AglogServicing`
  protocol (spec §6.5; `rawDocument(id:)` returns the verbatim `/doc` bytes for the
  FR-21 export), `ApiClient` (URLSession + bearer auth + error-envelope decoding).
  No third-party dependencies.
- `App/Views/` — `ContentView` (NavigationSplitView + destination wiring + shared
  selection), `SidebarView` (FR-1 destinations), `GraphView` (FR-4–FR-7 + NFR-4
  accessibilityChildren), `InspectorView` (FR-2 + FR-21 + raw-JSON export),
  `SettingsView` (FR-19). Timeline/Knowledge (M3) and Review (M4) render
  placeholders.
- `App/Support/` — `AppConfig` (FR-19; **bearer token in Keychain**),
  `ServerBinaryLocator` (FR-18 GUI-PATH probing), `ForceLayout` (deterministic
  Fruchterman–Reingold grid variant), `GraphModel`/`InspectorModel` (state matrix +
  pure filter/search/reference logic), `NodeTypeColor` (8 asset-catalog colors with
  system-palette fallbacks), `PasteboardWriter` (the one AppKit interop point).
- `Tests/` — Swift Testing. All 13 vendored fixtures decode with typed assertions;
  ForceLayout determinism/order-stability/disconnected-components/1k-perf suite;
  graph filter/search/view-model suite; inspector drill-down/FR-21-placement suite
  (all against stub `AglogServicing`); offline `ApiClient` tests via `URLProtocol`
  stub; live tests spin up a real `aglog serve` against a throwaway TerminusDB
  database (`aglog_test_apple_m1`, never the production `agentlog` DB) and tear it
  down afterwards — the M2 filter re-query and raw-`/doc` paths run live too.

## Build & test

Requires Xcode 26+, macOS 26 SDK, and — for the live tests only — a TerminusDB
instance plus an `aglog` binary findable by the FR-18 probe
(`~/.local/bin`, `/opt/homebrew/bin`, `/usr/local/bin`, then `PATH`).
Live tests skip (not fail) when those prerequisites are absent. The live
suite's TerminusDB address resolves per run (launch argument
`-aglog-live-test-terminus-url`, env `AGLOG_LIVE_TEST_TERMINUS_URL`, default
`127.0.0.1:6363` — the CI-VM tunnel view): **on the host the default is the
live dogfood server, so always pass an explicit override** — see
`docs/testing.md` for the tunnel contract and the isolated throwaway-stack
recipe. A malformed or present-but-empty override fails the suite loudly
rather than falling back to the default.

```bash
cd aglog-apple
xcodebuild -scheme Aglog build
xcodebuild -scheme Aglog test
```

> Verified: `build` succeeds headless (exit 0, 2026-12-02). `test` execution
> requires a GUI login session — the `testmanagerd` LaunchAgent doesn't
> register over headless SSH; the same suites run headless via `swift test`
> (29/29, run twice: implementer + parent).

Or open `Aglog.xcodeproj` and ⌘R the **Aglog** scheme: enter the server URL
(default `http://127.0.0.1:8787`) and optional token, watch the status indicator
flip when `aglog serve` starts/stops, and see the graph node/link counts.

## Vendoring the contract

`Vendor/aglog-spec/` holds `desktop-app.md` (the binding wire contract) and the 13
byte-exact conformance fixtures (spec §3.3), copied verbatim from the core repo at the
pinned commit in `Vendor/README.md`. Every fixture test decodes **only** the vendored
copies — there is zero build/test-time dependence on the core repo checkout. Bump the
pin (and the checksum manifest) whenever the spec's §8 changelog grows.
