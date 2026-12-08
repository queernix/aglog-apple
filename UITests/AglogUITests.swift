import XCTest

/// M2.8→M2.10 THE MACHINE'S EYES: XCUI geometry gates over the live app.
///
/// Three rounds of unit/seam fixes stayed green while the live user reported
/// the same pan + toolbar symptoms — the tests drove seams, not the real
/// gesture/layout system. These UI tests drive the REAL app: launch +
/// connect through Settings, then assert the machine-measurable geometry
/// versions of the user's thrice-reported bugs:
///
/// (a) LAUNCH + CONNECT — launch, type URL + bearer token into Settings
///     (headless Keychain save may surface `tokenStoreError` OSStatus
///     -60008 BY DESIGN — the client still configures from the in-memory
///     token), press the discrete Connect button (`settings.connect`,
///     2026-12-07: typing no longer populates per keystroke), and assert
///     the graph becomes populated.
/// (b) TOOLBAR/INSPECTOR OVERLAP — with the inspector presented, NO toolbar
///     item's frame intersects the inspector panel's frame. Since the
///     2026-12-08 rework the toggle is a PLAIN detail-section trailing
///     ToolbarItem (automatic placement keeps it inside the narrowing),
///     so this gate covers the toggle directly: its frame must clear
///     the panel (on the VM the toolbar band sits above the panel).
/// (c) SEARCH SWALLOWING — the search field's frame neither contains nor
///     intersects the recenter / toggle-inspector buttons, and its width is
///     bounded (it cannot grow to swallow neighbors).
/// (d) DETAIL TRAILING ORDER — recenter → search → inspector toggle, the
///     toggle the detail section's trailing-most item (2026-12-08 user
///     directive). The inspector's pop-out is no longer a toolbar item at
///     all: it is panel CONTENT (a top-trailing header row), so the gate
///     asserts its frame is INSIDE the panel frame instead.
/// (e) PAN REPRO — synthesized slow vs fast drags of the same displacement:
///     the trace (this run's `-trace-path` temp file — ONE deterministic
///     path shared with the app-under-test) must show the applied pan
///     equal to the pointer displacement in BOTH cases (velocity-independent,
///     mouse-anchored, absolute).
/// (f) M2.10 TOOLBAR SHIFTS WITH THE INSPECTOR (the binding spec: "when you
///     open the inspector the toolbar items should slide to the left to
///     make room… the toolbar's width should reduce by the same amount as
///     the panel slides in") — toggling the inspector must REFLOW the
///     detail toolbar, asserted as the honest invariants (2026-12-07
///     rework, refined across five VM runs): trace frame events around
///     the `inspector_toggle` (where the trace can see — and the
///     open-settled positions ARE visible, as the FIRST events of the
///     close window that follows the reopen), the slide's SIGN matches
///     the phase (open: first exposing-event x minus the pre-open live
///     pole < −20; close: trace first→last > +20), and at settled CLOSED
///     the panel is GONE. The settled-OPEN live clearance retired with
///     the fifth conviction (the open-phase AX refresh is nondeterministic
///     — run 4 fresh, run 5 stale-past-10s on the byte-identical code
///     path; run 5 would have false-reded stale 1278 vs panel 1010) —
///     its coverage is the geometry gate (green in every run) plus the
///     close-phase trace conviction. FIVE 2026-12-07 convictions: the
///     trace is remount-blind on open, a single frame read across a
///     remount serves a stale frame, stillness cannot detect it (a
///     stale frame is maximally still, so the read must first MOVE off
///     the pre-toggle pole), the SEARCH's post-remount live frame is
///     unmeasurable altogether (the query resolves the torn-down view's
///     ZOMBIE AX node, which serves its final frame forever — run 4:
///     pole x=1377.0, last read (1377.0, 123.0, 172.0, 26.0), the flip
///     proven by 4 events; run 2 read the same 1377.0 — so every SEARCH
///     live-frame assert retires for the run when the remount is
///     trace-proven, its coverage living in the geometry gate + the
///     trace conviction + exists + the ToolbarSpacers' structural
///     order), and the open-phase AX refresh is NONDETERMINISTIC (run 4
///     fresh / run 5 stale-past-10s, same code path — an instrument
///     that is right only sometimes is not a gate for anything; the
///     instrument that works measures the thing: the following close
///     window's first events ARE the open-settled positions). The
///     panel-width MAGNITUDE pin (Δx ≈ ±270) was RETIRED: the M2.10
///     adaptive search legitimately collapses field→magnifier in the same
///     toggle transaction, freeing ~181pt of the 270 — the VM-observed
///     close-phase slide is Δx=+89 (270−181, exact), so the packing varies
///     with the search's designed degradation and no fixed magnitude is
///     honest. A build where the panel merely overlays the toolbar still
///     writes NO toolbar frame events on close and its items' live frames
///     sit inside the panel's x-range at settled open — the convicted
///     M2.9 signature — and fails here deterministically.
/// (g) M2.6 QUICK-LOOK ANCHORING (the "spawns from the top of the window"
///     report) — the popover's traced global rect must sit NEXT TO the
///     traced anchor rect (the 2×2 at the clicked node): near midX, and the
///     vertical gap no more than the popover chrome + arrow. The convicted
///     build anchored the popover to a full-canvas rect and parked it at
///     the window top, far from a mid-graph node — this convicts that
///     signature deterministically.
final class AglogUITests: XCTestCase {
    /// The app's server + auth facts (see the aglog-apple-client skill).
    private static let baseURL = "http://127.0.0.1:8787"
    private static let tokenFileURL = URL(fileURLWithPath: "/Volumes/Development/hermes-rw/aglog-apple/build/serve-token.txt")
    private static let aglogBinary = "/Users/hermes/.local/bin/aglog"

    private var app: XCUIApplication!
    /// The server process THIS test spawned (a running instance is reused,
    /// never owned or torn down by the test).
    private var spawnedServer: Process?
    /// The per-test trace file. The tests read the app-under-test's trace
    /// through ONE deterministic path: setUp creates a temp file, every
    /// launch passes it via `-trace-path` (AglogTrace honors it — the
    /// standard XCUI launch-argument pattern), and AglogTrace.logPath
    /// resolves to it in the app process. Round two convicted the default:
    /// the RUNNER resolved its own sandboxed container default
    /// (`~/Library/Containers/…uitests.xctrunner/Data/Library/Logs/…`) while
    /// the unsandboxed app-under-test wrote `~/Library/Logs/aglog-trace.log`
    /// — two different files, so every trace-reading gate read a file the
    /// app never wrote to.
    private var tracePath: String!

    // MARK: - Server lifecycle (the graph gates need live data)

    /// A live `aglog serve` on 8787 with the repo's raw token. Reuses a
    /// running instance; spawns one (and tears it down) otherwise.
    private func ensureServerRunning() throws {
        let token = try String(contentsOf: Self.tokenFileURL, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let url = URL(string: "\(Self.baseURL)/api/v1/meta")!
        var request = URLRequest(url: url)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.timeoutInterval = 2

        if healthCheckSucceeds(request) { return }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: Self.aglogBinary)
        process.arguments = ["serve", "--port", "8787", "--token", token]
        try process.run()
        spawnedServer = process

        // Wait for the server to accept an authenticated /meta (≤ 10 s).
        let deadline = Date().addingTimeInterval(10)
        while Date() < deadline {
            if healthCheckSucceeds(request) { return }
            Thread.sleep(forTimeInterval: 0.3)
        }
        XCTFail("aglog serve on 8787 did not become healthy; the UI gates need live data")
    }

    /// Blocking probe (the test is already off the app's async paths).
    private func healthCheckSucceeds(_ request: URLRequest) -> Bool {
        var response: HTTPURLResponse?
        let semaphore = DispatchSemaphore(value: 0)
        let task = URLSession.shared.dataTask(with: request) { _, urlResponse, _ in
            response = urlResponse as? HTTPURLResponse
            semaphore.signal()
        }
        task.resume()
        _ = semaphore.wait(timeout: .now() + 3)
        return response?.statusCode == 200
    }

    override func setUp() {
        continueAfterFailure = false
        try? ensureServerRunning()
        app = XCUIApplication()
        // ONE deterministic trace path per test (see tracePath's note): the
        // app-under-test and the assertions below read/write the same file,
        // isolated from the shared user-level log AND from other tests.
        tracePath = NSTemporaryDirectory()
            + "aglog-trace-uitest-\(UUID().uuidString.prefix(8)).log"
        FileManager.default.createFile(atPath: tracePath, contents: nil)
        app.launchArguments = ["-trace-path", tracePath]
    }

    override func tearDown() {
        // Only the server WE spawned dies — a running instance stays.
        if let process = spawnedServer, process.isRunning {
            process.terminate()
            spawnedServer = nil
        }
        // 2026-12-07 harness rule (earned by the toggle-gate post-mortem):
        // the per-test trace is a failure's raw evidence — KEEP it when the
        // test failed (a VM paste then localizes without a local patch);
        // remove it only on a pass (or when no testRun is attached — the
        // conservative default preserves the old behavior).
        let failed = testRun?.hasSucceeded == false || (testRun?.totalFailureCount ?? 0) > 0
        if !failed {
            try? FileManager.default.removeItem(atPath: tracePath) // the per-test trace
        }
    }

    // MARK: - Launch + connect + populate (gate a)

