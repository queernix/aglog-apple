# Testing aglog-apple

How the suites run — and the ONE rule that matters before running the live
tests on the HOST: **never point tests at the dogfood TerminusDB
(`127.0.0.1:6363` on the host)**.

## Layout

- `Tests/` — the `AglogTests` target (SwiftPM `swift test` and Xcode build the
  same sources). Unit/fixture suites run anywhere with no server. One file,
  `Tests/LiveConnectionTests.swift`, additionally needs the `aglog` binary and
  a TerminusDB instance — it SKIPs (prints a reason, passes vacuously) when
  either is unavailable, mirroring the core repo's `t.Skip` discipline.
- `UITests/` — the `AglogUITests` XCUI suite, run in the CI Tart VM via
  `tools/vm/vm-uitest.sh`.
- `ServerBinaryLocator` (spec FR-18) finds the `aglog` binary by probing
  `~/.local/bin` → `/opt/homebrew/bin` → `/usr/local/bin` → `PATH`. The core
  repo's `make install` does not cover those prefixes — copy it once:
  `install -m 0755 aglog ~/.local/bin/aglog`.

The standing build gate (no server needed):

```sh
xcodebuild -scheme Aglog -destination 'platform=macOS' -derivedDataPath build build
```

## The live tests' TerminusDB address

`Tests/LiveConnectionTests.swift` provisions a THROWAWAY database
(`aglog_test_apple_m1` — never `agentlog`, which is production), spawns its own
`aglog serve` child process on `127.0.0.1:18787` with a per-run random token,
exercises every endpoint through the typed `ApiClient`, then tears down (stop
serve, force-delete the throwaway DB, remove the temp dir).

Every TerminusDB contact the suite makes — the health probe, the `aglog` CLI
child processes (via `AGLOG_URL`), and the DB force-delete — goes through ONE
address, resolved once per run in this priority order:

1. launch argument `-aglog-live-test-terminus-url <host:port | http://host:port>`
2. environment variable `AGLOG_LIVE_TEST_TERMINUS_URL=<host:port | http://host:port>`
3. default `http://127.0.0.1:6363`

The run logs what it picked: `[live] TerminusDB endpoint: … (from …)`. A
MALFORMED override fails the suite loudly — it never silently falls back to
the default, because on the host that fallback address is dogfood.

### Why the default is 127.0.0.1:6363 — the CI-VM tunnel contract

Inside the CI Tart VM, `127.0.0.1:6363` is **not** the dogfood server. A
reverse SSH tunnel, started from the host,

```sh
ssh -f -N -R 6363:127.0.0.1:6364 admin@<vm-ip>
```

maps the VM's `127.0.0.1:6363` to the **host's isolated test TerminusDB**
(podman container `terminusdb-test`, `127.0.0.1:6364`). The VM's `aglog serve`
daemon and the live tests both address `:6363` in-VM, so every in-VM run
lands on the host's test instance — never on dogfood. That is why the default
is `6363`, and why it must stay `6363` byte-for-byte: in-VM runs set no
override. (`tools/vm/vm-uitest.sh` itself runs only the XCUI suite — the
live tests' in-VM reliance on `:6363` is this default plus the serve
daemon's own CLI default, exercised when `AglogTests` runs in-VM.)

On the **host**, the same address IS the live dogfood TerminusDB (its database
is `admin/agentlog` — production data). A host-side run with the default does
**not** skip — dogfood answers the health probe — and would provision and
force-delete throwaway databases ON the dogfood instance. **Never run the live
tests on the host without an explicit `AGLOG_LIVE_TEST_TERMINUS_URL`
override.**

### Host-side recipe: run the live tests against a throwaway stack

The backend repo's `tools/testenv` (`../aglog/tools/testenv`, podman-based)
manages test-only TerminusDB instances. It never touches the live `terminusdb`
container and refuses port 6363 by construction. Named instances get a
dedicated container and a localhost-only port in the 20000–39999 range (see
its `--help`); the unnamed default is `terminusdb-test` on `127.0.0.1:6364`.

```sh
# 1. Isolated throwaway instance (dedicated container + port).
../aglog/tools/testenv --instance apple-live up
# → prints its port, e.g. terminusdb-test-apple-live on 127.0.0.1:2xxxx

# 2. Run the live suite against it. The fixture spawns its own `aglog serve`
#    on :18787 with a per-run throwaway token — nothing else to start.
AGLOG_LIVE_TEST_TERMINUS_URL=127.0.0.1:2xxxx swift test --filter LiveConnectionTests

#    …or through Xcode (the env var propagates to the test process):
AGLOG_LIVE_TEST_TERMINUS_URL=127.0.0.1:2xxxx \
  xcodebuild -scheme Aglog -destination 'platform=macOS' -derivedDataPath build \
  test -only-testing:AglogTests/LiveConnectionTests

# 3. Teardown.
../aglog/tools/testenv --instance apple-live down --rm
```

Notes:

- The unnamed test instance `terminusdb-test` (`127.0.0.1:6364`) — the same
  instance the VM tunnel targets — also works
  (`AGLOG_LIVE_TEST_TERMINUS_URL=127.0.0.1:6364`). Prefer a **named** instance
  when a VM CI run may be in flight: in-VM runs of this same suite use the same
  throwaway DB name (`aglog_test_apple_m1`), and two simultaneous runs would
  delete it out from under each other.
- The suite's own safety nets still apply on the host: the throwaway DB is
  force-deleted on every exit path, `aglog serve` uses a per-run random token
  on port 18787, and the suite SKIPs when the binary, TerminusDB, or the port
  is unavailable.
- Port 6363 is never a valid host-side value: `tools/testenv` refuses to
  publish it, and the live tests expect it only through the in-VM tunnel.
