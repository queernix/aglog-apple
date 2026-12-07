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
///     token), and assert the graph becomes populated.
/// (b) TOOLBAR/INSPECTOR OVERLAP — with the inspector presented, NO toolbar
///     item's frame intersects the inspector panel's frame.
/// (c) SEARCH SWALLOWING — the search field's frame neither contains nor
///     intersects the recenter / toggle-inspector buttons, and its width is
///     bounded (it cannot grow to swallow neighbors).
/// (d) SEARCH POSITION — the search field is the trailing-most toolbar item
///     (its frame.maxX is the largest).
/// (e) PAN REPRO — synthesized slow vs fast drags of the same displacement:
///     the trace (this run's `-trace-path` temp file — ONE deterministic
///     path shared with the app-under-test) must show the applied pan
///     equal to the pointer displacement in BOTH cases (velocity-independent,
///     mouse-anchored, absolute).
/// (f) M2.10 TOOLBAR SHIFTS WITH THE INSPECTOR (the binding spec: "when you
///     open the inspector the toolbar items should slide to the left to
///     make room… the toolbar's width should reduce by the same amount as
///     the panel slides in") — toggling the inspector must MOVE the detail
///     toolbar items' frames by the panel width (~270), read from the
///     trace around the `inspector_toggle` event exactly the way (e) reads
///     pan events. A build where the panel merely overlays the toolbar
///     writes NO toolbar frame events on toggle — the convicted M2.9
///     signature — and fails here deterministically.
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
        try? FileManager.default.removeItem(atPath: tracePath) // the per-test trace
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

    /// Settings → base URL + token → back to the graph. The Keychain write
    /// may fail headless (-60008) by design; the in-memory token still
    /// reconfigures the client.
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

        app.typeKey("w", modifierFlags: [.command]) // close the Settings window
        app.activate() // focus the main window — no stray canvas click

        // THE WIREFIX'S NEW CONTRACT (2026-12-04): the token save now
        // REFETCHES the graph itself (AppModel.refetchGraph → the scene's
        // load() wiring), so the canvas populates with NO button — the
        // Retry below is the FALLBACK for a refetch that raced the window
        // close or failed. When it IS needed it takes a HELD PRESS: the
        // wire-proven dead end (the 45.7 s population failures) was exactly
        // here — launch-401 → the full-screen error state → the Retry
        // INSTANT click never fired on macOS 26 (75f1a45: synthesized
        // instant clicks do not fire SwiftUI buttons; only held presses
        // do) → no refetch → every downstream gate timed out.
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

        // PANEL-CHROME POP-OUT (2026-12-03 user directive): the pop-out
        // escalation is no longer a toolbar element at all — it lives in
        // the docked panel's own chrome (its header, top-trailing), so it
        // exists exactly while the inspector is presented and this
        // toolbar-vs-panel overlap gate is trivially safe with respect to
        // it (it is INSIDE the panel it belongs to). The toolbar's
        // inspector-section slot is gone in BOTH states; the remaining
        // listed items are the ones the gate still protects.
        let popout = app.buttons["inspector.toolbar.popout"]
        XCTAssertTrue(
            popout.waitForExistence(timeout: 10),
            "the pop-out control must exist while the inspector is presented (mounted in the panel's chrome)"
        )

        let toolbarItems = [
            ("toolbar.timeWindow", app.descendants(matching: .any)["toolbar.timeWindow"]),
            ("toolbar.dataset", app.descendants(matching: .any)["toolbar.dataset"]),
            ("toolbar.recenter", app.buttons["toolbar.recenter"]),
            ("toolbar.toggleInspector", toggle),
            ("toolbar.search", app.descendants(matching: .any)["toolbar.search"]),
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

        // Gate (d): the search field is the trailing-most toolbar item.
        for (id, element) in toolbarItems where id != "toolbar.search" {
            XCTAssertLessThanOrEqual(
                element.firstMatch.frame.maxX,
                searchFrame.maxX + 1,
                "\(id) extends past the search field — search must be the far-right item"
            )
        }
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
    /// in." Toggling the inspector must move the detail toolbar items by
    /// the panel width (~270) — asserted as frame-event DELTAS in the
    /// trace around each `inspector_toggle`, the same evidence file the
    /// pan gate (e) reads. The convicted overlay builds produced the
    /// opposite signature: the panel slides at constant width while NO
    /// toolbar frame event fires — which fails here as "no reflow".
    ///
    /// Search text is held in the field for the whole toggle sequence: an
    /// active search pins the field expanded at any width (the M2.10
    /// collapse rule), so the deltas measure the toolbar's slide, not the
    /// field's own collapse/expand width change.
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

        // PANEL-RESIDENT POP-OUT (2026-12-03 user directive: the pop-out is
        // an affordance OF the inspector — "it tears the inspector off into
        // its own window, so it belongs inside the inspector's sub-view, not
        // the main window's toolbar"). The toolbar's inspector-section item
        // is REMOVED ENTIRELY — no slot in EITHER state. This is NOT the
        // falsified d91cd95 conditional flip (state-dependent insertion —
        // the un-animated-pop culprit): the removal is UNCONDITIONAL, so no
        // state-dependent structural transition exists at all.
        //
        // The pop-out control now lives in the docked panel's OWN chrome
        // (its header, top-trailing) and exists exactly while the panel
        // does: popout frame events ⟺ panel presented is the new, honest
        // trace contract (the frame probe rides the button itself, not a
        // permanently-mounted toolbar slot).
        //
        // The content-swap's "Show Inspector" reopen affordance is RETIRED
        // with the slot: `inspector.toolbar.reopen` must never appear in
        // the AX tree in ANY state — the persistent trailing Toggle
        // Inspector button (same glyph it always wore) is the one-action
        // way back, per the mouse-first rule.
        let popout = app.buttons["inspector.toolbar.popout"]
        let reopen = app.buttons["inspector.toolbar.reopen"]
        XCTAssertTrue(
            popout.waitForExistence(timeout: 10),
            "the pop-out control must exist while the inspector is presented (mounted in the panel's own chrome)"
        )
        XCTAssertFalse(
            reopen.exists,
            "no reopen affordance may exist while the inspector is presented — the control is retired"
        )

        let search = app.descendants(matching: .any)["toolbar.search"]
        XCTAssertTrue(search.waitForExistence(timeout: 5), "the search affordance must exist at every width")
        // Held presses BOTH times (75f1a45): the collapsed form of this id
        // is a magnifier BUTTON — an instant click does not fire it, so
        // the field never expanded, the pinning text never landed, and the
        // field degraded to the icon on the inspector-open region (the
        // 2026-12-04 VM finding this test's state-aware branch below now
        // reads honestly). A held press on the EXPANDED form (a TextField)
        // is harmless — fields take focus either way.
        search.firstMatch.press(forDuration: 0.3) // expands + focuses if collapsed
        Thread.sleep(forTimeInterval: 0.3)
        let searchField = app.descendants(matching: .any)["toolbar.search"]
        searchField.firstMatch.press(forDuration: 0.3) // focus for the pinning text
        app.windows.firstMatch.typeText("x")
        Thread.sleep(forTimeInterval: 0.5) // let frames settle

        // Δx CALIBRATION (the 2026-12-04 VM failure: Δx=1053.0, expected
        // ≈270): the expected slide is the MEASURED panel width (live AX
        // frames — the panel slides at constant width, so this reads the
        // true 270-class number whatever the platform laid out), never a
        // hardcoded constant; and the SEARCH gets the state-aware branch
        // in `assertToolbarSlide` because at the 1280-wide VM window the
        // inspector-open region drops below the search's feasible width
        // and the field DEGRADES to its magnifier icon (M2.10's documented
        // rule) — its frame change is then presentation-dominated, not a
        // slide.
        let panelWidth = inspector.firstMatch.frame.width
        XCTAssertTrue(panelWidth > 0, "the presented panel must have a measurable frame")

        // CLOSE: the detail region grows by the panel width — the trailing
        // items slide RIGHT by ~270. 2026-12-02 animation-coherence fix:
        // the whole toggle is now ONE animated transaction, so frame
        // events STREAM while the smooth spring runs — assert the END
        // state by waiting for the trace to SETTLE (no new lines for
        // 0.5s), not a fixed sleep that can cut a mid-animation frame as
        // the "final" position.
        //
        // 2026-12-03 STAKES NOTE (the section-claim retirement): with the
        // inspector's toolbar-section item REMOVED (the pop-out moved into
        // the panel), these slide assertions are ALSO the arbiter of the
        // M2.9 conviction — WWDC23-10161 says an inspector declaring no
        // toolbar content claims no toolbar SECTION, and the M2.9-era
        // trace showed the toolbar then spanning to the window edge with
        // the full-height panel covering its trailing items (the 5th
        // report). If macOS 26.7 still lays the un-claimed construction
        // out that way, THESE gates go red (no slide / covered items) and
        // the documented fallback is ToolbarContent.hidden(_:) — the
        // gates are deliberately left intact to catch exactly that.
        let beforeClose = currentTraceSequence()
        toggle.press(forDuration: 0.3) // held press — SwiftUI toolbar button (75f1a45)
        XCTAssertTrue(inspector.waitForNonExistence(timeout: 10), "inspector panel must hide")
        // CLOSED-state contract (2026-12-03 user directive — FLIPPED from
        // the content-swap era's "must expose the reopen affordance"):
        // the closed state exposes NO inspector-slot control at all. The
        // pop-out is panel chrome — with the panel gone, the button is
        // gone with it (popout frame events ⟺ panel presented). The
        // reopen affordance was retired along with the toolbar slot, so
        // `inspector.toolbar.reopen` must not exist here either.
        XCTAssertTrue(
            popout.waitForNonExistence(timeout: 5),
            "the closed state must expose no pop-out control — it is panel chrome and exists only while presented"
        )
        XCTAssertTrue(
            reopen.waitForNonExistence(timeout: 5),
            "the retired reopen affordance must not exist while the inspector is closed"
        )
        try waitForTraceSettle()
        try assertToolbarSlide(since: beforeClose, direction: .right, panelWidth: panelWidth)

        // REOPEN: the panel returns — the items slide LEFT by ~270, and
        // the pop-out control remounts WITH the panel (one structural
        // fact: the control's existence is panel-scoped). No reopen
        // affordance ever appears.
        let beforeOpen = currentTraceSequence()
        toggle.press(forDuration: 0.3) // held press — SwiftUI toolbar button (75f1a45)
        XCTAssertTrue(inspector.waitForExistence(timeout: 10), "inspector panel must present again")
        XCTAssertTrue(
            popout.waitForExistence(timeout: 10),
            "the pop-out control must exist again with the reopened inspector (panel chrome)"
        )
        XCTAssertFalse(
            reopen.exists,
            "no reopen affordance exists in any state — the control is retired with the toolbar slot"
        )
        try waitForTraceSettle()
        try assertToolbarSlide(since: beforeOpen, direction: .left, panelWidth: panelWidth)

        // The content regression stays pinned: the canvas narrows with the
        // panel on open (it already did in the user's trace — keep it so).
        let canvasEvents = try traceLines(since: beforeOpen)
            .filter { $0.contains("ev=frame") && $0.contains("id=graph.canvas") }
        if canvasEvents.count >= 2,
           let firstX = frameX(in: canvasEvents[0]),
           let lastX = frameX(in: canvasEvents[canvasEvents.count - 1]) {
            let delta = abs(lastX - firstX)
            XCTAssertLessThanOrEqual(
                abs(delta - panelWidth), 20,
                "canvas must narrow by the measured panel width on open (Δ=\(delta), panel=\(panelWidth))"
            )
        } else {
            XCTFail("canvas frame events missing on inspector open — the content no longer reflows")
        }
    }

    private enum ToolbarSlideDirection { case left, right }

    /// The core gate (f) assertion: the FIXED-WIDTH trailing items
    /// (recenter, toggle-inspector) must MOVE with the panel — a missing
    /// frame event for an item means the toolbar never reflowed around
    /// the panel (the convicted overlay signature). The SEARCH is
    /// asserted separately, STATE-AWARE (see
    /// `assertSearchSlidesOrDegrades`): its two presentations (field vs
    /// collapsed magnifier) share the `toolbar.search` id, and a toggle
    /// that flips the presentation produces a frame change dominated by
    /// the collapse/expand, not by the slide.
    ///
    /// 2026-12-07 VM FINDING — the fixed items are NOT immune to the
    /// search's presentation flip (the assumption that only the search
    /// needed state-awareness is retired, convicted by exact
    /// arithmetic): the SAME toggle transaction that shrinks the toolbar
    /// section by the panel width also narrows the canvas, and the
    /// canvas-width-driven `updateSearchPresentation()` (M2.10) flips
    /// the search field to its magnifier button (or expands it back) —
    /// and the fixed items sit LEFT of the trailing-most search, so they
    /// shift by that freed/reclaimed width too. The VM run failed as
    /// "toolbar.recenter must slide right by the measured panel width on
    /// toggle (Δx=89.0, expected ≈270.0, panel=270.0)": expected 270 −
    /// search width change 181 = observed Δx 89. The fixed items'
    /// expectation is therefore state-aware like the search's own
    /// branch — corrected by the search's MEASURED width change in the
    /// same trace window, with an honest fallback note (never a silent
    /// pass) when the search's frame events are unreadable.
    private func assertToolbarSlide(
        since sequence: Int,
        direction: ToolbarSlideDirection,
        panelWidth: CGFloat
    ) throws {
        let lines = try traceLines(since: sequence)
        let toggleEvents = lines.filter { $0.contains("ev=inspector_toggle") }
        XCTAssertTrue(
            toggleEvents.contains { field("presented", in: $0) == (direction == .left ? "1" : "0") },
            "the inspector_toggle event for this phase must land in the trace"
        )

        // The search's width change over THIS trace window — the same
        // parsing `assertSearchSlidesOrDegrades` uses (frameRect on the
        // first and last `toolbar.search` frame events). Δw =
        // firstWidth − lastWidth: POSITIVE when the presentation
        // collapsed (field → magnifier, the inspector-open narrowing),
        // NEGATIVE when it re-expanded (magnifier → field, the close),
        // ≈ 0 when the presentation held.
        let searchEvents = lines.filter { $0.contains("ev=frame") && $0.contains("id=toolbar.search ") }
        var searchWidthChange: CGFloat?
        if searchEvents.count >= 2,
           let firstRect = frameRect(in: searchEvents[0]),
           let lastRect = frameRect(in: searchEvents[searchEvents.count - 1]) {
            searchWidthChange = firstRect.width - lastRect.width
        }
        let searchWidthText: String
        if let searchWidthChange {
            searchWidthText = "\(searchWidthChange)"
        } else {
            searchWidthText = "unreadable (\(searchEvents.count) events) — fell back to the uncorrected ±panel expectation"
        }

        // SIGN DERIVATION (explicit, because an off-by-sign here makes
        // the gate pass on the wrong geometry). The fixed items sit LEFT
        // of the trailing-most search, so their net slide over the one
        // toggle transaction has TWO components:
        //   1. The section claim: the toolbar section over the detail
        //      content shrinks by panelWidth when the inspector opens
        //      (grows by it on close), and its content slides with it —
        //      base slide −panelWidth on open, +panelWidth on close.
        //   2. The search's own width change: the fixed items' x tracks
        //      (section trailing edge − search width), and the search's
        //      raw width change is lastWidth − firstWidth = −Δw, so the
        //      items shift +Δw relative to the pure slide. On open the
        //      collapse (Δw > 0) frees Δw of width and the items sit
        //      RIGHT of the pure-slide position by that freed width; on
        //      close the re-expand (Δw < 0) reclaims |Δw| and pushes
        //      them back LEFT by it.
        // Net expected = (direction-signed panel) + Δw:
        //   open:  −270 + 181 = −89 → slides LEFT by panelWidth − Δw
        //   close: +270 − 181 = +89 → slides RIGHT by panelWidth + Δw
        // (the VM's exact numbers: 270 − 181 = 89). With the
        // presentation HELD (Δw ≈ 0) this degenerates to the original
        // pure ±panelWidth slide, so the correction adds no slack.
        for id in ["toolbar.recenter", "toolbar.toggleInspector"] {
            let frameEvents = lines.filter { $0.contains("ev=frame") && $0.contains("id=\(id) ") }
            guard frameEvents.count >= 2,
                  let firstX = frameX(in: frameEvents[0]),
                  let lastX = frameX(in: frameEvents[frameEvents.count - 1]) else {
                XCTFail(
                    "\(id): no frame reflow on inspector toggle — the toolbar did not move with the panel "
                        + "(the convicted overlay signature; expected \(frameEvents.count) events ≥ 2)"
                )
                continue
            }
            let delta = lastX - firstX
            let panelSlide: CGFloat = direction == .left ? -panelWidth : panelWidth
            let expected = panelSlide + (searchWidthChange ?? 0)
            XCTAssertLessThanOrEqual(
                abs(delta - expected), 20,
                "\(id) must slide \(direction == .left ? "left" : "right") with the panel on toggle, "
                    + "net of the search's presentation width change "
                    + "(Δx=\(delta), expected ≈\(expected), panel=\(panelWidth), searchΔw=\(searchWidthText))"
            )
        }
        try assertSearchSlidesOrDegrades(since: sequence, direction: direction, panelWidth: panelWidth)
    }

    /// The search item's toggle displacement, STATE-AWARE (the 2026-12-04
    /// VM failure: "toolbar.search must slide right by the panel width on
    /// toggle (Δx=1053.0, expected ≈270.0)"). The search affordance has TWO
    /// presentations — the 170pt field, or the magnifier icon below the
    /// feasible toolbar width (M2.10's documented degradation) — and BOTH
    /// carry the `toolbar.search` id, so a toggle that flips the
    /// presentation produces a frame change dominated by the
    /// collapse/expand, not by the slide. The gate reads WHICH state
    /// happened from the frame events' WIDTHS and asserts the honest
    /// invariant per state:
    ///   • presentation HELD (widths equal within 40pt) → the pure slide,
    ///     by the MEASURED panel width (never a hardcoded 270);
    ///   • presentation FLIPPED → the documented degradation, gated on
    ///     what the gate exists FOR: the width adapted WITH the region
    ///     (collapsed when it narrowed, reclaimed when it grew), the
    ///     settled affordance still exists in SOME presentation, and the
    ///     no-overlap purpose holds against the presented panel (the
    ///     settled search frame must not intersect it). The raw Δx/Δw
    ///     ride every message so a VM paste localizes itself.
    private func assertSearchSlidesOrDegrades(
        since sequence: Int,
        direction: ToolbarSlideDirection,
        panelWidth: CGFloat
    ) throws {
        let lines = try traceLines(since: sequence)
        let frameEvents = lines.filter { $0.contains("ev=frame") && $0.contains("id=toolbar.search ") }
        guard frameEvents.count >= 2,
              let firstRect = frameRect(in: frameEvents[0]),
              let lastRect = frameRect(in: frameEvents[frameEvents.count - 1]) else {
            XCTFail(
                "toolbar.search: no frame reflow on inspector toggle — the toolbar did not move with the panel "
                    + "(the convicted overlay signature; expected \(frameEvents.count) events ≥ 2)"
            )
            return
        }
        let deltaX = lastRect.minX - firstRect.minX
        let deltaW = lastRect.width - firstRect.width
        let expectedSlide: CGFloat = direction == .left ? -panelWidth : panelWidth
        if abs(deltaW) <= 40 {
            // Presentation HELD (field stayed field / icon stayed icon):
            // the pure slide, by the measured panel width.
            XCTAssertLessThanOrEqual(
                abs(deltaX - expectedSlide), 20,
                "toolbar.search must slide \(direction == .left ? "left" : "right") by the measured panel width on toggle "
                    + "(Δx=\(deltaX), expected ≈\(expectedSlide), panel=\(panelWidth))"
            )
            return
        }
        // Presentation FLIPPED — the collapse/expand dominates Δx. The
        // width must adapt WITH the region change (the M2.10 rule): the
        // narrowed inspector-open region collapses the field; the widened
        // closed region lets it reclaim.
        if direction == .left {
            XCTAssertLessThan(
                deltaW, 0,
                "on inspector open the degraded search must COLLAPSE (give width back to the narrowed region) "
                    + "(Δw=\(deltaW), Δx=\(deltaX), first=\(firstRect), last=\(lastRect))"
            )
        } else {
            XCTAssertGreaterThan(
                deltaW, 0,
                "on inspector close the degraded search may RECLAIM width (the region grew) "
                    + "(Δw=\(deltaW), Δx=\(deltaX), first=\(firstRect), last=\(lastRect))"
            )
        }
        // The settled affordance must still exist (either form carries the
        // id — the M2.10 never-silently-vanishes rule)…
        let search = app.descendants(matching: .any)["toolbar.search"].firstMatch
        XCTAssertTrue(
            search.waitForExistence(timeout: 5),
            "the search affordance must exist in SOME presentation after the toggle (field or collapsed magnifier)"
        )
        // …and the gate's PURPOSE holds: whatever form it took, the settled
        // search must not overlap the presented inspector panel.
        if direction == .left { // this phase's end state has the panel presented
            let panel = app.descendants(matching: .any)["inspector.panel"].firstMatch
            XCTAssertTrue(panel.exists, "the inspector panel must be presented for the no-overlap purpose check")
            XCTAssertFalse(
                search.frame.intersects(panel.frame),
                "the settled search must not overlap the inspector panel "
                    + "(search=\(search.frame), panel=\(panel.frame), Δw=\(deltaW), Δx=\(deltaX))"
            )
        }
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

    private func traceLines(since sequence: Int) throws -> [String] {
        let text = try String(contentsOf: traceURL, encoding: .utf8)
        return text.split(separator: "\n").compactMap { line -> String? in
            guard let range = line.range(of: "seq=") else { return nil }
            let digits = line[range.upperBound...].prefix { $0.isNumber }
            guard let seq = Int(digits), seq > sequence else { return nil }
            return String(line)
        }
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
}