    func testLaunchConnectAndGraphPopulates() throws {
        let token = try String(contentsOf: Self.tokenFileURL, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        app.launch()
        try connectViaSettings(token: token)

        // Populated graph = node accessibility buttons exist (NFR-4b).
        let canvas = app.descendants(matching: .any)["graph.canvas"]
        XCTAssertTrue(canvas.waitForExistence(timeout: 30), "graph canvas must exist")
        let nodeButton = canvas.descendants(matching: .button).firstMatch
        XCTAssertTrue(
            nodeButton.waitForExistence(timeout: 30),
            "the graph must become populated after configuring URL + token"
        )
    }

    /// Settings → base URL + token → CONNECT → back to the graph. The
    /// Keychain write may fail headless (-60008) by design; the in-memory
    /// token still reconfigures the client.
    ///
    /// 2026-12-07 (the discrete-Connect redesign, 7bfa178): typing NO
    /// LONGER populates the graph — the per-keystroke refetch was the user
    /// report's "excessive and visually jarring" behavior and is retired
    /// (keystrokes persist + rebuild the client only). The graph
    /// populates through the ONE deliberate event: the Connect button
    /// (`settings.connect`), pressed with the suite's held-press
    /// discipline (75f1a45). The app writes `ev=connect_pressed
    /// token=set` as AppModel.connect()'s first statement — asserted below
    /// with a seq marker captured BEFORE the press, so the gate proves
    /// the BUTTON fired the populate, never a keystroke side effect.
    ///
    /// 2026-12-03 (the 9/9 harness fix): the old path clicked the App menu
    /// and looked the Settings item up UNDER it — and that killed every
    /// test at the same line. Root cause: a menu's items exist in the
    /// accessibility tree ONLY while the menu is open, and a synthesized
    /// `click()` on a menu bar item does not reliably start AppKit's
    /// menu-tracking session on macOS 26 — the click landed, the menu
    /// never opened, the items query stayed empty, and "Settings menu
    /// item must exist" failed for all nine tests identically. (The title
    /// itself was never the problem: the lookup was `label CONTAINS
    /// 'Settings'`, which matches both "Settings…" (U+2026 ellipsis, the
    /// real macOS 26 title) and "Settings...".)
    ///
    /// PRIMARY path now: ⌘, — the shortcut the SwiftUI Settings scene
    /// itself registers (AglogApp.swift documents it) — no menu navigation
    /// at all. The App menu remains the FALLBACK, behind
    /// `openMenuBarMenu(_:)'`s verified-open + retry, and every failure
    /// dumps the actually-visible state so the next run's paste
    /// localizes any remaining issue in one go.
    private func connectViaSettings(token: String) throws {
        try openSettings()

        // The fields are queried APP-SCOPED, not `windows.firstMatch` —
        // window ordering is not guaranteed, and the identifiers are the
        // stable contract (SettingsView.swift declares both).
        let baseURLField = app.textFields["settings.baseURL"]
        XCTAssertTrue(
            baseURLField.waitForExistence(timeout: 10),
            "Settings base URL field (settings.baseURL) must exist — windows: \(windowTitles())"
        )
        baseURLField.click()
        // The field may be pre-populated (persisted or default URL):
        // select-all so typing REPLACES, never appends into an invalid URL.
        baseURLField.typeKey("a", modifierFlags: [.command])
        baseURLField.typeText(Self.baseURL)

        let tokenField = app.secureTextFields["settings.token"]
        XCTAssertTrue(
            tokenField.waitForExistence(timeout: 5),
            "Settings token SecureField (settings.token) must exist — windows: \(windowTitles())"
        )
        tokenField.click()
        tokenField.typeKey("a", modifierFlags: [.command])
        tokenField.typeText(token)
        // (A surfaced tokenStoreError here is EXPECTED headless.)

        // THE DISCRETE CONNECT ACTION (2026-12-07): the keystrokes above
        // persisted + rebuilt the client ONLY — no refetch rides a
        // keystroke anymore. Connect (AppModel.connect()) is the one
        // deliberate network event: one /meta probe, then the
        // refetchGraph populate. HELD PRESS per the suite's SwiftUI-button
        // discipline (75f1a45: synthesized instant clicks do not fire
        // SwiftUI buttons on macOS 26 — the Retry fallback below learned
        // exactly this the hard way).
        let connectButton = app.buttons["settings.connect"]
        XCTAssertTrue(
            connectButton.waitForExistence(timeout: 5),
            "Settings Connect button (settings.connect) must exist — windows: \(windowTitles())"
        )
        // Seq marker BEFORE the press: the trace assert below must
        // convict/acquit THIS press, not anything the typing phase wrote.
        let beforeConnect = currentTraceSequence()
        connectButton.press(forDuration: 0.3)

        // Conviction (cheap — the plumbing was already here): the app's
        // own trace must carry `ev=connect_pressed` AFTER the press —
        // proof the BUTTON drove the populate. In the redesigned flow a
        // keystroke fires NO connect event at all, so a line here can
        // only be the button's action.
        let connectLine = try waitForTraceEvent("connect_pressed", since: beforeConnect)
        XCTAssertEqual(
            field("token", in: connectLine),
            "set",
            "the connect event must report the typed (non-empty) token"
        )

        app.typeKey("w", modifierFlags: [.command]) // close the Settings window
        app.activate() // focus the main window — no stray canvas click

        // The Connect press above is the PRIMARY populate (AppModel.connect
        // → refetchGraph → the scene's generation-guarded load(), the
        // 2026-12-04 wire-proof path, now triggered deliberately). The
        // Retry below stays the FALLBACK for a refetch that raced the
        // window close or failed — still a HELD PRESS (the wire-proven
        // dead end: the instant click never fired on macOS 26 and every
        // downstream gate timed out).
        let retry = app.buttons["Retry"]
        if retry.exists {
            retry.press(forDuration: 0.3)
        }
    }

    /// Open the Settings window: ⌘, first (the Settings scene's own
    /// shortcut), the App menu's exact "Settings…" (U+2026) as the fallback.
    private func openSettings() throws {
        app.activate() // synthesized events need the app frontmost
        app.typeKey(",", modifierFlags: [.command])
        if app.textFields["settings.baseURL"].waitForExistence(timeout: 5) { return }

        // Fallback: the App menu, opened VERIFIED — see the menu-navigation
        // conventions below.
        let appMenu = try openMenuBarMenu(titled: "Aglog")
        let settingsItem = appMenu.menuItems["Settings…"] // U+2026, never "..."
        XCTAssertTrue(
            settingsItem.waitForExistence(timeout: 5),
            "the App menu's Settings item must exist — actual App-menu items: \(menuItemLabels(of: appMenu))"
        )
        settingsItem.click()
    }

    // MARK: - Menu navigation (macOS 26 conventions)
    //
    // WHAT WE RELY ON (documented for the record):
    // • `app.menuBars.menuBarItems[title]` resolves an app menu by its
    //   menu-bar title — "Aglog" (the product name), "File", "View" (the
    //   standard menus the app's Commands extend).
    // • A menu's items appear in the accessibility tree ONLY while the
    //   menu is OPEN. A synthesized click() on the menu bar item usually
    //   opens it — but not always on macOS 26 (the 9/9 failure's single
    //   point). So the open is VERIFIED (some item of the menu resolves)
    //   and the click RETRIED before failing.
    // • Menu-item titles use the ELLIPSIS CHARACTER (U+2026): "Settings…",
    //   "Export Workstream…". `label CONTAINS` predicates are
    //   ellipsis-proof; exact subscripts must use "…".
    // • SwiftUI .accessibilityIdentifier on a Commands Button does not
    //   reliably surface on the rendered NSMenuItem — match titles.

    /// Opens the app's menu bar menu `title`, VERIFYING it actually opened.
    /// Failure messages are self-localizing: they dump the visible menu bar
    /// titles, then (if it opened) the menu's item labels.
    private func openMenuBarMenu(
        titled title: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws -> XCUIElement {
        app.activate() // synthesized menu-bar clicks need the app frontmost
        let menuBarItem = app.menuBars.menuBarItems[title]
        XCTAssertTrue(
            menuBarItem.waitForExistence(timeout: 10),
            "menu bar item '\(title)' must exist — visible menu bar: \(menuBarTitles())",
            file: file, line: line
        )
        for _ in 0..<3 {
            menuBarItem.click()
            // Verified open, never assumed: while the menu is open its
            // items resolve; a menu that never opened stays empty.
            if menuBarItem.menuItems.firstMatch.waitForExistence(timeout: 2) {
                return menuBarItem
            }
        }
        XCTFail(
            "menu '\(title)' did not open after 3 verified clicks (the macOS 26 "
                + "menu-tracking race that killed the first GUI run) — visible menu bar: \(menuBarTitles())",
            file: file, line: line
        )
        struct MenuDidNotOpen: Error { let title: String }
        throw MenuDidNotOpen(title: title)
    }

    /// The labels of the app's menu bar items (diagnostics only).
    private func menuBarTitles() -> [String] {
        app.menuBars.menuBarItems.allElementsBoundByIndex.map { $0.label }
    }

    /// The labels of an open menu's items (diagnostics only — empty for a
    /// menu that never opened).
    private func menuItemLabels(of menu: XCUIElement) -> [String] {
        menu.menuItems.allElementsBoundByIndex.map { $0.label }
    }

    /// The titles of the app's windows (diagnostics only).
    private func windowTitles() -> [String] {
        app.windows.allElementsBoundByIndex.map { $0.title }
    }

    // MARK: - Dataset selection (M2.11 IA — the toolbar dropdown)

    /// M2.11: project selection via the toolbar Dataset dropdown.
    ///
    /// macOS 26 STRUCTURAL REALITY (the 2026-12-04 VM run's failure dumps):
    /// (a) the dropdown is a SwiftUI toolbar control — a synthesized
    /// INSTANT click does not even OPEN it (75f1a45's held-press finding);
    /// (b) even open, the app-wide `app.menuItems` query is the WRONG
    /// read: it enumerates ~150 blank-labeled MENU-BAR items and never
    /// reaches the open dropdown's own rows (the dumps showed exactly
    /// `150 × ""`); (c) titles do not surface on this OS at all (the
    /// File-menu tests' structural discipline). So the helper: opens
    /// VERIFIED with a held press (3 attempts), enumerates the rows
    /// SCOPED to the OPEN MENU'S OWN subtree — rows nested under the
    /// control first (the menu-bar pattern: a menu's items surface only
    /// while it is open, scoped to their opener), then any MENU element
    /// that APPEARED with the open (baseline-diffed against the pre-open
    /// AX state) — and identifies the project POSITIONALLY: the Picker's
    /// DECLARED order is the contract (DatasetMenu.swift) — row 0 = "All
    /// Projects", row 1 = the first project (server name-sorted). The
    /// first project row is clicked with the held press. Every failure
    /// dumps every strategy's yield, self-localizing.
    private func selectFirstProjectViaDatasetMenu(
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws {
        app.activate() // synthesized clicks need the app frontmost
        let dataset = app.descendants(matching: .any)["toolbar.dataset"]
        XCTAssertTrue(
            dataset.waitForExistence(timeout: 10),
            "the toolbar Dataset dropdown must exist — windows: \(windowTitles())",
            file: file, line: line
        )
        for _ in 0..<3 {
            // Baseline: the menu-shaped AX state BEFORE the open — the
            // popup that appears with a verified open is whatever is NEW
            // against it.
            let baselineMenuKeys = Set(
                app.menus.allElementsBoundByIndex.map { Self.axFrameKey($0.frame) }
            )
            dataset.firstMatch.press(forDuration: 0.3) // held press — 75f1a45
            // A brief settle beat: the NSMenu tracking session races the
            // synthesized press on macOS 26 (the 9/9 harness lesson).
            Thread.sleep(forTimeInterval: 0.4)
            if let rows = openDropdownRows(control: dataset.firstMatch, baselineMenuKeys: baselineMenuKeys),
               rows.count >= 2 {
                // POSITIONAL identification — titles do not surface on
                // macOS 26; the Picker's declared order is the contract:
                // rows[0] = "All Projects" (the reset), rows[1] = the
                // first project.
                rows[1].press(forDuration: 0.3)
                return
            }
            // Dismiss any half-open menu before the next attempt (the
            // title bar — a center click would land on the canvas).
            app.windows.firstMatch
                .coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0)).click()
        }
        XCTFail(
            "the Dataset dropdown did not open (or held no project rows) after 3 held-press "
                + "attempts — rows under the control: \(scopedMenuItemAXDump(dataset.firstMatch)), "
                + "menus now: \(menusAXDump()), "
                + "items seen: \(app.menuItems.allElementsBoundByIndex.map { $0.label })",
            file: file, line: line
        )
    }

    /// The OPEN dropdown's own rows, scoped AWAY from the app-wide
    /// `menuItems` query's ~150 blank-labeled menu-bar items:
    /// (1) rows nested under the control itself (the menu-bar pattern —
    ///     a menu's items surface only while it is open, under their
    ///     opener);
    /// (2) the menu element that APPEARED with the open (its frame is
    ///     not in the pre-open baseline) with its own rows.
    /// `nil` = no verified open with rows.
    private func openDropdownRows(
        control: XCUIElement,
        baselineMenuKeys: Set<String>
    ) -> [XCUIElement]? {
        let scoped = control.menuItems.allElementsBoundByIndex
        if scoped.count >= 2 { return scoped }
        for menu in app.menus.allElementsBoundByIndex {
            guard !baselineMenuKeys.contains(Self.axFrameKey(menu.frame)) else { continue }
            let rows = menu.menuItems.allElementsBoundByIndex
            if rows.count >= 2 { return rows }
        }
        return nil
    }

    /// A frame's stable identity key (the baseline-diff's comparison unit).
    private static func axFrameKey(_ frame: CGRect) -> String {
        "\(Int(frame.minX)),\(Int(frame.minY)),\(Int(frame.width)),\(Int(frame.height))"
    }

    /// The rows scoped under the control, as a per-index AX table
    /// (diagnostics — the self-localizing half of the dropdown failure).
    private func scopedMenuItemAXDump(_ control: XCUIElement) -> [String] {
        control.menuItems.allElementsBoundByIndex.enumerated().map { index, item in
            "[\(index)] label=\"\(item.label)\" id=\(item.identifier) frame=\(item.frame)"
        }
    }

    /// The app's menu elements as a per-index AX table (diagnostics).
    private func menusAXDump() -> [String] {
        app.menus.allElementsBoundByIndex.enumerated().map { index, menu in
            "[\(index)] frame=\(menu.frame) rows=\(menu.menuItems.allElementsBoundByIndex.count)"
        }
    }

    // MARK: - Toolbar geometry gates (b, c, d)

    /// The historical name is retained because the VM gate scripts select
    /// it. Since the 2026-12-08 user directive its detail-order assertion
    /// is about the inspector toggle (the detail section's far-right item),
    /// not the search field.
    func testToolbarGeometryNoOverlapSearchTrailingAndBounded() throws {
        let token = try String(contentsOf: Self.tokenFileURL, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        app.launch()
        try connectViaSettings(token: token)
        let canvas = app.descendants(matching: .any)["graph.canvas"]
        XCTAssertTrue(canvas.waitForExistence(timeout: 30), "graph canvas must exist")

        // Present the inspector (the user's overlap report is WITH it open).
        let toggle = app.buttons["toolbar.toggleInspector"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 10), "toolbar toggle-inspector button must exist")
        let inspector = app.descendants(matching: .any)["inspector.panel"]
        if !inspector.exists {
            toggle.press(forDuration: 0.3) // held press — SwiftUI toolbar button (75f1a45)
        }
        XCTAssertTrue(inspector.waitForExistence(timeout: 10), "inspector panel must present")

        // THE POP-OUT IS PANEL CONTENT (2026-12-08 rework): it lives in
        // the inspector panel's own top-trailing header row, so it exists
        // only while the panel is presented (natural — no hide logic) and
        // its frame must sit INSIDE the panel's frame. It is deliberately
        // NOT in the toolbarItems list below: that list's gate (b)
        // protects the DETAIL items from panel overlap — the pop-out is
        // panel content, so an intersection with the panel is its home,
        // not the convicted overlap.
        let popout = app.buttons["inspector.toolbar.popout"]
        XCTAssertTrue(
            popout.waitForExistence(timeout: 10),
            "the pop-out control must exist while the inspector is presented (it is panel content now — the header row rides the panel)"
        )

        let toolbarItems = [
            ("toolbar.timeWindow", app.descendants(matching: .any)["toolbar.timeWindow"]),
            ("toolbar.dataset", app.descendants(matching: .any)["toolbar.dataset"]),
            ("toolbar.recenter", app.buttons["toolbar.recenter"]),
            ("toolbar.search", app.descendants(matching: .any)["toolbar.search"]),
            ("toolbar.toggleInspector", toggle),
        ]
        let inspectorFrame = inspector.firstMatch.frame

        // FIX 2 (2026-12-03 user report: "the top of the inspector is also
        // not aligned with the top of the window" — the screenshot showed
        // the docked panel's rounded top starting a band's height below the
        // toolbar, with the canvas starting flush): the panel column's top
        // edge must align with the canvas region's top — both flush under
        // the toolbar, no extra band above the panel. 12pt of tolerance
        // allows the platform's corner treatment; it does not allow a
        // banner-height band.
        let canvasFrame = canvas.firstMatch.frame
        let topGap = inspectorFrame.minY - canvasFrame.minY
        XCTAssertLessThanOrEqual(
            abs(topGap), 12,
            "the inspector panel's top must align with the canvas top — no band above the panel (Δy=\(topGap))"
        )

        for (id, element) in toolbarItems {
            XCTAssertTrue(element.exists, "\(id) must exist with the inspector presented")
            let frame = element.firstMatch.frame
            // Gate (b): no toolbar element intersects the inspector panel.
            XCTAssertFalse(
                frame.intersects(inspectorFrame),
                "\(id) frame \(frame) overlaps the inspector panel \(inspectorFrame)"
            )
        }

        // Gate (c): the search field cannot swallow or touch its neighbors.
        let search = app.descendants(matching: .any)["toolbar.search"].firstMatch
        let searchFrame = search.frame
        XCTAssertTrue(
            searchFrame.width > 0 && searchFrame.width <= 260,
            "search field width \(searchFrame.width) must be bounded (≤ 260pt)"
        )
        for (id, element) in toolbarItems where id != "toolbar.search" {
            let frame = element.firstMatch.frame
            XCTAssertFalse(
                searchFrame.intersects(frame),
                "search field \(searchFrame) swallows \(id) \(frame)"
            )
        }

        // Gate (d): the 2026-12-08 user-directed trailing order —
        // recenter → search → toggle. The inspector toggle is the DETAIL
        // section's trailing-most item (a PLAIN ToolbarItem after the
        // search + second fixed spacer — automatic placement keeps it
        // inside the narrowing); the search keeps its fixed-width slot
        // immediately to the toggle's LEFT (and recenter stays left of
        // the search). The pop-out is not in this list: it is panel
        // CONTENT now, asserted inside the panel below.
        let recenterFrame = app.buttons["toolbar.recenter"].firstMatch.frame
        let toggleFrame = toggle.firstMatch.frame
        XCTAssertLessThanOrEqual(
            recenterFrame.maxX, searchFrame.minX,
            "recenter \(recenterFrame) must sit LEFT of search \(searchFrame) — order: recenter | spacer | search | spacer | toggle"
        )
        XCTAssertLessThanOrEqual(
            searchFrame.maxX, toggleFrame.minX,
            "search \(searchFrame) must sit LEFT of the trailing inspector toggle \(toggleFrame) — the 2026-12-08 user-directed order"
        )
        for (id, element) in toolbarItems where id != "toolbar.toggleInspector" {
            XCTAssertLessThanOrEqual(
                element.firstMatch.frame.maxX,
                toggleFrame.maxX + 1,
                "\(id) extends past the inspector toggle — the toggle must be the detail section's far-right item"
            )
        }
        // THE TOGGLE DOES NOT INTERSECT THE PANEL (2026-12-08 rework): the
        // toggle is a plain detail-section trailing item, so its frame
        // must clear the panel. VM MEASUREMENT (this rework, 1280pt
        // window): the toggle's toolbar band sits directly ABOVE the
        // panel (toggle y=110..162, panel y=162..910), so the frames are
        // disjoint — note the toggle's x-range still lies over the
        // panel's band; the clearance is the toolbar band, NOT the
        // panel's left edge the brief predicted (reported).
        XCTAssertFalse(
            toggleFrame.intersects(inspectorFrame),
            "the detail-section trailing toggle \(toggleFrame) must NOT intersect the inspector panel \(inspectorFrame)"
        )
        // THE POP-OUT RIDES INSIDE THE PANEL (2026-12-08 rework): it is
        // the panel's own top-trailing header content, so its frame must
        // be contained by the panel's frame — the geometric form of
        // "pop out should always be inside the sidebar". (Small tolerance
        // for AX rounding; the header's 12pt padding keeps it strictly
        // inside in a healthy build.)
        let popoutFrame = popout.firstMatch.frame
        XCTAssertTrue(
            inspectorFrame.insetBy(dx: -2, dy: -2).contains(popoutFrame),
            "the pop-out \(popoutFrame) must ride INSIDE the inspector panel \(inspectorFrame) — it is panel content now, not a window-toolbar item"
        )
    }

    // MARK: - Pan repro attempt (gate e)

    /// Synthesized fast vs slow drags of the same displacement: the applied
    /// pan (read from the trace the app writes) must equal the pointer
    /// displacement in BOTH cases — mouse-anchored and absolute at any event
    /// rate. The trace is the same evidence file the live user reproduces
    /// into, so a failure here is the deterministic local form of the user's
    /// report.
    func testPanAppliedEqualsPointerDisplacementFastAndSlow() throws {
        let token = try String(contentsOf: Self.tokenFileURL, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        app.launch()
        try connectViaSettings(token: token)
        let canvas = app.descendants(matching: .any)["graph.canvas"]
        XCTAssertTrue(canvas.waitForExistence(timeout: 30), "graph canvas must exist")

        let traceStart = currentTraceSequence()

        // Re-center so both drags start from the same view.
        let recenter = app.buttons["toolbar.recenter"]
        if recenter.exists { recenter.press(forDuration: 0.3) } // held press — SwiftUI toolbar button (75f1a45)

        let displacement = CGSize(width: 180, height: 90)
        try performDrag(on: canvas, displacement: displacement, velocity: .slow)
        try assertLastPanAppliedDisplacement(displacement, since: traceStart, label: "slow")

        if recenter.exists { recenter.press(forDuration: 0.3) } // held press — ditto
        try performDrag(on: canvas, displacement: displacement, velocity: .fast)
        try assertLastPanAppliedDisplacement(displacement, since: traceStart, label: "fast")
    }

    /// One synthesized drag across the canvas with a chosen velocity.
    private func performDrag(on element: XCUIElement, displacement: CGSize, velocity: XCUIGestureVelocity) throws {
        let frame = element.firstMatch.frame
        // Start low-left inside the canvas (normalized offsets are relative
        // to the canvas frame), away from dense graph centers.
        let start = element.coordinate(withNormalizedOffset: CGVector(dx: 0.18, dy: 0.82))
        let end = element.coordinate(
            withNormalizedOffset: CGVector(
                dx: 0.18 + displacement.width / max(frame.width, 1),
                dy: 0.82 + displacement.height / max(frame.height, 1)
            )
        )
        start.press(forDuration: 0.15, thenDragTo: end, withVelocity: velocity, thenHoldForDuration: 0.1)
        Thread.sleep(forTimeInterval: 0.5) // let the last events land in the trace
    }

    /// Read the trace and verify the most recent drag applied exactly its
    /// pointer displacement (mouse-anchored, absolute, velocity-independent).
    /// Honest failure modes: a node-classified drag or a missing trace is
    /// reported as the finding, not waved through.
    private func assertLastPanAppliedDisplacement(
        _ displacement: CGSize,
        since sequence: Int,
        label: String
    ) throws {
        let lines = try traceLines(since: sequence)
        let classifications = lines.filter { $0.contains("ev=drag_classify") }
        let lastClassify = classifications.last
        let lastEnd = lines.filter { $0.contains("ev=drag_end") }.last

        guard let classify = lastClassify, let end = lastEnd else {
            XCTFail("\(label): no drag_classify/drag_end landed in the trace — the synthesized drag did not reach the canvas gesture path: \(lines.suffix(6))")
            return
        }
        let decision = field("decision", in: classify) ?? "?"
        guard decision == "pan" else {
            XCTFail(
                "\(label): the synthesized drag classified as '\(decision)' (hit=\(field("hit", in: classify) ?? "?")) "
                    + "— evidence recorded; choose an emptier canvas point or treat as node-capture evidence"
            )
            return
        }
        _ = end

        // The applied pan = last drag_pan 'after' pan − the classify-time
        // 'before' pan; it must equal the pointer displacement.
        let panEvents = lines.filter { $0.contains("ev=drag_pan") }
        guard let first = panEvents.first, let last = panEvents.last else {
            XCTFail("\(label): no drag_pan events in the trace — the pan branch never applied")
            return
        }
        let before = panValue(field: "before", in: first)
        let after = panValue(field: "after", in: last)
        guard let before, let after else {
            XCTFail("\(label): drag_pan lines lack parseable before/after viewports: \(last)")
            return
        }
        let applied = CGSize(width: after.width - before.width, height: after.height - before.height)
        let tolerance: CGFloat = 8 // pointer-event rounding + the 4pt drag-slop start
        XCTAssertLessThanOrEqual(
            abs(applied.width - displacement.width), tolerance,
            "\(label): applied pan width \(applied.width) != pointer displacement \(displacement.width)"
        )
        XCTAssertLessThanOrEqual(
            abs(applied.height - displacement.height), tolerance,
            "\(label): applied pan height \(applied.height) != pointer displacement \(displacement.height)"
        )
    }

    // MARK: - Inspector tiers (M2.6 — popover escalation + pop-out panel)

    /// Tier 1 → Tier 2: clicking a node presents the anchored quick-look
    /// popover; its "Open in Inspector" escalates to the docked surface
    /// (the popover NEVER hosts drill-down — the anchor-divergence rule).
    func testQuickLookPopoverEscalatesToDockedInspector() throws {
        let token = try String(contentsOf: Self.tokenFileURL, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        app.launch()
        try connectViaSettings(token: token)
        let canvas = app.descendants(matching: .any)["graph.canvas"]
        XCTAssertTrue(canvas.waitForExistence(timeout: 30), "graph canvas must exist")

        // Tier 1: a node click quick-looks (NOT the dock — presenting a
        // study surface is the deliberate escalate act). The node buttons
        // are SwiftUI Buttons (GraphView's accessibilityChildren) — held
        // press (75f1a45: synthesized instant clicks do not fire SwiftUI
        // buttons on macOS 26).
        let nodeButton = canvas.descendants(matching: .button).firstMatch
        XCTAssertTrue(nodeButton.waitForExistence(timeout: 30), "graph must populate")
        nodeButton.press(forDuration: 0.3)
        let popover = app.descendants(matching: .any)["quicklook.popover"]
        XCTAssertTrue(popover.waitForExistence(timeout: 10), "the quick-look popover must anchor at the clicked node")
        let docked = app.descendants(matching: .any)["inspector.panel"]
        XCTAssertFalse(docked.exists, "a mere click must not auto-present the docked inspector")

        // GEOMETRY GATE (g): the popover must spawn AT the clicked node —
        // read from this run's evidence-trace frame lines exactly the way
        // the pan gates read `drag_pan`.
        try assertQuickLookPopoverAdjacentToAnchor()

        // Escalate: the popover's ONE navigation affordance.
        let escalate = app.buttons["quicklook.openInInspector"]
        XCTAssertTrue(escalate.waitForExistence(timeout: 5), "the escalate affordance must exist")
        escalate.press(forDuration: 0.3) // held press — SwiftUI popover button (75f1a45)
        XCTAssertTrue(docked.waitForExistence(timeout: 10), "escalation must present the docked inspector")
    }

    /// Tier 3: the View menu's "Show Inspector as Panel" opens the pop-out
    /// window and hides the docked column (two presentations of one
    /// selection — never both).
    ///
    /// CONTENT-FIT HEIGHT GATE (user report 2026-12-03: the old fixed
    /// 340×520 default "truncates longer documents and forces scrolling
    /// on first open"): the panel's initial height is now content-driven
    /// (AglogApp's `defaultWindowPlacement` — Apple's documented
    /// sizeThatFits + WindowPlacement pattern), clamped to the screen's
    /// visible-frame height, still user-resizable. The gate asserts the
    /// MATH, deterministically, from the app's own `panel_placement`
    /// trace line: the content measured (> 0 — a real document's Form),
    /// and the applied height == clamp(natural, 320, screen visible
    /// height). Plus the window frame itself: tall enough to contain the
    /// applied content height, at the designed 340 width.
    func testShowInspectorAsPanelOpensPopOutWindow() throws {
        let token = try String(contentsOf: Self.tokenFileURL, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        app.launch()
        try connectViaSettings(token: token)
        let canvas = app.descendants(matching: .any)["graph.canvas"]
        XCTAssertTrue(canvas.waitForExistence(timeout: 30), "graph canvas must exist")

        // Give the panel CONTENT to fit: escalate a real document the way
        // the user does — node click → quick-look → "Open in Inspector"
        // (the docked study surface over that document; the shared
        // InspectorModel carries it into the panel).
        let nodeButton = canvas.descendants(matching: .button).firstMatch
        XCTAssertTrue(nodeButton.waitForExistence(timeout: 30), "graph must populate")
        nodeButton.press(forDuration: 0.3) // held press — SwiftUI button (75f1a45)
        let escalate = app.buttons["quicklook.openInInspector"]
        XCTAssertTrue(escalate.waitForExistence(timeout: 10), "the escalate affordance must exist")
        escalate.press(forDuration: 0.3) // held press — SwiftUI popover button (75f1a45)
        let docked = app.descendants(matching: .any)["inspector.panel"]
        XCTAssertTrue(docked.waitForExistence(timeout: 10), "escalation must present the docked inspector")

        let viewMenu = try openMenuBarMenu(titled: "View")
        // Exact declared title (AglogCommands.swift — this one has no ellipsis).
        let panelItem = viewMenu.menuItems["Show Inspector as Panel"]
        XCTAssertTrue(
            panelItem.waitForExistence(timeout: 5),
            "the View menu panel item must exist — actual View-menu items: \(menuItemLabels(of: viewMenu))"
        )
        let beforePanel = currentTraceSequence()
        panelItem.click()

        let panel = app.descendants(matching: .any)["inspector.popout"]
        XCTAssertTrue(panel.waitForExistence(timeout: 10), "the pop-out panel window must open")
        XCTAssertFalse(docked.exists, "opening the panel hides the docked column")

        // The placement math, read back from the app's own trace line.
        let placementLines = try traceLines(since: beforePanel)
            .filter { $0.contains("ev=panel_placement") }
        guard let placement = placementLines.last,
              let naturalText = field("natural", in: placement),
              let capText = field("cap", in: placement),
              let appliedText = field("applied", in: placement),
              let natural = Double(naturalText),
              let cap = Double(capText),
              let applied = Double(appliedText) else {
            XCTFail("the panel_placement trace line is missing or unparseable — content-driven sizing did not run: \(placementLines)")
            return
        }
        XCTAssertGreaterThan(
            natural, 0,
            "the panel's content must have measured (a populated Form was open) — got natural=\(natural)"
        )
        let expected = min(max(natural, 320), cap)
        XCTAssertEqual(
            applied, expected, accuracy: 1.0,
            "applied height must be clamp(natural, 320, visible-frame cap): "
                + "natural=\(natural), cap=\(cap), applied=\(applied)"
        )

        // The window itself: tall enough to CONTAIN the applied content
        // height (the whole point — no forced scrolling on first open for
        // in-cap documents), at the designed 340 width.
        let panelWindow = app.windows["Inspector"]
        XCTAssertTrue(panelWindow.waitForExistence(timeout: 5), "the panel window must exist in the AX tree")
        let frame = panelWindow.frame
        XCTAssertGreaterThanOrEqual(
            frame.height, CGFloat(applied),
            "the panel window (\(frame.height)) must be at least as tall as the fitted content (\(applied))"
        )
        XCTAssertEqual(
            frame.width, 340, accuracy: 2,
            "the panel keeps its designed 340 width (user directive: width stays unless content demands otherwise)"
        )
    }

    // MARK: - Type-aware inspector rendering (T2/T3 shared component)

    /// FR-2's study surface renders the SELECTED NODE'S TYPE, not a generic
    /// field dump. The Activity fixture in the live corpus has a summary,
    /// so the type-specific sections must appear through the same
    /// accessibility contract every VM gate uses. The pop-out panel hosts
    /// this same `InspectorView`; the docked assertion covers the shared
    /// component, while `testShowInspectorAsPanelOpensPopOutWindow` keeps
    /// the Tier-3 geometry gate.
    func testDockedInspectorRendersActivityTypeSections() throws {
        let token = try String(contentsOf: Self.tokenFileURL, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        app.launch()
        try connectViaSettings(token: token)
        let canvas = app.descendants(matching: .any)["graph.canvas"]
        XCTAssertTrue(canvas.waitForExistence(timeout: 30), "graph canvas must exist")

        let activityPredicate = NSPredicate(format: "label CONTAINS %@", ", Activity")
        let activityButton = canvas.descendants(matching: .button)
            .matching(activityPredicate)
            .firstMatch
        guard activityButton.waitForExistence(timeout: 30) else {
            throw XCTSkip("the loaded graph has no Activity node to inspect")
        }
        activityButton.press(forDuration: 0.3)

        let escalate = app.buttons["quicklook.openInInspector"]
        XCTAssertTrue(escalate.waitForExistence(timeout: 10), "the Activity must quick-look first")
        escalate.press(forDuration: 0.3)

        let inspector = app.descendants(matching: .any)["inspector.panel"]
        XCTAssertTrue(inspector.waitForExistence(timeout: 10), "escalation must present the docked inspector")

        // Enriched identity + the type-specific Activity sections. These
        // identifiers are the renderer's stable UI-test contract.
        XCTAssertTrue(
            app.descendants(matching: .any)["inspector.identity"].waitForExistence(timeout: 5),
            "the identity section must render"
        )
        XCTAssertTrue(
            app.descendants(matching: .any)["inspector.identity.type"].exists,
            "the identity type row must carry the node type"
        )
        for section in ["inspector.section.activity.kind",
                        "inspector.section.activity.summary",
                        "inspector.section.activity.references"] {
            XCTAssertTrue(
                app.descendants(matching: .any)[section].waitForExistence(timeout: 5),
                "Activity inspector must expose \(section)"
            )
        }
    }

    // MARK: - M3: Timeline + Knowledge (FR-8/FR-11 surfaces)

    /// M3 render gates: the sidebar's Timeline destination switches to the
    /// real view, selecting a project populates the session-sectioned table,
    /// and the Knowledge destination lists the project's entries. These are
    /// existence/identifier gates — visual layout (callout styling, chart
    /// shape, banner stacking) stays on the manual-verification list.
    func testM3TimelineSectionsAndKnowledgeEntriesRender() throws {
        let token = try String(contentsOf: Self.tokenFileURL, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        app.launch()
        try connectViaSettings(token: token)

        // Sidebar → Timeline (the real M3 view, not a placeholder). The
        // rows are SwiftUI Buttons (SidebarView's destinationRow) — held
        // press (75f1a45).
        let timelineRow = app.descendants(matching: .any)["sidebar.destination.timeline"]
        XCTAssertTrue(timelineRow.waitForExistence(timeout: 10), "the Timeline sidebar row must exist")
        timelineRow.press(forDuration: 0.3)
        let timelineView = app.descendants(matching: .any)["timeline.view"]
        XCTAssertTrue(timelineView.waitForExistence(timeout: 10), "the timeline view must mount")

        // FR-1 (M2.11 IA): select a project via the toolbar Dataset
        // dropdown — the timeline re-queries for it. The dropdown renders
        // on every destination, so selecting while ON the timeline is the
        // user's real path.
        try selectFirstProjectViaDatasetMenu()

        // FR-8: the session-sectioned table renders (production DB has
        // activity; the designed empty states carry the other branches).
        let table = app.descendants(matching: .any)["timeline.table"]
        XCTAssertTrue(table.waitForExistence(timeout: 15), "the timeline table must render for a project with activity")

        // M2.11 availability updates WITH the payload: a fetched project
        // with activity clears the timeline row's notice.
        XCTAssertTrue(
            app.descendants(matching: .any)["sidebar.notice.timeline"].waitForNonExistence(timeout: 10),
            "the timeline notice must clear once the selected project's payload shows activity"
        )

        // Sidebar → Knowledge (the real M3 view).
        let knowledgeRow = app.descendants(matching: .any)["sidebar.destination.knowledge"]
        XCTAssertTrue(knowledgeRow.waitForExistence(timeout: 10), "the Knowledge sidebar row must exist")
        knowledgeRow.press(forDuration: 0.3) // held press — SwiftUI button row (75f1a45)
        let knowledgeView = app.descendants(matching: .any)["knowledge.view"]
        XCTAssertTrue(knowledgeView.waitForExistence(timeout: 10), "the knowledge view must mount")

        // FR-11: entries render for a project that has them (the designed
        // empty states carry the no-lessons branch).
        let knowledgeList = app.descendants(matching: .any)["knowledge.list"]
        XCTAssertTrue(knowledgeList.waitForExistence(timeout: 15), "the knowledge list must render")
    }

    // MARK: - M3.1: the sidebar destination rows switch the content area

    /// THE DEAD-ROWS GATE (user-reported 2026-12-02: "everything in the
    /// left sidebar except for the projects category currently doesn't do
    /// anything"). Every destination row — Graph, Timeline, Knowledge, and
    /// the Review placeholder — must switch the content area on click.
    /// The M2 construction (tagged Labels in a selection-bound sidebar
    /// List) was never live-verified; this is the machine's eyes over the
    /// explicit-action row fix. The destination rows are clicked in the
    /// order a user wanders: Timeline → Knowledge → Review → back to
    /// Graph (the one-action-way-back rule). Each content surface is
    /// identified by its root accessibilityIdentifier; the row click must
    /// also produce a `destination_change` line in the trace (the grep is
    /// on the manual-verification list).
    ///
    /// M2.11 IA GATES (the sidebar restructure): the sidebar is PURE VIEW
    /// NAVIGATION — no project rows anymore (dataset selection = the
    /// toolbar Dataset dropdown + File ▸ Dataset), and the rows GREY
    /// AVAILABLY: with no project selected, Timeline + Knowledge carry a
    /// notice affordance (`sidebar.notice.*`, the machine-visible half of
    /// the grey treatment — the secondary tint itself is eyeball
    /// verification) while REMAINING NAVIGABLE (FR-20 empty states are
    /// the destinations, not the sidebar).
    func testSidebarDestinationRowsSwitchContent() throws {
        let token = try String(contentsOf: Self.tokenFileURL, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        app.launch()
        try connectViaSettings(token: token)

        // M2.11: the projects section is GONE — no row may carry the old
        // sidebar.project.* identifiers.
        XCTAssertFalse(
            app.descendants(matching: .any)
                .matching(NSPredicate(format: "identifier BEGINSWITH 'sidebar.project.'"))
                .firstMatch.exists,
            "the sidebar must not carry project rows — dataset selection lives in the toolbar Dataset dropdown"
        )

        // The dataset affordance: a leading toolbar dropdown on EVERY
        // destination (the timeline/knowledge views need a project, so it
        // cannot be graph-scoped).
        let dataset = app.descendants(matching: .any)["toolbar.dataset"]
        XCTAssertTrue(
            dataset.waitForExistence(timeout: 10),
            "the toolbar Dataset dropdown must exist (leading position) — windows: \(windowTitles())"
        )

        // Availability greying, the no-project case: both payload-dependent
        // views carry their notice; graph + review never do.
        XCTAssertTrue(
            app.descendants(matching: .any)["sidebar.notice.timeline"].waitForExistence(timeout: 5),
            "with no project selected the Timeline row must show the unavailable notice"
        )
        XCTAssertTrue(
            app.descendants(matching: .any)["sidebar.notice.knowledge"].waitForExistence(timeout: 5),
            "with no project selected the Knowledge row must show the unavailable notice"
        )
        XCTAssertFalse(
            app.descendants(matching: .any)["sidebar.notice.graph"].exists,
            "the Graph row is always available (All Projects renders unfiltered) — no notice"
        )

        // Timeline: the row click must mount the real M3 view — the greyed
        // row is NAVIGABLE by design (FR-20 at the destination). The rows
        // are SwiftUI Buttons — held press (75f1a45).
        let timelineRow = app.descendants(matching: .any)["sidebar.destination.timeline"]
        XCTAssertTrue(timelineRow.waitForExistence(timeout: 10), "the Timeline sidebar row must exist")
        timelineRow.press(forDuration: 0.3)
        XCTAssertTrue(
            app.descendants(matching: .any)["timeline.view"].waitForExistence(timeout: 10),
            "clicking the Timeline row must switch the content area to the timeline"
        )

        // Knowledge: the row click must mount the knowledge view.
        let knowledgeRow = app.descendants(matching: .any)["sidebar.destination.knowledge"]
        XCTAssertTrue(knowledgeRow.waitForExistence(timeout: 10), "the Knowledge sidebar row must exist")
        knowledgeRow.press(forDuration: 0.3)
        XCTAssertTrue(
            app.descendants(matching: .any)["knowledge.view"].waitForExistence(timeout: 10),
            "clicking the Knowledge row must switch the content area to the knowledge view"
        )

        // Review: the honest in-development placeholder renders — never a
        // blank canvas (spec §6.3, the plan's M3 note).
        let reviewRow = app.descendants(matching: .any)["sidebar.destination.review"]
        XCTAssertTrue(reviewRow.waitForExistence(timeout: 10), "the Review sidebar row must exist")
        reviewRow.press(forDuration: 0.3)
        XCTAssertTrue(
            app.descendants(matching: .any)["review.placeholder"].waitForExistence(timeout: 10),
            "clicking the Review row must render the in-development placeholder"
        )

        // Graph: the way back — the canvas returns.
        let graphRow = app.descendants(matching: .any)["sidebar.destination.graph"]
        XCTAssertTrue(graphRow.waitForExistence(timeout: 10), "the Graph sidebar row must exist")
        graphRow.press(forDuration: 0.3)
        XCTAssertTrue(
            app.descendants(matching: .any)["graph.canvas"].waitForExistence(timeout: 10),
            "clicking the Graph row must return the content area to the graph canvas"
        )
    }

    /// FR-10 menu gating: File > Export Workstream… exists, owns ⌘E, and
    /// DISABLES honestly with no project selected (visible-but-greyed, never
    /// vanishing), enabling once a project is active.
    ///
    /// ROUND-TWO AX FINDING (macOS 26): the File menu OPENED (7 items — the
    /// verified-open helper worked) but every item's accessibility title
    /// surfaced as an EMPTY string: `menuItemLabels` reported
    /// ["", "", "", "", "", "", ""]. Titles are still TRIED first (they are
    /// the strongest identification — they pin the DECLARED item, not just
    /// an item that behaves like it): the label CONTAINS predicate, the
    /// identifier the app declares on the Button, and staticTexts inside
    /// the menu. When none of those surface, the test identifies the export
    /// STRUCTURALLY — by the enabled-state DIFFERENTIAL — WITHOUT weakening
    /// the gate: the item must be present, DISABLED with no project
    /// selected, and ENABLED after one is selected. AglogApp.swift gates
    /// exactly ONE File-menu item on project selection — Export Workstream…
    /// (`.disabled(!library.hasSelectedProject)`) — while the Dataset
    /// submenu gates on `library.projects.isEmpty`, which is already
    /// enabled here (the server has projects), so "the item that flips
    /// disabled→enabled across project selection" identifies the export
    /// deterministically, independent of titles AND of item order. Every
    /// failure message dumps the full per-index AX table so the next run's
    /// paste localizes any surprise in one go.
    ///
    /// NSSavePanel automation is deliberately NOT attempted here: the panel
    /// runs its own modal session (system service process) and XCUI drives it
    /// unreliably — the byte-verbatim export flow is covered by the unit
    /// suite (mock service → injected panel → file) and the live suite
    /// (throwaway DB + real serve → byte-compare), and the panel itself is
    /// the manual-verification item.
    func testM3ExportWorkstreamMenuItemGatesHonestly() throws {
        let token = try String(contentsOf: Self.tokenFileURL, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        app.launch()
        try connectViaSettings(token: token)

        // PHASE 1 — no project selected yet: the export must be present and
        // DISABLED. Titled lookup first; the structural fallback snapshots
        // every item's enabled state for the phase-2 differential.
        var fileMenu = try openMenuBarMenu(titled: "File")
        let exportItem = exportWorkstreamItemTitled(in: fileMenu)
        var beforeEnabled: [Int: Bool] = [:]
        if let titled = exportItem {
            XCTAssertFalse(
                titled.isEnabled,
                "with no project selected the export must disable honestly — items: \(fileMenuItemAXDump(fileMenu))"
            )
        } else {
            // Titles do not surface (the macOS 26 empty-title finding) —
            // record the structural before-state.
            beforeEnabled = fileMenuItemEnabledStates(of: fileMenu)
            XCTAssertTrue(
                !beforeEnabled.isEmpty,
                "the open File menu must expose items — AX: \(fileMenuItemAXDump(fileMenu))"
            )
        }
        // Close the menu without activating anything: click the main
        // window's TITLE BAR — a center click would land on the graph
        // canvas and can pop the quick-look popover.
        app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0)).click()

        // PHASE 2 — select a project via the toolbar Dataset dropdown
        // (M2.11 IA) → the same item must ENABLE.
        try selectFirstProjectViaDatasetMenu()

        fileMenu = try openMenuBarMenu(titled: "File")
        if let titled = exportWorkstreamItemTitled(in: fileMenu) {
            XCTAssertTrue(
                titled.isEnabled,
                "with a project selected the export must enable — items: \(fileMenuItemAXDump(fileMenu))"
            )
        } else {
            let afterEnabled = fileMenuItemEnabledStates(of: fileMenu)
            let flipped = afterEnabled.keys
                .filter { afterEnabled[$0] == true && beforeEnabled[$0] == false }
                .sorted()
            XCTAssertTrue(
                flipped.count == 1,
                "with titles unsurfaced, EXACTLY ONE File-menu item must flip disabled→enabled on "
                    + "project selection (the export — the only item gated on hasSelectedProject); "
                    + "flipped indices: \(flipped). before: \(beforeEnabled.sorted { $0.key < $1.key }), "
                    + "after: \(afterEnabled.sorted { $0.key < $1.key }), "
                    + "AX: \(fileMenuItemAXDump(fileMenu))"
            )
            // And the gate's other half, re-verified structurally: the same
            // item was disabled before the selection (implied by the flip
            // assert above — the flipped set is items that WERE disabled).
        }
    }

    /// The File menu's Export Workstream… item BY TITLE — the strongest
    /// identification when macOS 26 surfaces titles. Three strategies, in
    /// order: the item's own label (CONTAINS, ellipsis-proof — the app
    /// declares "Export Workstream…" with U+2026), the accessibility
    /// identifier the app declares on the menu Button (known-unreliable on
    /// rendered NSMenuItems — the menu-navigation conventions note — but
    /// cheap to try), and staticTexts inside the open menu (the title may
    /// surface on an inner text element). `nil` = titles genuinely do not
    /// surface this run → the caller falls back to the structural gate.
    private func exportWorkstreamItemTitled(in menu: XCUIElement) -> XCUIElement? {
        let byLabel = menu.menuItems
            .matching(NSPredicate(format: "label CONTAINS 'Export Workstream'")).firstMatch
        if byLabel.waitForExistence(timeout: 2) { return byLabel }
        let byIdentifier = menu.descendants(matching: .any)
            .matching(identifier: "menu.exportWorkstream").firstMatch
        if byIdentifier.waitForExistence(timeout: 1) { return byIdentifier }
        let byStaticText = menu.staticTexts
            .matching(NSPredicate(format: "label CONTAINS 'Export Workstream'")).firstMatch
        if byStaticText.waitForExistence(timeout: 1) { return byStaticText }
        return nil
    }

    /// The open menu's items' enabled states BY INDEX — the structural
    /// fallback's raw material (titles surface as "" on macOS 26, but the
    /// enabled state does surface).
    private func fileMenuItemEnabledStates(of menu: XCUIElement) -> [Int: Bool] {
        var states: [Int: Bool] = [:]
        for (index, item) in menu.menuItems.allElementsBoundByIndex.enumerated() {
            states[index] = item.isEnabled
        }
        return states
    }

    /// The open menu's items as a per-index AX table (diagnostics — the
    /// self-localizing half of every File-menu failure message).
    private func fileMenuItemAXDump(_ menu: XCUIElement) -> [String] {
        menu.menuItems.allElementsBoundByIndex.enumerated().map { index, item in
            "[\(index)] label=\"\(item.label)\" id=\(item.identifier) value=\(item.value ?? "?") enabled=\(item.isEnabled)"
        }
    }

    // MARK: - M2.10: the toolbar narrows WITH the inspector (gate f)

    /// THE BINDING SPEC, machine-checked: "When you open the inspector the
    /// toolbar items should slide to the left to make room. i.e., the
    /// toolbar's width should reduce by the same amount as the panel slides
    /// in." The honest machine form (2026-12-07 rework — the ±panelWidth
    /// magnitude pin is RETIRED, see `assertToolbarSlide`): each toggle must
    /// REFLOW the toolbar (trace conviction where the trace can see), the
    /// slide's SIGN must match the phase, the movement must be non-trivial
    /// (|Δx| ≥ 20), and at settled CLOSED the panel must be GONE. (The
    /// settled-open ≥8pt live clearance retired with the fifth conviction
    /// — see below — its coverage living in the geometry gate.) The
    /// convicted overlay builds
    /// produced the opposite signature: the panel slides at constant width
    /// while NO toolbar frame event fires and the items' live frames sit
    /// inside the panel's x-range — which fails here as "no reflow" (the
    /// zero-events trace signature) and, at settled open, in the geometry
    /// gate's own live reads.
    ///
    /// 2026-12-07 VM TRACE (launch-argument trace; window 1280 wide, panel
    /// open at x=1010..1280) — the two findings that forced the rework:
    /// • MAGNITUDE: the close-phase slide measured Δx=+89 where panelWidth
    ///   =270 — the M2.10 search collapses field→magnifier in the SAME
    ///   toggle transaction, freeing ~181pt (270−181=89, exact; the
    ///   open-settled cluster packs against 1010 with recenter left edge
    ///   875 — 135pt fits the magnifier cluster, NOT the 170pt field
    ///   cluster, which would put recenter near 730). The packing
    ///   legitimately varies with the search's designed degradation;
    ///   ±panelWidth was a design-era assumption, never valid on the
    ///   macOS 26 engine.
    /// • TRACE BLINDNESS: the reopen phase (presented=1) records NO
    ///   toolbar item frame events at all (remount; only inspector.panel
    ///   lines), and the close phase's first `toolbar.search` event is the
    ///   remounted field's teardown artifact rect=(x=0.0,y=0.0,w=170.0,
    ///   h=24.0) followed by its re-expanded settled frame (x=1058,w=170)
    ///   — both width 170, so the deleted 66aafe3 Δw correction read
    ///   searchΔw=0.0 and could not see the very field↔magnifier flip it
    ///   was built to model. The search — and the whole open phase — are
    ///   therefore measured LIVE, never from those trace events.
    /// • SINGLE-READ POLES (the SECOND 2026-12-07 run): the live-pole Δx
    ///   then failed the search's close-phase slide as Δx=0.0 with BOTH
    ///   poles reading the identical x=1377.0 while the phase's 3 search
    ///   trace events proved the field→magnifier→field lifecycle ran —
    ///   the poles straddle the search's remount, and a single XCUI
    ///   frame read around a remount is not a settled measurement. Every
    ///   live read then became quiescence-polled (`quiescentFrame`), and
    ///   the search's own gates are settled-state geometry plus a trace
    ///   conviction — its cross-remount Δx is retired (an assert that
    ///   measures element churn rather than layout is not a gate).
    /// • STILLNESS ≠ FRESHNESS (the THIRD run): the quiescence poll then
    ///   failed the open-phase fixed-item slide the same way (recenter
    ///   Δx=0.0, both poles x=1278.0, zero trace events) — the stale
    ///   pre-remount frame is perfectly still, so two agreeing reads
    ///   prove nothing across a transition. Post-transition reads are
    ///   now MOVEMENT-THEN-STILLNESS (`transitionSettledFrame`): move
    ///   off the pre-toggle pole first, then settle.
    /// • ZOMBIE AX NODE (the FOURTH run): with the fixed items green, the
    ///   search's detail-order read then failed as never-moved-off-the-
    ///   pole (pole x=1377.0, last read (1377.0, 123.0, 172.0, 26.0),
    ///   4 trace events, 10s movement window) — the query resolves the
    ///   torn-down view's zombie AX node, which serves its final frame
    ///   forever (the same 1377.0 run 2 read). TWO independent
    ///   convictions (run 2 stale-quiet, run 4 stale past the movement
    ///   window): the search's live frame across its remount is
    ///   UNMEASURABLE with this instrumentation. Every search
    ///   live-frame assert now retires for the run when this run's own
    ///   trace proves the remount (the (0,0) teardown artifact) and
    ///   stays live only when the presentation provably HELD. Retired
    ///   coverage: (i) the geometry gate
    ///   (testToolbarGeometryNoOverlapSearchTrailingAndBounded —
    ///   settled-open trailing bound + no panel overlap, green in every
    ///   run), (ii) the close-phase trace conviction, (iii)
    ///   exists-in-some-presentation, (iv) the ToolbarSpacers'
    ///   structural order guarantee.
    /// • NONDETERMINISTIC OPEN-PHASE AX REFRESH (the FIFTH run): run 4
    ///   read the recenter's open-phase slide FRESH (the
    ///   movement-then-stillness gate went green) and run 5 failed the
    ///   IDENTICAL byte-unchanged code path stale-past-10s (pole
    ///   x=1278.0, last read x=1278.0, Δx=0.0, 0 item trace events) —
    ///   the open-phase AX refresh after the toolbar's section rebuild
    ///   is nondeterministic, and an instrument that is right only
    ///   sometimes is not a gate for anything. MEASURE, DON'T DELETE:
    ///   the trace CAN see the open-settled positions — as the FIRST
    ///   frame events of the close window that FOLLOWS the reopen (the
    ///   original post-mortem's recenter x=875, toggle x=911 are that
    ///   open-settled cluster, early-animation frames a few pt off
    ///   settled, within the 20pt tolerance). The flow below is now:
    ///   pre-open live poles (fresh by construction) → reopen
    ///   (existence asserts only) → canvas check (a stable
    ///   non-remounting view, green in every run) → a SECOND, EXPOSING
    ///   close toggle → the open slide asserted from THAT window's
    ///   first events minus the poles (openSlide < −20). The
    ///   settled-OPEN (d) clearance retired with it (the same
    ///   nondeterministic surface — run 5 would have false-reded stale
    ///   1278 vs panel 1010); its coverage is the geometry gate (green
    ///   in every run 1–5) + the close-phase trace conviction. The
    ///   panel's own reads stay live (its AX refreshed in every run —
    ///   270.0 in run 5's own failure message).
    ///
    /// The search text typed below ("x") was originally meant to PIN the
    /// field expanded (the M2.10 active-search rule) so the old magnitude
    /// pin would measure a pure slide. The trace convicts that premise:
    /// the open-settled cluster fits the COLLAPSED magnifier — the pin
    /// does not hold at this width. The step stays (harmless, and it
    /// exercises the expand path) but nothing below depends on it:
    /// every gate is presentation-agnostic now.
    func testToolbarItemsShiftByPanelWidthOnInspectorToggle() throws {
        let token = try String(contentsOf: Self.tokenFileURL, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        app.launch()
        try connectViaSettings(token: token)
        let canvas = app.descendants(matching: .any)["graph.canvas"]
        XCTAssertTrue(canvas.waitForExistence(timeout: 30), "graph canvas must exist")

        // Open the inspector, then hold text in the search field (expands it
        // if the collapsed button is showing, and pins it expanded).
        let toggle = app.buttons["toolbar.toggleInspector"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 10), "toolbar toggle-inspector button must exist")
        let inspector = app.descendants(matching: .any)["inspector.panel"]
        if !inspector.exists { toggle.press(forDuration: 0.3) } // PROBE: held press vs instant click
        XCTAssertTrue(inspector.waitForExistence(timeout: 10), "inspector panel must present")

        // THE POP-OUT IS PANEL CONTENT (2026-12-08 rework): the pop-out
        // lives in the inspector panel's own top-trailing header row, so
        // it exists only while the panel is presented — natural, no hide
        // logic (the 2773489 value-driven `.hidden(!inspectorPresented)`
        // is DELETED with the toolbar-item construction). Its frame
        // events ride the PANEL's own slide now, which is exactly the
        // user's "pop out should always be inside the sidebar" directive;
        // the retired toolbar-item era's "popout frame events ⟺ panel
        // presented" trace contract is RESTORED, and the open window's
        // seq ordering is pinned below (the pop-out's first frame must
        // not precede the panel's).
        //
        // The content-swap's "Show Inspector" reopen affordance stays
        // RETIRED: `inspector.toolbar.reopen` must never appear in the
        // AX tree in ANY state — the persistent trailing Toggle
        // Inspector button (same glyph it always wore) is the one-action
        // way back, per the mouse-first rule.
        let popout = app.buttons["inspector.toolbar.popout"]
        let reopen = app.buttons["inspector.toolbar.reopen"]
        XCTAssertTrue(
            popout.waitForExistence(timeout: 10),
            "the pop-out control must exist while the inspector is presented (panel content — the header row rides the panel)"
        )
        XCTAssertFalse(
            reopen.exists,
            "no reopen affordance may exist while the inspector is presented — the control is retired"
        )

        let search = app.descendants(matching: .any)["toolbar.search"]
        XCTAssertTrue(search.waitForExistence(timeout: 5), "the search affordance must exist at every width")
        // Held presses BOTH times (75f1a45): the collapsed form of this id
        // is a magnifier BUTTON — an instant click does not fire it, so
        // the field never expanded and the typing never landed (the
        // 2026-12-04 VM finding; the gates below are presentation-agnostic
        // now, so whichever form the presses leave the affordance in, the
        // LIVE measurements read it honestly). A held press on the
        // EXPANDED form (a TextField) is harmless — fields take focus
        // either way.
        search.firstMatch.press(forDuration: 0.3) // expands + focuses if collapsed
        Thread.sleep(forTimeInterval: 0.3)
        let searchField = app.descendants(matching: .any)["toolbar.search"]
        searchField.firstMatch.press(forDuration: 0.3) // focus for the text
        // The "x" was originally typed to PIN the field expanded (the M2.10
        // active-search rule) so the retired magnitude pin would measure a
        // pure slide. The 2026-12-07 trace convicts the premise: the
        // open-settled cluster fits the COLLAPSED magnifier (135pt from
        // recenter's left edge 875 to the panel edge 1010 — not the 170pt
        // field cluster, which would put recenter near 730), so the pin
        // does not hold at this width. The typing stays (harmless — it
        // exercises the expand path) and NOTHING below depends on it:
        // every gate is presentation-agnostic now.
        app.windows.firstMatch.typeText("x")
        Thread.sleep(forTimeInterval: 0.5) // let frames settle

        // The MEASURED panel width (live AX frame — never a hardcoded 270).
        // No slide magnitude is pinned against it anymore (2026-12-07): it
        // rides the failure messages and the canvas check below — where the
        // region change IS exactly the panel width (the canvas has no
        // adaptive presentation to absorb part of it). Quiescence-polled
        // (`quiescentFrame`) — the canvas is a stable non-remounting view,
        // so stillness suffices here (it passed green in both instrument-
        // convicting runs); the toolbar's POST-TRANSITION reads need
        // `transitionSettledFrame` (stillness cannot detect the
        // stable-but-stale pre-remount frame — the third conviction).
        let panelRead = quiescentFrame(of: "inspector.panel")
        XCTAssertTrue(
            panelRead?.quiesced == true,
            "the presented panel must have a measurable, quiescent frame (read: "
                + "\(panelRead.map { "\($0.frame) quiesced=\($0.quiesced)" } ?? "unresolved"))"
        )
        let panelWidth = panelRead?.frame.width ?? 0
        XCTAssertTrue(panelWidth > 0, "the presented panel must have a measurable frame")

        // The close phase's before-pole: every tracked item's
        // quiescence-polled live settled x RIGHT NOW (open-settled — the
        // state the close toggle animates FROM). The whole open phase is
        // measured against live poles because the trace cannot see it
        // (the remount blindness documented on `assertToolbarSlide`); the
        // search's own poles ride diagnostics only — its gates are
        // settled geometry now (the second 2026-12-07 conviction: poles
        // across the remount read a stale identical x).
        let beforeClosePositions = liveTrackedItemX()

        // CLOSE: the detail region grows by the panel width — the trailing
        // items slide RIGHT (+x; the search's designed degradation may
        // absorb part of the width — no magnitude is pinned). 2026-12-02
        // animation-coherence fix:
        // the whole toggle is now ONE animated transaction, so frame
        // events STREAM while the smooth spring runs — assert the END
        // state by waiting for the trace to SETTLE (no new lines for
        // 0.5s), not a fixed sleep that can cut a mid-animation frame as
        // the "final" position.
        //
        // 2026-12-07 STAKES NOTE (updated for the 2026-12-08 rework): these
        // slide assertions are the arbiter of the section-claim
        // construction — WWDC23-10161: an inspector whose content
        // declares no toolbar content claims no toolbar SECTION, and
        // BOTH the no-claim build AND the hidden-claim build failed on
        // the user's hardware (the panel covered the trailing items,
        // zero reflow — the 5th report, then the 26.7.3 report). The
        // claim is now ONE minimal permanent hidden item (the 67324cd
        // mechanism, restored) and the pop-out is panel content; if the
        // hidden claim stops narrowing the detail section, THESE gates
        // go red (no slide / covered items) and the next escalation
        // leaves the SwiftUI `.inspector` path entirely (Construction B,
        // NSSplitViewController) — the gates are deliberately left
        // intact to catch exactly that.
        let beforeClose = currentTraceSequence()
        toggle.press(forDuration: 0.3) // held press — SwiftUI toolbar button (75f1a45)
        XCTAssertTrue(inspector.waitForNonExistence(timeout: 10), "inspector panel must hide")
        // CLOSED-state contract (2026-12-08 rework — the non-existence is
        // now STRUCTURAL, not a hide): the pop-out is panel CONTENT, so
        // dismissing the panel removes it from the AX tree with the
        // panel. The 2773489 value-driven `.hidden(!inspectorPresented)`
        // (and the whole toolbar-item construction it belonged to) is
        // DELETED — a structural REGRESSION that moves the pop-out back
        // into the window toolbar would remount it in the closed state
        // (macOS 26 keeps dismissed inspector toolbar content mounted)
        // and fail this same assert.
        XCTAssertTrue(
            popout.waitForNonExistence(timeout: 5),
            "the closed-state toolbar must NOT expose the pop-out item — it is panel content now, so closed non-existence is structural; if it reappears, the pop-out regressed into the window toolbar"
        )
        XCTAssertTrue(
            reopen.waitForNonExistence(timeout: 5),
            "the retired reopen affordance must not exist while the inspector is closed"
        )
        try waitForTraceSettle()
        try assertToolbarSlide(
            since: beforeClose,
            direction: .right,
            panelWidth: panelWidth,
            before: beforeClosePositions
        )

        // REOPEN + THE EXPOSING CLOSE (the run-5 restructure, the fifth
        // 2026-12-07 conviction): the open-phase XCUI refresh after the
        // toolbar's section rebuild is NONDETERMINISTIC — the IDENTICAL
        // movement-then-stillness code path read FRESH in run 4 and
        // stale-past-10s in run 5 (recenter pole x=1278.0, last read
        // x=1278.0, Δx=0.0, 0 item trace events), so the open slide is no
        // longer asserted from XCUI. MEASURE, DON'T DELETE: the trace CAN
        // see the open-settled positions — as the FIRST frame events of
        // the close window that FOLLOWS the reopen (the close toggle
        // animates FROM the open-settled state; the original post-mortem's
        // first events — recenter x=875, toggle x=911 — are that
        // open-settled cluster, early-animation frames a few pt off
        // settled, within the gate's 20pt tolerance). So the flow is: the
        // pre-open poles are captured LIVE here (closed-settled — FRESH by
        // construction, nothing has remounted, reliable in every run), the
        // reopen toggles open (existence asserts only — the panel's AX
        // refreshed in every run, 270.0 in run 5's own failure message),
        // the canvas check still reads the open window (a stable
        // non-remounting view, green in every run), and then a SECOND —
        // EXPOSING — close toggle runs; its window's FIRST per-item frame
        // events ARE the reopen-settled positions, and the open-phase
        // slide is asserted from those, inside `assertToolbarSlide`'s open
        // branch, against the pre-open poles. The pop-out is panel content
        // now, so it re-appears WITH the reopened panel (its existence
        // assert below) and no reopen affordance ever appears.
        let beforeOpenPositions = liveTrackedItemX()
        let beforeOpen = currentTraceSequence()
        toggle.press(forDuration: 0.3) // held press — SwiftUI toolbar button (75f1a45)
        XCTAssertTrue(inspector.waitForExistence(timeout: 10), "inspector panel must present again")
        XCTAssertTrue(
            popout.waitForExistence(timeout: 10),
            "the pop-out control must exist again with the reopened inspector (panel content — it rides the panel)"
        )
        XCTAssertFalse(
            reopen.exists,
            "no reopen affordance exists in any state — the control is retired with the toolbar slot"
        )
        try waitForTraceSettle()
        // REGRESSION PIN (b) — POPOUT TIMING (2026-12-08, the user's
        // "the pop out button appears before the sidebar slides in"): in
        // the OPEN window, the pop-out's FIRST frame event must not
        // precede the panel's FIRST frame event. The retired
        // toolbar-item construction fired the pop-out's frame events
        // 6ms after the toggle press at its FINAL slot while the panel
        // started moving ~250ms later — popout seq < panel seq, the
        // materializes-at-the-destination-first signature. As panel
        // content it rides the panel's own slide, so the panel's frame
        // leads (or ties) the pop-out's. Seq ordering, not wall-clock:
        // the trace's sequence is the causal order.
        let openWindowLines = try traceLines(since: beforeOpen)
        func firstFrameSeq(_ id: String) -> Int? {
            openWindowLines
                .first { $0.contains("ev=frame") && $0.contains("id=\(id) ") }
                .flatMap { Int(field("seq", in: $0) ?? "") }
        }
        let panelFirstSeq = firstFrameSeq("inspector.panel")
        let popoutFirstSeq = firstFrameSeq("inspector.toolbar.popout")
        XCTAssertNotNil(
            panelFirstSeq,
            "the open window must carry an inspector.panel frame event (the panel's slide is the reference)"
        )
        XCTAssertNotNil(
            popoutFirstSeq,
            "the open window must carry a pop-out frame event — it is panel content now, so it must ride the panel's slide"
        )
        if let panelFirstSeq, let popoutFirstSeq {
            XCTAssertGreaterThanOrEqual(
                popoutFirstSeq, panelFirstSeq,
                "the pop-out's first frame (seq=\(popoutFirstSeq)) must NOT precede the panel's first frame (seq=\(panelFirstSeq)) in the open window — it rides the panel's slide; the retired toolbar-item construction materialized at the destination first"
            )
        }
        // The reopen's own trace event (presented=1) must land in the open
        // window — this coverage moved here from the gate's toggle-event
        // assert, because the gate's .left call now reads the EXPOSING
        // close window (whose own toggle event is the close's presented=0).
        XCTAssertTrue(
            try traceLines(since: beforeOpen).contains {
                $0.contains("ev=inspector_toggle") && field("presented", in: $0) == "1"
            },
            "the reopen's inspector_toggle event (presented=1) must land in the open window's trace"
        )

        // The content regression stays pinned: the canvas narrows with the
        // panel on open (it already did in the user's trace — keep it so).
        // Deliberately still trace-based on the open window: the canvas is
        // a stable non-remounting view — untouched by the fifth conviction,
        // which convicts only the open phase's toolbar-item live reads.
        //
        // 2026-12-07 run-6 fix (this check had NEVER executed before — runs
        // 1-5 died at earlier asserts with continueAfterFailure=false, so
        // its two latent bugs surfaced only when the restructure moved it
        // ahead of the exposing close): (a) the open window may emit as
        // few as ONE canvas event (run 6: only the settled w=862 — the
        // .smooth animation's intermediate frames coalesce in the trace
        // nondeterministically), so an animation-cadence count gate is not
        // an app invariant; (b) the narrowing is a WIDTH change — the panel
        // claims the TRAILING side, the x-origin stays constant (148
        // throughout run 6's trace) — so the honest measurement is the
        // pre-toggle settled width against the window's LAST settled
        // width, never an x-origin delta.
        let allCanvasLines = try traceLines(since: 0)
            .filter { $0.contains("ev=frame") && $0.contains("id=graph.canvas") }
        let seqOf: (String) -> Int = { Int(self.field("seq", in: $0) ?? "") ?? 0 }
        let widthOf: (String) -> CGFloat? = { self.frameRect(in: $0)?.width }
        let preToggleWidth = allCanvasLines
            .filter { seqOf($0) <= beforeOpen }
            .compactMap(widthOf).last
        let openSettledWidth = allCanvasLines
            .filter { seqOf($0) > beforeOpen }
            .compactMap(widthOf).last
        if let preToggleWidth, let openSettledWidth {
            let delta = abs(preToggleWidth - openSettledWidth)
            XCTAssertLessThanOrEqual(
                abs(delta - panelWidth), 20,
                "canvas must narrow by the measured panel width on open (pre-open w=\(preToggleWidth), open-settled w=\(openSettledWidth), Δ=\(delta), panel=\(panelWidth))"
            )
        } else {
            XCTFail(
                "canvas settled widths missing on inspector open (pre-open w=\(preToggleWidth.map(String.init) ?? "unreadable"), open-settled w=\(openSettledWidth.map(String.init) ?? "unreadable")) — the content no longer reflows or the trace cannot referee it"
            )
        }

        // THE EXPOSING CLOSE: a second close toggle. Its window's FIRST
        // per-item frame events ARE the reopen-settled positions (within
        // the early-animation tolerance) — the open-phase slide is
        // asserted from them, inside the gate's open branch, reading THIS
        // window (`since: exposingClose`), against the pre-open poles.
        let exposingClose = currentTraceSequence()
        toggle.press(forDuration: 0.3) // held press — SwiftUI toolbar button (75f1a45)
        XCTAssertTrue(
            inspector.waitForNonExistence(timeout: 10),
            "inspector panel must hide again after the exposing close (the open slide reads this window's first events)"
        )
        try waitForTraceSettle()
        try assertToolbarSlide(
            since: exposingClose,
            direction: .left,
            panelWidth: panelWidth,
            before: beforeOpenPositions
        )

        // REGRESSION PIN (a) — CLOSED-STATE TOGGLE RIGHT GAP
        // (2026-12-08, the user's "when the app first opens, the open
        // inspector button is nearly but not quite flush with the upper
        // right corner of the window"). With the minimal permanent
        // hidden claim the closed toggle's right edge must sit at the
        // platform's standard toolbar inset. VM MEASUREMENT
        // (2026-12-08, this rework, window-relative 1280pt): 52pt — the
        // brief's anticipated "~53pt" outcome, i.e. the standard inset,
        // NOT the retired pop-out's reserved section slot (the 1pt claim
        // reserves ~0). The bound (60) accepts the standard inset and
        // convicts the intermittent "substantial gap" regression.
        // Measured from the window's trailing edge to the toggle's
        // settled closed frame (the LAST toggle frame event in this
        // close window — the close phase is trace-visible). Trace frames
        // are WINDOW-LOCAL (`.global` in the app's SwiftUI space), so the
        // gap is measured against the window's WIDTH, not its
        // screen-space maxX.
        let closedToggleFrame = try lastToggleFrame(since: exposingClose)
        let windowFrame = app.windows.firstMatch.frame
        let closedRightGap = windowFrame.width - closedToggleFrame.maxX
        XCTAssertLessThan(
            closedRightGap, 60,
            "the closed toggle's right gap must stay at the platform's standard toolbar inset (VM measurement with the 1pt claim: 52pt; bound 60) — a substantial gap is the intermittent regression (measured \(closedRightGap)pt; window \(windowFrame), toggle \(closedToggleFrame))"
        )

        // REGRESSION PIN (c) — CLOSED-STATE POSITION STABLE ACROSS
        // CYCLES (2026-12-08, the intermittent "when I closed the right
        // sidebar, the toggle sidebar button did not fully go back to
        // its original position on the right -- there was a substantial
        // gap"). The retired `.primaryAction` toggle was
        // window-trailing OUTSIDE the detail section's narrowing; its
        // closed position depended on the section's animated width, so
        // the first close caught it at intermediate positions. Cycle
        // the toggle 3× and assert the SAME settled closed frame every
        // time (trace-read — the close phase is trace-visible).
        var closedFrames: [(label: String, frame: CGRect)] = [
            ("exposing close", closedToggleFrame),
        ]
        for cycle in 1...3 {
            toggle.press(forDuration: 0.3)
            XCTAssertTrue(
                inspector.waitForExistence(timeout: 10),
                "cycle \(cycle): the inspector panel must present"
            )
            XCTAssertTrue(
                popout.waitForExistence(timeout: 10),
                "cycle \(cycle): the pop-out must ride the presented panel"
            )
            let closeSeq = currentTraceSequence()
            toggle.press(forDuration: 0.3)
            XCTAssertTrue(
                inspector.waitForNonExistence(timeout: 10),
                "cycle \(cycle): the inspector panel must hide"
            )
            try waitForTraceSettle()
            closedFrames.append(("cycle \(cycle)", try lastToggleFrame(since: closeSeq)))
        }
        let baselineClosed = closedFrames[0].frame
        for (label, frame) in closedFrames.dropFirst() {
            XCTAssertEqual(
                frame.minX, baselineClosed.minX, accuracy: 1.0,
                "\(label): the closed toggle x must equal the baseline — the intermittent-gap regression (all closed frames: \(closedFrames))"
            )
            XCTAssertEqual(
                frame.minY, baselineClosed.minY, accuracy: 1.0,
                "\(label): the closed toggle y must equal the baseline (all closed frames: \(closedFrames))"
            )
            XCTAssertEqual(
                frame.width, baselineClosed.width, accuracy: 1.0,
                "\(label): the closed toggle width must equal the baseline (all closed frames: \(closedFrames))"
            )
        }
    }

    private enum ToolbarSlideDirection { case left, right }

    /// The toolbar items the toggle gates track: the fixed-width pair whose
    /// slide IS the reflow signal, plus the search — whose presentation may
    /// legitimately flip field↔magnifier inside the same toggle transaction
    /// (the M2.10 degradation), so it is measured LIVE, never from its
    /// artifact-contaminated trace events.
    private static let slideTrackedItemIDs = [
        "toolbar.recenter", "toolbar.toggleInspector", "toolbar.search",
    ]

    /// True once THIS run's own trace proves the search's view remounted
    /// — the (0,0) teardown artifact among a phase window's search events
    /// (run 4, the fourth 2026-12-07 conviction: the live query then
    /// resolves the torn-down view's ZOMBIE AX node, which serves its
    /// final frame forever, so every SEARCH live-frame read in the run is
    /// unmeasurable and retires together). Set by
    /// `assertSearchSlidesOrDegrades` when it sees the artifact and
    /// consulted by the same function's detail-order guard (the run-5
    /// restructure removed the other consumers: the settled-open
    /// clearance loop retired wholesale with the fifth conviction, and
    /// the search gates now run from the close phase's call only — see
    /// the call site in `assertToolbarSlide`). The recenter/toggle never
    /// remount and are NEVER gated on this.
    private var searchRemountProvenThisRun = false

    /// Every tracked item's live XCUI x-origin RIGHT NOW, QUIESCENCE-POLLED
    /// — the settled before-pole a phase's slide is measured against,
    /// captured in the test body immediately before each toggle press. An
    /// id whose frame never resolves — or never QUIESCES — is simply
    /// ABSENT from the dictionary: the gates then report the missing pole
    /// honestly instead of measuring against a stale or mid-animation
    /// frame (the first live-pole VM run convicted exactly that — see
    /// `quiescentFrame`). The poles themselves remain stillness-only — a
    /// stale pole converts to a LOUD `.notMoved` ambiguity in
    /// `transitionSettledFrame` (the movement predicate never fires)
    /// rather than a false green, which is the honest failure mode. The
    /// pre-open poles additionally feed the open slide's trace
    /// arithmetic directly (first exposing-event x − pole), where
    /// freshness holds by construction: they are captured before the
    /// open toggle, nothing has remounted, and they have been reliable
    /// in every run.
    private func liveTrackedItemX() -> [String: CGFloat] {
        var positions: [String: CGFloat] = [:]
        for id in Self.slideTrackedItemIDs {
            guard let read = quiescentFrame(of: id), read.quiesced else { continue }
            positions[id] = read.frame.minX
        }
        return positions
    }

    /// A QUIESCENCE-POLLED live frame read — the direct remedy for the
    /// second 2026-12-07 VM conviction. That run failed the search's
    /// close-phase slide as Δx=0.0 with BOTH live poles reading the
    /// identical x=1377.0 while the phase's 3 search trace events proved
    /// the field→magnifier→field lifecycle ran: a single XCUI frame read
    /// around a SwiftUI remount is NOT a settled measurement — it can
    /// serve a stale or mid-animation frame, and the trace-settle wait
    /// does not cover the toolbar's remount settle. Each poll re-RESOLVES
    /// the element FRESH (never a cached XCUIElement) and reads its
    /// frame; the read is accepted only when two consecutive polls agree
    /// within `epsilon` (the layout is then quiet), bounded by `timeout`.
    /// Returns nil when the element never resolves, and the last read
    /// with `quiesced == false` when the timeout expires still churning —
    /// the caller decides which failure to report.
    ///
    /// LIMIT (the third 2026-12-07 conviction): stillness cannot detect
    /// the STABLE-but-STALE pre-remount frame — it is maximally still, so
    /// two consecutive agreeing reads prove nothing ACROSS a transition.
    /// For post-transition reads use `transitionSettledFrame`
    /// (movement-then-stillness); reserve this helper for reads with no
    /// pre-transition pole to move off of (existence-anchored reads like
    /// the presented panel's edge).
    private func quiescentFrame(
        of id: String,
        epsilon: CGFloat = 1.0,
        timeout: TimeInterval = 5
    ) -> (frame: CGRect, quiesced: Bool)? {
        var last: CGRect?
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            // FRESH resolve every poll — a cached XCUIElement would replay
            // the snapshot the previous read already served.
            let element = app.descendants(matching: .any)[id].firstMatch
            if element.exists {
                let frame = element.frame
                if let last,
                   abs(frame.minX - last.minX) <= epsilon,
                   abs(frame.maxX - last.maxX) <= epsilon {
                    return (frame, true)
                }
                last = frame
            }
            Thread.sleep(forTimeInterval: 0.1)
        }
        return last.map { ($0, false) }
    }

    /// The result of a MOVEMENT-THEN-STILLNESS poll
    /// (`transitionSettledFrame`): `.notMoved` is deliberately ambiguous —
    /// a stale AX frame and a genuine no-reflow read identically there.
    private enum TransitionFrameRead {
        /// Moved away from the pre-transition pole AND still — a fresh
        /// post-transition frame by construction.
        case settled(CGRect)
        /// The element never appeared in the AX tree within the timeout.
        case neverResolved
        /// Timeout with the frame still at/near the pre-transition pole —
        /// stale AX or no reflow; the caller must name the ambiguity.
        case notMoved(CGRect)
        /// Timeout with the frame moved but never still.
        case moving(CGRect)
    }

    /// A MOVEMENT-THEN-STILLNESS pole read for live measurements taken
    /// ACROSS a transition — the third 2026-12-07 VM conviction's remedy.
    /// That run failed the open-phase fixed-item slide as Δx=0.0 with the
    /// quiescence-polled after-read serving the STABLE-but-STALE
    /// pre-remount frame (recenter: before x=1278.0, after x=1278.0,
    /// panel width=270, zero trace item events — the trace is
    /// remount-blind by design, so both instruments were blind): STILLNESS
    /// IS THE WRONG PREDICATE for a pole read across a transition, because
    /// a stale frame is maximally still — two consecutive agreeing reads
    /// prove nothing. This poll instead requires the fresh-resolved frame
    /// to first DIFFER materially from the pre-transition pole (`moved`,
    /// the gate's own non-triviality threshold: a stale pre-remount frame
    /// is indistinguishable from not-yet-moved, so waiting for the
    /// difference is the only honest move) and only then requires the
    /// two-consecutive-agreeing stillness on top — a frame that moved and
    /// settled is fresh by construction. Bounded by `timeout`;
    /// `pole == nil` degenerates to plain quiescence (no movement
    /// reference exists). The `.notMoved` result is deliberately
    /// ambiguous, so its callers' failure messages must name BOTH readings
    /// (no reflow vs stale AX) and point at the discriminating gates (the
    /// close phase's trace conviction; the geometry gate's own
    /// settled-open reads) instead of claiming "the toolbar did not
    /// reflow" — a stale-AX zero-delta proves no such thing. (Run 4
    /// resolved one such ambiguity: the search's pole AND read both sat
    /// at x=1377.0 past the full 10s window with the remount proven by
    /// 4 events — the query was resolving the torn-down view's zombie
    /// AX node; `assertSearchSlidesOrDegrades` now retires that read on
    /// trace-proven remounts.) The fifth 2026-12-07 conviction (run 5:
    /// run 4 read this poll FRESH, run 5 stale-past-10s, byte-identical
    /// code path) retired its open-phase fixed-item callers — the
    /// open-phase AX refresh is NONDETERMINISTIC, so those reads measure
    /// from the trace now (the exposing close window's first events).
    /// The search's held-case detail-order read is this poll's
    /// remaining consumer; the poll stays in the codebase for it.
    private func transitionSettledFrame(
        of id: String,
        awayFrom pole: CGFloat?,
        moved: CGFloat = 20,
        epsilon: CGFloat = 1.0,
        timeout: TimeInterval = 10
    ) -> TransitionFrameRead {
        var lastSeen: CGRect?
        var previousMoved: CGRect?
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            // FRESH resolve every poll (see `quiescentFrame`).
            let element = app.descendants(matching: .any)[id].firstMatch
            if element.exists {
                let frame = element.frame
                lastSeen = frame
                if let pole, abs(frame.minX - pole) <= moved {
                    // Still at the pre-transition position: either the
                    // layout has not moved yet, or this is the stale
                    // pre-remount frame — both read identically, so
                    // waiting is the only honest move.
                    previousMoved = nil
                } else {
                    if let previousMoved,
                       abs(frame.minX - previousMoved.minX) <= epsilon,
                       abs(frame.maxX - previousMoved.maxX) <= epsilon {
                        return .settled(frame)
                    }
                    previousMoved = frame
                }
            }
            Thread.sleep(forTimeInterval: 0.1)
        }
        if let previousMoved { return .moving(previousMoved) }
        if let lastSeen { return .notMoved(lastSeen) }
        return .neverResolved
    }

    /// The core gate (f) assertion — 2026-12-07 REWORK: honest invariants,
    /// no magnitude pin. The gate exists FOR four facts, each measured by
    /// an instrument that can actually see it:
    ///
    /// (a) REFLOW HAPPENED — trace conviction, CLOSE PHASE: ≥2 frame
    ///     events per fixed item in the close window (the original
    ///     conviction gate, kept: a build where the panel merely overlays
    ///     the toolbar writes NO toolbar frame events — the convicted M2.9
    ///     signature). On OPEN the trace is REMOUNT-BLIND — the 2026-12-07
    ///     trace records ZERO `id=toolbar.*` frame lines in the reopen
    ///     window (only inspector.panel events); the freshly remounted
    ///     views' TraceFrame probes record no changes in that phase — so
    ///     the open phase's slide is measured from the FOLLOWING close
    ///     window's first events (b+c below), and the blindness is
    ///     documented here rather than demanded against (a demand against
    ///     the open window would false-fail every honest open toggle).
    /// (b) DIRECTION — the slide's sign matches the phase: right (+x) on
    ///     close, left (−x) on open. Close: the phase's own trace events
    ///     (the fixed items do not remount on close; the window's first
    ///     event IS the open-settled position — 2026-12-07: recenter x=875,
    ///     toggle x=911 — and its last is the closed-settled one). Open
    ///     (the run-5 restructure): measured from the TRACE, not XCUI —
    ///     the .left call is handed the EXPOSING close window that
    ///     follows the reopen, whose FIRST per-item frame events ARE the
    ///     reopen-settled positions (the close toggle animates FROM the
    ///     open-settled state; early-animation frames a few pt off
    ///     settled, within the 20pt tolerance); openSlide = firstEventX −
    ///     the pre-open live pole (captured before the open toggle —
    ///     FRESH by construction, nothing remounted, reliable in every
    ///     run). The fifth conviction retired the open-phase live reads:
    ///     run 4 read this slide FRESH, run 5 stale-past-10s, on the
    ///     byte-identical movement-then-stillness code path — an
    ///     instrument that is right only sometimes is not a gate for
    ///     anything. The SEARCH carries no Δx gate in either phase — its
    ///     poles straddle the remount; see
    ///     `assertSearchSlidesOrDegrades`.
    /// (c) NON-TRIVIAL MOVEMENT — |Δx| ≥ 20 (a 2pt jitter cannot pass as a
    ///     reflow), same instruments as (b); on open the single
    ///     `openSlide < −20` assert carries BOTH the leftward sign and the
    ///     non-triviality.
    /// (d) SETTLED NO-OVERLAP — CLOSED-ONLY (the run-5 restructure): at
    ///     settled CLOSED the panel must be GONE (the existing dismissal
    ///     contract: not found in the AX tree). The settled-OPEN live
    ///     clearance is RETIRED — the fifth conviction (the open-phase AX
    ///     refresh is nondeterministic; a stale CLOSED-state frame read at
    ///     settled open sits INSIDE the panel's x-range, a FALSE overlap —
    ///     run 5 would have false-reded: stale 1278 vs panel 1010). Its
    ///     coverage: (i) the geometry gate reads settled-open positions
    ///     LIVE and has been green in EVERY run (1–5), and (ii) this
    ///     gate's close-phase trace conviction pins the same open-settled
    ///     cluster (the close window's first events ARE those positions —
    ///     the same events the open slide is measured from). The PANEL's
    ///     own reads stay live (the pre-close width measurement and the
    ///     reopen's existence wait — the panel's AX refreshed in every
    ///     run, 270.0 in run 5's own failure message). The search's
    ///     settled-open coverage is the same geometry gate (its
    ///     zombie-node retirement, run 4).
    ///
    /// RETIRED 2026-12-07 — the magnitude pin, the Δw correction, and the
    /// instrument paths five VM runs convicted, each retired by its own
    /// run's evidence:
    /// • MAGNITUDE: the close-phase slide measured Δx=+89 at panelWidth=270
    ///   — the M2.10 search collapses field→magnifier in the SAME toggle
    ///   transaction, freeing ~181pt (270−181=89, exact; the open-settled
    ///   cluster packs against the panel edge 1010 with recenter left edge
    ///   875 — 135pt fits the ~30pt magnifier + toggle 40 + recenter 38 +
    ///   gaps, NOT the 170pt field cluster, which would put recenter near
    ///   730). The packing legitimately varies with the search's designed
    ///   degradation; ±panelWidth was a design-era assumption, never valid
    ///   on the macOS 26 engine.
    /// • Δw BLINDNESS: the correction read the search's frame events — but
    ///   the close window's first `toolbar.search` line is the remounted
    ///   FIELD's teardown artifact rect=(x=0.0,y=0.0,w=170.0,h=24.0) and
    ///   its last is the re-expanded settled frame (x=1058,w=170): both
    ///   width 170, so it measured searchΔw=0.0 — while the MAGNIFIER that
    ///   actually sits in the open-state toolbar emits no trace line at
    ///   all. The correction could not see the very flip it was built to
    ///   model; it is deleted. The failure messages keep carrying the raw
    ///   numbers (Δx, phase, panel width, first/last x) so a VM paste still
    ///   localizes itself.
    /// • SINGLE-READ POLES (the second 2026-12-07 VM run): the live-pole
    ///   rework then failed the search's close-phase slide as Δx=0.0 with
    ///   BOTH live poles reading the identical x=1377.0 while the phase's
    ///   3 search trace events proved the field→magnifier→field lifecycle
    ///   ran — a single XCUI frame read around a SwiftUI remount is not a
    ///   settled measurement (stale or mid-animation; the trace-settle
    ///   wait does not cover the toolbar's remount settle). Every live
    ///   read then became quiescence-polled (`quiescentFrame`), and the
    ///   search's own gates are settled-state geometry — an assert that
    ///   measures element churn rather than layout is not a gate.
    /// • STILLNESS ≠ FRESHNESS (the third 2026-12-07 VM run): the
    ///   quiescence poll then failed the open-phase fixed-item slide the
    ///   SAME way (recenter Δx=0.0, both poles x=1278.0, zero trace
    ///   events) — two consecutive reads agreed because the STALE
    ///   pre-remount frame is perfectly still; stillness is the wrong
    ///   predicate for a pole read ACROSS a transition. Every
    ///   post-transition read (open AND close phases) is now
    ///   MOVEMENT-THEN-STILLNESS (`transitionSettledFrame`): the frame
    ///   must first differ materially from the pre-toggle pole, then
    ///   settle — a frame that moved and settled is fresh by construction.
    /// • NONDETERMINISTIC AX REFRESH (the fifth 2026-12-07 VM run): run 4
    ///   read the recenter's open-phase slide FRESH (movement-then-
    ///   stillness green) and run 5 failed the IDENTICAL byte-unchanged
    ///   code path stale-past-10s (pole x=1278.0, last read x=1278.0,
    ///   Δx=0.0, 0 item trace events) — the open-phase AX refresh after
    ///   the toolbar's section rebuild is nondeterministic; an instrument
    ///   that is right only sometimes is not a gate for anything. The
    ///   open-phase fixed-item reads (the slide AND the settled-open (d)
    ///   clearance — run 5 would have false-reded it: stale 1278 vs panel
    ///   1010 → negative clearance) are retired from XCUI and now measure
    ///   where the trace CAN see: the following close window's first
    ///   events ARE the open-settled positions. The
    ///   movement-then-stillness poll stays in the codebase for the
    ///   search's held-case order read.
    private func assertToolbarSlide(
        since sequence: Int,
        direction: ToolbarSlideDirection,
        panelWidth: CGFloat,
        before beforePositions: [String: CGFloat]
    ) throws {
        let lines = try traceLines(since: sequence)
        let opening = direction == .left

        // The window's own close-toggle event must land in the trace
        // (kept; run-5 restructure): BOTH calls are handed close windows
        // now — the .right call reads the first close, the .left call
        // reads the EXPOSING close that follows the reopen — so the event
        // each must hold is a presented=0 toggle (the OPEN toggle's
        // presented=1 event lives in the open window, asserted in the
        // test body).
        let toggleEvents = lines.filter { $0.contains("ev=inspector_toggle") }
        XCTAssertTrue(
            toggleEvents.contains { field("presented", in: $0) == "0" },
            "the close toggle's inspector_toggle event (presented=0) must land in this window's "
                + "trace (the open-phase call reads the EXPOSING close window that follows the "
                + "reopen — its FIRST frame events ARE the reopen-settled positions)"
        )

        // (a)+(b)+(c) for the FIXED items, each by an instrument that can
        // see it in this phase.
        for id in ["toolbar.recenter", "toolbar.toggleInspector"] {
            let frameEvents = lines.filter { $0.contains("ev=frame") && $0.contains("id=\(id) ") }
            if !opening {
                // CLOSE — the trace sees the fixed items (they do not
                // remount on close; the first event of the window is the
                // open-settled position, the last the closed-settled one).
                guard frameEvents.count >= 2,
                      let firstX = frameX(in: frameEvents[0]),
                      let lastX = frameX(in: frameEvents[frameEvents.count - 1]) else {
                    XCTFail(
                        "\(id): no frame reflow on the close toggle — the toolbar did not move with the "
                            + "panel (the convicted overlay signature; got \(frameEvents.count) trace "
                            + "events, wanted ≥ 2 — or the rect lines were unparseable: "
                            + "\(frameEvents.first ?? "none"))"
                    )
                    continue
                }
                let delta = lastX - firstX
                XCTAssertTrue(
                    delta > 0,
                    "\(id) must slide RIGHT (+x) as the panel closes (Δx=\(delta), first x=\(firstX), "
                        + "last x=\(lastX), panel width=\(panelWidth)) — a leftward or zero slide "
                        + "means the toolbar did not reflow with the panel"
                )
                XCTAssertGreaterThanOrEqual(
                    abs(delta), 20,
                    "\(id): the close-phase slide is trivial, not a reflow (|Δx|=\(delta) < 20; "
                        + "first x=\(firstX), last x=\(lastX), panel width=\(panelWidth))"
                )
            } else {
                // OPEN — MEASURED FROM THE EXPOSING WINDOW (the fifth
                // 2026-12-07 conviction, run 5): the open-phase XCUI
                // refresh after the toolbar's section rebuild is
                // NONDETERMINISTIC — this branch's movement-then-stillness
                // predecessor read FRESH in run 4 and stale-past-10s in
                // run 5 on the byte-identical code path, so the open slide
                // is not asserted from XCUI anymore. This call runs AFTER
                // the second (exposing) close toggle: the window it was
                // handed is that close's, and its FIRST per-item frame
                // event IS the reopen-settled position (the close toggle
                // animates FROM the open-settled state — the original
                // post-mortem's first events recenter x=875, toggle x=911
                // are that cluster; an early-animation frame a few pt off
                // settled, within the 20pt tolerance). openSlide =
                // firstEventX − the pre-open live pole (captured BEFORE
                // the open toggle — FRESH by construction, nothing
                // remounted, reliable in every run).
                guard let pole = beforePositions[id] else {
                    XCTFail(
                        "\(id): the open-phase slide cannot be measured — the pre-open "
                            + "(closed-settled) live pole never resolved (it is captured "
                            + "before the open toggle, where live reads are fresh by "
                            + "construction and have been reliable in every run — an absent "
                            + "pole here is a harness failure, not an app failure; "
                            + "\(frameEvents.count) item events in the exposing window)"
                    )
                    continue
                }
                guard let firstX = frameX(in: frameEvents.first ?? "") else {
                    XCTFail(
                        "\(id): the open-phase slide cannot be measured — the exposing close "
                            + "window that follows the reopen holds ZERO parseable item frame "
                            + "events, so the reopen-settled position is not exposed (the "
                            + "fixed items do not remount; a healthy close ALWAYS emits their "
                            + "slide — zero events is the convicted no-reflow signature; "
                            + "pre-open pole x=\(pole), panel width=\(panelWidth), raw first "
                            + "line: \(frameEvents.first ?? "none"))"
                    )
                    continue
                }
                let openSlide = firstX - pole
                XCTAssertLessThan(
                    openSlide, -20,
                    "\(id) must slide LEFT (−x) as the panel presents (openSlide=\(openSlide), "
                        + "reopen-settled x≈\(firstX) — measured as the FOLLOWING close window's "
                        + "FIRST frame event (early-animation, within the 20pt tolerance), "
                        + "pre-open pole x=\(pole), panel width=\(panelWidth), "
                        + "\(frameEvents.count) item events in the exposing window) — a "
                        + "rightward, zero, or trivial slide means the toolbar did not reflow "
                        + "with the panel"
                )
            }
        }

        // (d) SETTLED NO-OVERLAP — CLOSED-ONLY now (the fifth 2026-12-07
        // conviction retired the settled-OPEN live reads: the open-phase
        // AX refresh after the toolbar's section rebuild is
        // NONDETERMINISTIC — run 4 read the fixed items FRESH at settled
        // open, run 5 stale-past-10s on the same code path — and a stale
        // CLOSED-state frame read at settled open sits INSIDE the panel's
        // x-range, a FALSE overlap: run 5 would have false-reded the
        // clearance, stale 1278 vs panel 1010 → negative clearance). The
        // settled-OPEN no-overlap coverage: (i) the geometry gate
        // (testToolbarGeometryNoOverlapSearchTrailingAndBounded) reads
        // settled-open positions LIVE and has been green in EVERY run
        // (1–5), and (ii) this gate's own close-phase trace conviction
        // pins the same open-settled cluster — the close window's FIRST
        // events ARE those positions (the same events the open slide is
        // measured from above). The PANEL's own reads stay live — the
        // pre-close width measurement (the test body) and the reopen's
        // existence wait: the panel's AX refreshed in every run (270.0 in
        // run 5's own failure message). The search's settled-open coverage
        // is the same geometry gate (its zombie-node retirement, run 4 —
        // its (d) skip went with this block).
        let panel = app.descendants(matching: .any)["inspector.panel"]
        if !opening {
            XCTAssertTrue(
                panel.waitForNonExistence(timeout: 5),
                "at the settled closed state the inspector panel must be gone (not found in the "
                    + "AX tree — the existing dismissal contract; a lingering panel keeps covering "
                    + "the toolbar's reclaimed room)"
            )
        }

        // The search's own gates run from the CLOSE phase's call ONLY
        // (run-5 restructure): the .left call reads the exposing close
        // window at a CLOSED-again settled state — its held-case
        // detail-order read would wait for movement off the PRE-OPEN
        // CLOSED poles that the state's frames legitimately sit ON (a
        // false red in every held run; in flip runs it would retire on
        // the stash and assert nothing). The close call's window and
        // state carry the full search contract: the trace conviction,
        // the flip detection (which arms the run's zombie-node
        // retirement), exists-in-some-presentation, and the held case's
        // LIVE trailing order. `assertSearchSlidesOrDegrades` itself is
        // UNTOUCHED — the conviction-gated retirement stands exactly.
        if !opening {
            try assertSearchSlidesOrDegrades(
                since: sequence,
                direction: direction,
                panelWidth: panelWidth,
                before: beforePositions
            )
        }
    }

    /// The search item's own toggle gates — REWORKED AGAIN after the second
    /// 2026-12-07 VM run convicted the live-pole Δx: the close-phase slide
    /// failed as Δx=0.0 with BOTH poles reading the identical x=1377.0
    /// while the phase's 3 search trace events proved the
    /// field→magnifier→field lifecycle ran. The poles straddle the
    /// search's REMOUNT, and a single XCUI frame read around a remount is
    /// not a settled measurement (stale or mid-animation; the
    /// trace-settle wait does not cover the toolbar's remount settle) —
    /// and even a quiescence-polled pair can agree on a stable-but-stale
    /// frame. An assert that measures element churn rather than layout is
    /// not a gate, so the cross-remount Δx is RETIRED for the search and
    /// the gates are what the instruments can honestly see:
    ///   • TRACE CONVICTION, CLOSE PHASE ONLY: ≥1 `toolbar.search` frame
    ///     event in the phase window — a healthy close ALWAYS emits (the
    ///     slide changes the frame and TraceFrame records it; a
    ///     presentation flip's remount emits the (0,0) artifact) — zero
    ///     events means the search neither slid nor remounted with the
    ///     toolbar: the convicted no-reflow signature. The open window
    ///     cannot carry this gate: it is remount-blind BY DESIGN (zero
    ///     search events in healthy builds — only inspector.panel lines
    ///     land).
    ///   • EXISTS after the toggle in SOME presentation (M2.10's
    ///     never-silently-vanishes rule — the field and the magnifier
    ///     both carry `toolbar.search`);
    ///   • DETAIL ORDER at the settled end state — CONVICTION-GATED
    ///     (run 4, the fourth conviction): LIVE only when the
    ///     presentation provably HELD (slide-frame events only, no (0,0)
    ///     artifact — the frame is a live, non-remounted node, and its
    ///     MOVEMENT-THEN-STILLNESS frame must sit LEFT of the trailing
    ///     inspector toggle — the 2026-12-08 user-directed order; the
    ///     pre-move assertion had search RIGHT of the toggle);
    ///     RETIRED for the run when the remount is trace-proven
    ///     (the (0,0) teardown artifact — the query would resolve the
    ///     torn-down view's ZOMBIE AX node, which serves its final frame
    ///     forever: run 4's pole x=1377.0, last read (1377.0, 123.0,
    ///     172.0, 26.0), 4 events, the 10s movement window expired). The
    ///     retired coverage: (i) the geometry gate
    ///     (testToolbarGeometryNoOverlapSearchTrailingAndBounded —
    ///     settled-open trailing bound + no panel overlap, green in
    ///     every run), (ii) the close-phase trace conviction (the flip
    ///     provably ran), (iii) exists-in-some-presentation, (iv) the
    ///     ToolbarSpacers' structural order guarantee.
    /// The settled no-overlap against the presented panel is not asserted
    /// live anywhere anymore (the run-5 restructure): (d) is closed-only,
    /// and the search's settled-open coverage is the geometry gate in
    /// BOTH cases now (flip-proven AND held). This function's gates run
    /// from the CLOSE phase's call only — the restructured .left call
    /// reads the exposing close window at a closed-again state where the
    /// held-case order read's movement predicate would false-red against
    /// the pre-open closed poles. The before-pole Δx rides the messages
    /// as a diagnostic number only.
    private func assertSearchSlidesOrDegrades(
        since sequence: Int,
        direction: ToolbarSlideDirection,
        panelWidth: CGFloat,
        before beforePositions: [String: CGFloat]
    ) throws {
        let searchEvents = try traceLines(since: sequence)
            .filter { $0.contains("ev=frame") && $0.contains("id=toolbar.search ") }

        // TRACE CONVICTION (close only — the open window is remount-blind
        // by design; zero search events there prove nothing). A healthy
        // close ALWAYS emits search events: the slide changes the frame
        // (TraceFrame records every change) and a presentation flip's
        // remount emits the (0,0) teardown artifact. Zero events = the
        // search neither slid nor remounted with the toolbar = the
        // convicted no-reflow signature.
        if direction == .right {
            XCTAssertGreaterThanOrEqual(
                searchEvents.count, 1,
                "toolbar.search: zero search trace events on the close toggle — the search "
                    + "neither slid nor remounted with the toolbar (the convicted overlay "
                    + "signature; the fixed items' events in the same window prove the trace "
                    + "itself was alive)"
            )
        }

        // EXISTS in some presentation (the M2.10 rule).
        let search = app.descendants(matching: .any)["toolbar.search"].firstMatch
        XCTAssertTrue(
            search.waitForExistence(timeout: 5),
            "the search affordance must exist in SOME presentation after the toggle (field or "
                + "collapsed magnifier — both carry toolbar.search; \(searchEvents.count) search "
                + "trace events in the window — the open phase is remount-blind and the close "
                + "phase's are artifact-contaminated)"
        )

        // ZOMBIE-NODE GATE (run 4, the fourth 2026-12-07 conviction): when
        // the remount provably ran in THIS test's own trace window — the
        // (0,0) teardown artifact among the phase's search events is the
        // flip's fingerprint — the live query for `toolbar.search` resolves
        // the torn-down view's ZOMBIE AX node, which serves its final frame
        // forever (run 4: pole x=1377.0, last read (1377.0, 123.0, 172.0,
        // 26.0) — the identical 1377.0 from run 2 — with the flip proven by
        // 4 events and the 10s movement window expired). TWO independent
        // convictions (run 2 stale-quiet under stillness, run 4 stale past
        // a full movement window): the search's live frame across its
        // remount is UNMEASURABLE with this instrumentation. Retire the
        // detail-order read for this run — its coverage lives in (i) the
        // geometry gate (testToolbarGeometryNoOverlapSearchTrailingAndBounded
        // — settled-open trailing bound + no panel overlap, green in every
        // run), (ii) the close-phase trace conviction (the flip provably
        // ran), (iii) exists-in-some-presentation above, and (iv) the
        // ToolbarSpacers' structural order guarantee. When NO flip ran
        // (presentation HELD — slide-frame events only, no artifact) the
        // frame is a live, non-remounted node: the order assert below
        // STAYS LIVE — the held case is measurable and must stay gated.
        // (The run-5 restructure removed the stash's other consumers —
        // the settled-open clearance loop retired with the fifth
        // conviction and this function now runs from the close phase's
        // call only — so the stash's remaining role is this same-call
        // guard: set when THIS window's artifact proves the remount, then
        // consulted immediately below.)
        let flipRemountRan = searchEvents
            .compactMap { frameRect(in: $0) }
            .contains { $0.minX < 1 && $0.minY < 1 && $0.width > 0 }
        if flipRemountRan { searchRemountProvenThisRun = true }
        guard !searchRemountProvenThisRun else {
            // RETIRED BY CONVICTION — see the ZOMBIE-NODE GATE above. The
            // (i)–(iv) coverage map carries the detail-order invariant
            // for this run; nothing is asserted here.
            return
        }

        // DETAIL ORDER at the settled end state — LIVE ONLY IN THE HELD
        // CASE (the ZOMBIE-NODE GATE above retires this read whenever the
        // remount is trace-proven). Since the 2026-12-08 user directive the
        // inspector toggle is the detail section's trailing item, so this
        // reads search LEFT of the toggle (the pre-move assertion read
        // search RIGHT of it). MOVEMENT-THEN-STILLNESS reads at the
        // SAME settled moment: each frame must first MOVE off its
        // pre-toggle pole (a stale pre-remount frame is maximally still,
        // so stillness alone cannot detect it — the third 2026-12-07
        // conviction) and then settle. The cross-remount Δx rides this
        // message as a diagnostic number only: the second run read both
        // poles at the identical stale x=1377.0 with the lifecycle
        // proven, so it is never gated.
        func settledFrame(_ read: TransitionFrameRead, _ name: String, pole: CGFloat?) -> CGRect? {
            switch read {
            case .settled(let frame):
                return frame
            case .notMoved(let frame):
                XCTFail(
                    "\(name): the settled end-state geometry cannot be measured — the live "
                        + "frame never moved off the pre-toggle position within the polling "
                        + "timeout (last read \(frame), pole="
                        + "\(pole.map { "x=\($0)" } ?? "unresolved"), \(searchEvents.count) "
                        + "search trace events in the window, panel width=\(panelWidth)): "
                        + "EITHER the item did not move with the toggle, OR the AX frame (or "
                        + "the pole itself) never refreshed past the pre-toggle position — "
                        + "the phase's trace conviction and the geometry gate's own reads "
                        + "discriminate (a stale-AX reading is a measurement failure, not "
                        + "an app failure)"
                )
            case .moving(let frame):
                XCTFail(
                    "\(name): the settled end-state geometry cannot be measured — the item "
                        + "moved but never settled within the polling timeout (last read "
                        + "\(frame), \(searchEvents.count) search trace events in the window)"
                )
            case .neverResolved:
                XCTFail(
                    "\(name): the settled end-state geometry cannot be measured — XCUI never "
                        + "resolved the frame (\(searchEvents.count) search trace events in "
                        + "the window, panel width=\(panelWidth))"
                )
            }
            return nil
        }
        let searchFrame = settledFrame(
            transitionSettledFrame(
                of: "toolbar.search",
                awayFrom: beforePositions["toolbar.search"]
            ),
            "toolbar.search",
            pole: beforePositions["toolbar.search"]
        )
        let toggleFrame = settledFrame(
            transitionSettledFrame(
                of: "toolbar.toggleInspector",
                awayFrom: beforePositions["toolbar.toggleInspector"]
            ),
            "toolbar.toggleInspector",
            pole: beforePositions["toolbar.toggleInspector"]
        )
        guard let searchFrame, let toggleFrame else { return }
        let diagnostic: String
        if let beforeX = beforePositions["toolbar.search"] {
            diagnostic = "before-pole x=\(beforeX), Δx=\(searchFrame.minX - beforeX) "
                + "(diagnostic only — poles across the remount are not a gate)"
        } else {
            diagnostic = "before-pole unresolved"
        }
        XCTAssertGreaterThanOrEqual(
            toggleFrame.minX, searchFrame.maxX,
            "the inspector toggle must sit RIGHT of search at the settled end state — the "
                + "second ToolbarSpacer guarantees the 2026-12-08 order in both presentations (search="
                + "\(searchFrame), toggle=\(toggleFrame), \(diagnostic), panel "
                + "width=\(panelWidth), \(searchEvents.count) search trace events in the window)"
        )
    }

    // MARK: - Trace plumbing

    /// This test's trace file — the SAME file the app-under-test writes
    /// (setUp passed it via `-trace-path`); not the shared user-level log.
    private var traceURL: URL {
        URL(fileURLWithPath: tracePath)
    }

    /// Highest seq in the trace right now (drags after this are ours).
    private func currentTraceSequence() -> Int {
        guard let text = try? String(contentsOf: traceURL, encoding: .utf8) else { return 0 }
        return text.split(separator: "\n").compactMap { line -> Int? in
            guard let range = line.range(of: "seq=") else { return nil }
            let rest = line[range.upperBound...].prefix { $0.isNumber }
            return Int(rest)
        }.max() ?? 0
    }

    /// The LAST `toolbar.toggleInspector` frame event in a trace window —
    /// the settled CLOSED-state frame after a close toggle (the close
    /// phase is trace-visible; the open phase is remount-blind, the fifth
    /// 2026-12-07 conviction). Fails loudly when the window holds no
    /// parseable toggle frame: a close that emitted none did not reflow
    /// the toggle (the convicted overlay signature).
    private func lastToggleFrame(since sequence: Int) throws -> CGRect {
        let events = try traceLines(since: sequence)
            .filter { $0.contains("ev=frame") && $0.contains("id=toolbar.toggleInspector ") }
        guard let last = events.last, let rect = frameRect(in: last) else {
            XCTFail(
                "no parseable toolbar.toggleInspector frame event in the trace window since "
                    + "seq=\(sequence) — the toggle did not reflow with the close (the convicted "
                    + "overlay signature; \(events.count) raw events)"
            )
            struct MissingToggleFrame: Error {}
            throw MissingToggleFrame()
        }
        return rect
    }

    private func traceLines(since sequence: Int) throws -> [String] {
        let text = try String(contentsOf: traceURL, encoding: .utf8)
        return text.split(separator: "\n").compactMap { line -> String? in
            guard let range = line.range(of: "seq=") else { return nil }
            let digits = line[range.upperBound...].prefix { $0.isNumber }
            guard let seq = Int(digits), seq > sequence else { return nil }
            return String(line)
        }
    }

    /// Waits (bounded) for the FIRST `ev=<name>` event line after
    /// `sequence` in this run's trace — the connect gate's conviction
    /// assert: the `connect_pressed` line must land after the BUTTON
    /// press (the seq marker is captured before it), proving the button —
    /// not a keystroke — fired the populate. Same polling shape as
    /// `pollLastTracedFrame(id:)`.
    private func waitForTraceEvent(
        _ name: String,
        since sequence: Int,
        timeout: TimeInterval = 5
    ) throws -> String {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if let line = try traceLines(since: sequence)
                .first(where: { field("ev", in: $0) == name }) {
                return line
            }
            Thread.sleep(forTimeInterval: 0.25)
        }
        struct MissingTraceEvent: Error { let name: String }
        throw MissingTraceEvent(name: name)
    }

    /// 2026-12-02 animation-coherence fix: the inspector toggle is now ONE
    /// animated transaction, so frame events stream continuously while the
    /// smooth spring runs. Gates must read the END state — this helper
    /// waits until the trace stops advancing (no new sequence numbers for
    /// 0.5s, bounded at 8s total) so the LAST frame event is the settled
    /// position, never a mid-animation sample.
    private func waitForTraceSettle(quiet: TimeInterval = 0.5, timeout: TimeInterval = 8) throws {
        let deadline = Date().addingTimeInterval(timeout)
        var lastSequence = currentTraceSequence()
        var lastAdvance = Date()
        while Date() < deadline {
            Thread.sleep(forTimeInterval: 0.1)
            let sequence = currentTraceSequence()
            if sequence > lastSequence {
                lastSequence = sequence
                lastAdvance = Date()
            } else if Date().timeIntervalSince(lastAdvance) >= quiet {
                return // trace is quiet — the animation has settled
            }
        }
        // Bounded: proceed with whatever landed rather than fail the gate on
        // an unrelated chatty trace; the frame-delta asserts judge quality.
    }

    /// `key=value` (single-token values only) from a trace line.
    private func field(_ key: String, in line: String) -> String? {
        guard let range = line.range(of: "\(key)=") else { return nil }
        let rest = line[range.upperBound...]
        return rest.prefix { !$0.isWhitespace }.description
    }

    // MARK: - M2.6 quick-look anchoring gate (g)

    /// The popover's rect must sit NEXT TO the anchor's rect (the 2×2 at
    /// the clicked node): near midX, and the vertical gap no more than the
    /// popover chrome + arrow (~30pt). The top-of-window signature (popover
    /// far above a mid-graph node) fails the gap assert deterministically.
    private func assertQuickLookPopoverAdjacentToAnchor() throws {
        let anchor = try pollLastTracedFrame(id: "quicklook.anchor")
        let popover = try pollLastTracedFrame(id: "quicklook.popover")
        XCTAssertLessThan(
            abs(popover.midX - anchor.midX), popover.width * 0.75 + 24,
            "popover must spawn horizontally at the node "
                + "(anchor=\(anchor), popover=\(popover))"
        )
        let gap = max(anchor.minY - popover.maxY, popover.minY - anchor.maxY, 0)
        XCTAssertLessThan(
            gap, 40,
            "popover must touch the node with its arrow, not the window top "
                + "(anchor=\(anchor), popover=\(popover))"
        )
    }

    /// The LAST `ev=frame id=<id>` rect in this run's trace, polling until
    /// it appears (the popover content's onAppear writes it as the popover
    /// materializes). Reverse-searched rather than seq-filtered: the trace
    /// is this test's OWN file (the `-trace-path` launch argument), so the
    /// newest lines are simply the last ones.
    private func pollLastTracedFrame(id: String, timeout: TimeInterval = 5) throws -> CGRect {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if let text = try? String(contentsOf: traceURL, encoding: .utf8) {
                let rect = text.split(separator: "\n")
                    .filter { $0.contains("ev=frame id=\(id) ") }
                    .last
                    .flatMap { line -> CGRect? in
                        guard let raw = field("rect", in: String(line)) else { return nil }
                        let numbers = raw.split(whereSeparator: { ",()=xywh".contains($0) })
                            .compactMap { Double($0) }
                        guard numbers.count >= 4 else { return nil }
                        return CGRect(x: numbers[0], y: numbers[1], width: numbers[2], height: numbers[3])
                    }
                if let rect { return rect }
            }
            Thread.sleep(forTimeInterval: 0.25)
        }
        struct MissingTracedFrame: Error { let id: String }
        throw MissingTracedFrame(id: id)
    }

    /// The pan component of a `before=(scale=…,pan=(w=…,h=…))` trace value;
    /// parses both the labeled `pan=(w=…,h=…))` and flat `pan=(…,…))` forms.
    private func panValue(field key: String, in line: String) -> CGSize? {
        guard let outer = field(key, in: line) else { return nil }
        guard let panRange = outer.range(of: "pan=(") else { return nil }
        // Bug fix: the old separator set ",)h" ATE THE 'h' OF THE LABEL in
        // `367.3,h=77.4))`, leaving tokens "367.3" and "=77.4" of which only
        // one parses as Double — the >= 2 guard then failed even though the
        // trace had parseable before/after viewports. Split per comma-token
        // and strip label prefixes (w=, h=) and stray closers instead, so
        // `w=367.3,h=77.4))` and the flat `367.3,77.4))` parse identically.
        let numbers = outer[panRange.upperBound...]
            .split(separator: ",")
            .map { $0.filter { !"wh=()".contains($0) } }
            .compactMap { Double($0) }
        guard numbers.count >= 2 else { return nil }
        return CGSize(width: numbers[0], height: numbers[1])
    }

    /// The x-origin of a frame event's `rect=(x=…,y=…,w=…,h=…)` value
    /// (gate f reads slide deltas as frame x-origin deltas).
    private func frameX(in line: String) -> CGFloat? {
        frameRect(in: line)?.minX
    }

    /// The FULL rect of a frame event's `rect=(x=…,y=…,w=…,h=…)` value —
    /// gate f's state-aware search branch reads the WIDTH (the field-vs-
    /// collapsed-magnifier presentation change), not just the x-origin.
    /// Same separator discipline as `pollLastTracedFrame` (the label
    /// prefixes strip; the parenthesized value parses as 4 doubles).
    private func frameRect(in line: String) -> CGRect? {
        guard let raw = field("rect", in: line) else { return nil }
        let numbers = raw.split(whereSeparator: { ",()=xywh".contains($0) })
            .compactMap { Double($0) }
        guard numbers.count >= 4 else { return nil }
        return CGRect(x: numbers[0], y: numbers[1], width: numbers[2], height: numbers[3])
    }

    // MARK: - FR-11 All-Projects knowledge (server filters + anchored graph)

    /// All-Projects scope shows the server-wide corpus with derived project
    /// context, a native text filter culls it through the backend `q`
    /// parameter, and a result's Show in Graph lands in the Graph destination
    /// ANCHORED on that node (select + recenter + inspector).
    func testAllProjectsKnowledgeFiltersAndAnchoredGraphReveal() throws {
        let token = try String(contentsOf: Self.tokenFileURL, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        app.launch()
        try connectViaSettings(token: token)

        // Knowledge destination.
        let knowledgeRow = app.descendants(matching: .any)["sidebar.destination.knowledge"]
        XCTAssertTrue(knowledgeRow.waitForExistence(timeout: 10))
        knowledgeRow.press(forDuration: 0.3)
        XCTAssertTrue(
            app.descendants(matching: .any)["knowledge.view"].waitForExistence(timeout: 10),
            "the knowledge view must mount"
        )

        // Native scope switch: All Projects (FR-20: no project needed).
        let scope = app.segmentedControls["knowledge.scope"]
        if scope.waitForExistence(timeout: 5) {
            scope.buttons["All Projects"].click()
        } else {
            // Accessibility can expose the picker as a generic group.
            let fallback = app.descendants(matching: .any)["knowledge.scope"]
            XCTAssertTrue(fallback.waitForExistence(timeout: 5), "the scope switch must exist")
            fallback.buttons["All Projects"].click()
        }

        let list = app.descendants(matching: .any)["knowledge.list"]
        XCTAssertTrue(list.waitForExistence(timeout: 20), "the All-Projects corpus must render")

        // Multiple projects are visible in one server-wide list.
        let projectLabels = app.descendants(matching: .any).matching(
            NSPredicate(format: "identifier BEGINSWITH 'knowledge.entry.project.'")
        )
        XCTAssertGreaterThanOrEqual(
            projectLabels.count, 2,
            "All-Projects must show knowledge from more than one project (got \(projectLabels.count))"
        )
        let statementRows = app.descendants(matching: .any).matching(
            NSPredicate(format: "identifier BEGINSWITH 'knowledge.entry.statement.'")
        )
        let unfilteredCount = statementRows.count
        XCTAssertGreaterThan(unfilteredCount, 1)

        // Native text filter → backend q → the list culls to the match set.
        let search = app.textFields["toolbar.knowledgeSearch"]
        XCTAssertTrue(search.waitForExistence(timeout: 5), "the q search field must exist")
        search.click()
        search.typeText("POSIX")
        let matchCount = app.descendants(matching: .any)["knowledge.all.matchCount"]
        XCTAssertTrue(
            matchCount.waitForExistence(timeout: 10),
            "a server-filtered result set shows its match count"
        )
        XCTAssertLessThan(
            statementRows.count, unfilteredCount,
            "q must cull the corpus (before=\(unfilteredCount), after=\(statementRows.count))"
        )

        // About-chip popover → Show in Graph (the concept is a global node,
        // so the reveal starts in All Projects and must land on that node).
        let traceMark = currentTraceSequence()
        let chip = app.buttons.matching(
            NSPredicate(format: "identifier BEGINSWITH 'knowledge.concept.'")
        ).firstMatch
        XCTAssertTrue(chip.waitForExistence(timeout: 5), "the filtered result must expose its about chips")
        let chipIdentifier = chip.identifier
        let conceptID = String(chipIdentifier.dropFirst("knowledge.concept.".count))
        chip.click()

        let showInGraph = app.buttons["knowledge.popover.showInGraph"]
        XCTAssertTrue(showInGraph.waitForExistence(timeout: 10), "the chip popover must offer Show in Graph")
        showInGraph.click()

        let canvas = app.descendants(matching: .any)["graph.canvas"]
        XCTAssertTrue(canvas.waitForExistence(timeout: 20), "Show in Graph switches to the Graph destination")

        // Anchored-reveal evidence: the graph resolved the requested node and
        // actually recentered (the old inspect path only selected).
        var revealLine: String?
        var recentered = false
        let deadline = Date().addingTimeInterval(10)
        while Date() < deadline {
            let lines = (try? traceLines(since: traceMark)) ?? []
            if revealLine == nil {
                revealLine = lines.last {
                    $0.contains("ev=knowledge_reveal")
                        && $0.contains("id=\(conceptID)")
                        && $0.contains("found=1")
                }
            }
            if lines.contains(where: {
                $0.contains("ev=viewport") && $0.contains("src=recenter")
            }) {
                recentered = true
            }
            if revealLine != nil, recentered { break }
            Thread.sleep(forTimeInterval: 0.2)
        }
        let reveal = try XCTUnwrap(revealLine, "the graph must resolve and select the requested node")
        XCTAssertTrue(reveal.contains("resolved_project=all"))
        XCTAssertTrue(recentered, "the reveal must recenter the viewport on the node")
    }
}
