# aglog-apple

Native SwiftUI client for the **aglog Desktop API** (`aglog serve`), the JSON window onto
the agent-activity knowledge graph maintained by the [`aglog` CLI](https://github.com/queernix/aglog)
on TerminusDB. macOS first; **universal by design** — iPadOS/iOS targets join this
codebase later, so platform-specific code stays isolated (e.g. `Process`-based server
launching will live behind `#if os(macOS)` in `Support/`).

**License: GPL-3.0** (this repo). The vendored contract files under `Vendor/aglog-spec/`
come from the AGPL-3.0 core repo and are pinned at a commit recorded in
[`Vendor/README.md`](Vendor/README.md).

## Status — Milestone M1 (spec §6.3)

Scaffold + vendored contract + typed API client + fixture conformance tests + live
connection tests. Visual design (Liquid Glass pass, §6.1) starts in M2; M1 views are
deliberately plain.

- `App/Sources/` — typed wire models for every endpoint (spec §3.2), `AglogServicing`
  protocol (spec §6.5), `ApiClient` (URLSession + bearer auth + error-envelope
  decoding). No third-party dependencies.
- `App/Views/` — M1 shell: FR-1 sidebar placeholders + the connection surface
  (URL + bearer token entry, live `/meta` status, graph summary — FR-17).
- `App/Support/` — `AppConfig` (FR-19 persistence: base URL / binary path / default
  window in UserDefaults; **bearer token in Keychain**), `ServerBinaryLocator`
  (FR-18 GUI-PATH probing, pure + unit-tested).
- `Tests/` — Swift Testing. All 13 vendored fixtures decode with typed assertions;
  offline `ApiClient` tests via `URLProtocol` stub; live tests spin up a real
  `aglog serve` against a throwaway TerminusDB database (`aglog_test_apple_m1`,
  never the production `agentlog` DB) and tear it down afterwards.

## Build & test

Requires Xcode 26+, macOS 26 SDK, and (for the live tests only) TerminusDB at
`127.0.0.1:6363` plus an `aglog` binary findable by the FR-18 probe
(`~/.local/bin`, `/opt/homebrew/bin`, `/usr/local/bin`, then `PATH`).
Live tests skip (not fail) when those prerequisites are absent.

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
