import Foundation
import CoreGraphics

/// M2.8 EVIDENCE PASS: the always-on (debug-build) gesture/layout trace.
///
/// Three rounds of theory-driven fixes held against the live user's pan and
/// toolbar reports while every unit/seam test stayed green — the tests drove
/// seams the children built, not the wiring the app actually runs. This trace
/// is the replacement evidence loop: every gesture event, every classification
/// decision (with its hit-test inputs), every viewport mutation (with the
/// source that caused it), and the real geometry of every toolbar item and
/// the inspector panel land in `~/Library/Logs/aglog-trace.log` — one
/// structured, parseable line per event, cheap enough to leave always-on in
/// debug bundles. One live-user reproduction must convict or acquit without
/// ambiguity.
///
/// Line format (stable, whitespace-separated `key=value` fields):
/// `aglog seq=<n> t=<unix-millis> launch=<id> ev=<event> [src=<source>] key=value …`
///
/// Every line carries `launch=<id>` — one id per PROCESS LAUNCH
/// (`AglogTrace.launchID`): the log is shared and append-only across
/// processes by design (the GUI app and the test host both write it), so a
/// reader that scopes to its OWN launch id can never be polluted by a
/// sibling process's lines landing inside its marker window (the
/// 2026-12-03 round-two conviction: the GUI app-under-test's launch
/// auto-fit — a legitimate `ev=viewport src=fit` — tripped the unit suite's
/// cross-process-unaware "no silent fit" window).
///
/// A launch id is only process-wide, though: Swift Testing runs suites in
/// parallel inside one test process, so trace-reading unit tests must ALSO
/// install a per-test task-local sink (`withTestLogPath`) to keep sibling
/// tests' events out of their marker windows.
///
/// Events:
/// - `launch`            — bundle identity proof (which binary produced the log)
/// - `connect_pressed`   — the discrete Connect action (the settings.connect
///                         button or Return in the token field), with
///                         token=set|empty: the ONE deliberate network
///                         event after a credential edit — keystroke saves
///                         persist + rebuild only (2026-12-07 report)
/// - `drag_classify`     — the one-per-drag pan-vs-node decision, with the
///                         hit-test inputs: pointer, zoom, nearest node's
///                         distance vs drawn radius vs hit radius, node count
/// - `drag_pan`          — one pan-classified DragGesture event: pointer,
///                         cumulative translation, the viewport before/after
/// - `drag_node`         — one node-drag event: id, pointer, target
/// - `drag_end`          — gesture end (how the drag was classified overall)
/// - `wheel`             — scroll-wheel event: delta, pointer, ⌘ held
/// - `pinch`             — magnify gesture event
/// - `viewport`          — EVERY viewport mutation with its source tag
///                         (drag-pan, drag-node, wheel-zoom, wheel-pan, pinch,
///                         control, menu, fit, recenter, …) — the sibling-path
///                         detector: an unexpected mutator between drag events
///                         shows up with its own src
/// - `fit_floor`         — a ⌘0 whose REQUIRED fit scale fell below the
///                         viewport's minimum (`req=` vs `floor=`): the fit
///                         delivered the best-effort viewport (floor scale,
///                         content centered — carried in the line) instead of
///                         showing the whole graph, and the line says so —
///                         the non-silent fit floor ("⌘0 does nothing" is
///                         on the record, never a silent clamp)
/// - `grouping_epoch`     — one per grouping-mode / k / distribution change
///                        (M2.6; M2.11 adds the distribution fields): mode,
///                         effective k, `dist=` the applied distribution
///                         method (`na` ungrouped), `pick=` the Auto
///                         heuristic's per-payload winner (Auto only —
///                         auditable), `src=` the source path (`grouping` =
///                         the automatic on-change fill, `control-refit` =
///                         the explicit ⇧⌘F Refit Distribution command), the
///                         fill transform applied to the new layout, and the
///                         viewport UNCHANGED — grouping fills the visible
///                         rect at the current zoom (user-directed
///                         2026-12-02); no `viewport src=fit` line ever rides
///                         a grouping epoch
/// - `frame`            — a tagged region's global frame, deduplicated per
///                        id (only CHANGES land): `toolbar.*` items,
///                        `graph.canvas`, `content.detail`, `inspector.panel`,
///                        and the M2.6 quick-look pair `quicklook.anchor`
///                        (the popover's 2×2 at the node — the node's
///                        on-screen rect) + `quicklook.popover` (the popover
///                        content's global rect) — the adjacency grep: the
///                        popover spawns AT the node, never from the top of
///                        the window
/// - `quicklook_anchor` — one per quick-look presentation/re-target: node
///                        id, layout position, canvas-local anchor point, and
///                        the viewport connecting them — the node's screen
///                        position is derivable from this + the frames
/// - `inspector_toggle`  — the toggle moment, with window/content geometry
/// - `destination_change` — one per sidebar destination switch: the old/new
///                        destination (`old=graph new=timeline`; the
///                        localization instrument for the dead-rows report:
///                        a row click with no line = the click never
///                        reached the selection binding)
/// - `revision_change`   — one per poll-detected head-revision change
///                        (M2.12): `from=`/`to=` commit ids — the live
///                        update's trigger, auditable next to the
///                        `grouping_epoch src=live-refresh` fill it causes
/// - `history_pin`       — entering/switching pinned mode (M2.12): the
///                        pinned commit (`ref=`, `short=`, `ts=`); the
///                        views' re-reads follow as `src=history` fills
/// - `history_unpin`     — Return to Latest (M2.12): the abandoned commit
///                        (`ref=`, `short=`)
///
/// The debug-only variant writes; the release variant compiles to no-ops so
/// call sites need no `#if DEBUG` guards of their own.
enum AglogTrace {
    /// The per-LAUNCH id stamped on every line (`launch=<id>`) — readers
    /// scope a shared append-only log to exactly their own process's writes
    /// with it (see the format note above).
    static let launchID = String(UUID().uuidString.prefix(12))

    /// The trace destination.
    ///
    /// Default: the user-visible log (`~/Library/Logs/aglog-trace.log`).
    /// OVERRIDABLE per launch with `-trace-path <file>` (the standard XCUI
    /// launch-argument pattern): a UI test creates a temp file, passes it via
    /// `XCUIApplication.launchArguments`, and the app-under-test and the
    /// test then read/write ONE deterministic path — closing the round-two
    /// mismatch where the test host (the `.xctrunner` runner) resolved its
    /// own sandboxed container default
    /// (`~/Library/Containers/…aglog.uitests.xctrunner/Data/Library/Logs/…`)
    /// while the unsandboxed app-under-test wrote the user-level default,
    /// so the tests read a file the app never wrote to.
    static let logPath: String = {
        let arguments = ProcessInfo.processInfo.arguments
        if let index = arguments.firstIndex(of: "-trace-path"),
           index + 1 < arguments.count,
           !arguments[index + 1].hasPrefix("-") {
            return arguments[index + 1]
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/aglog-trace.log")
            .path
    }()

    #if DEBUG
    /// Per-test trace destination. Swift Testing runs suites in parallel in
    /// ONE process, so `launchID` alone cannot isolate a test's marker window
    /// from sibling tests. A task-local path gives each trace-reading test its
    /// own sink WITHOUT serializing the suite; structured child tasks inherit
    /// it, and concurrent test tasks keep distinct values.
    @TaskLocal private static var testLogPath: String?

    /// The destination for the CURRENT task: its test sink, or the normal
    /// launch-argument/default path.
    static var currentLogPath: String { testLogPath ?? logPath }

    /// Run `operation` with every trace write routed to `path`. Test-only:
    /// release builds compile the trace writer to no-ops.
    static func withTestLogPath<T>(_ path: String, operation: () throws -> T) rethrows -> T {
        defer { store.close(path: path) }
        return try $testLogPath.withValue(path, operation: operation)
    }

    /// Async form for Swift Testing tests (and their structured children).
    /// `nonsending` keeps the closure in the caller's isolation domain (the
    /// tests are MainActor-isolated) instead of sending a non-Sendable
    /// closure to the concurrent executor.
    nonisolated(nonsending) static func withTestLogPath<T>(_ path: String, operation: () async throws -> T) async rethrows -> T {
        defer { store.close(path: path) }
        return try await $testLogPath.withValue(path) {
            try await operation()
        }
    }
    #else
    static var currentLogPath: String { logPath }
    #endif

    #if DEBUG
    /// All trace state behind one lock (Swift 6: no nonisolated mutable
    /// globals). One serialized write per event line — cheap by design.
    private static let store: TraceStore = TraceStore()
    private final class TraceStore: @unchecked Sendable {
        private let lock = NSLock()
        private var handles: [String: FileHandle] = [:]
        private var sequence = 0
        private var lastFrames: [String: [String: CGRect]] = [:]

        private func openHandle(for path: String) -> FileHandle? {
            if let handle = handles[path] { return handle }
            // The parent directory may not exist yet (a UI test's temp path
            // is normal, but the Logs dir can be missing on a fresh home).
            let directory = (path as NSString).deletingLastPathComponent
            try? FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
            // EMPIRICAL (macOS 26 Foundation): `createFile(atPath:contents:)`
            // on an EXISTING file returns true and TRUNCATES it to empty —
            // so it may only ever run when the file is absent, or every new
            // process would erase the user's accumulated trace.
            if !FileManager.default.fileExists(atPath: path) {
                guard FileManager.default.createFile(atPath: path, contents: nil) else { return nil }
            }
            guard let new = FileHandle(forWritingAtPath: path) else { return nil }
            _ = try? new.seekToEnd()
            handles[path] = new
            return new
        }

        func write(_ line: String, to path: String) {
            lock.lock()
            defer { lock.unlock() }
            if let handle = openHandle(for: path) {
                try? handle.write(contentsOf: Data(line.utf8))
            }
        }

        /// Close a test sink when its task-local scope ends (the default log
        /// stays open for the process lifetime, exactly as before).
        func close(path: String) {
            lock.lock()
            defer { lock.unlock() }
            try? handles[path]?.close()
            handles[path] = nil
        }

        /// One structured event line (sequence + timestamp assigned here).
        func append(event name: String, _ fields: [String]) {
            let path = AglogTrace.currentLogPath
            lock.lock()
            sequence += 1
            let seq = sequence
            lock.unlock()
            let line = "aglog seq=\(seq) t=\(Int(Date().timeIntervalSince1970 * 1000)) launch=\(AglogTrace.launchID) ev=\(name)"
                + (fields.isEmpty ? "" : " " + fields.joined(separator: " "))
                + "\n"
            write(line, to: path)
        }

        /// A geometry snapshot, deduplicated per id within each sink (only
        /// CHANGES land).
        func appendFrame(id: String, frame: CGRect) {
            let path = AglogTrace.currentLogPath
            lock.lock()
            if lastFrames[path]?[id] == frame {
                lock.unlock()
                return
            }
            if lastFrames[path] == nil { lastFrames[path] = [:] }
            lastFrames[path]?[id] = frame
            sequence += 1
            let seq = sequence
            lock.unlock()
            write("aglog seq=\(seq) t=\(Int(Date().timeIntervalSince1970 * 1000)) launch=\(AglogTrace.launchID) ev=frame id=\(id) rect=\(Self.rect(frame))\n", to: path)
        }

        private static func rect(_ r: CGRect) -> String {
            "(x=\(String(format: "%.1f", r.minX)),y=\(String(format: "%.1f", r.minY)),w=\(String(format: "%.1f", r.width)),h=\(String(format: "%.1f", r.height)))"
        }
    }

    /// One structured event line. `fields` are pre-formatted `key=value`
    /// strings (use the `pt`/`sz`/`rect`/`num` helpers).
    static func event(_ name: String, _ fields: String...) {
        store.append(event: name, fields)
    }

    /// Array-fields variant (call sites that build their field list
    /// dynamically — e.g. the distribution-tagged `grouping_epoch` line).
    static func event(_ name: String, fields: [String]) {
        store.append(event: name, fields)
    }

    /// A geometry snapshot, deduplicated per id (only CHANGES land in the
    /// log) — toolbar items and the inspector panel report through this.
    static func frame(_ id: String, _ frame: CGRect) {
        store.appendFrame(id: id, frame: frame)
    }

    // MARK: - Formatters (short, deterministic, one token per value)

    static func pt(_ p: CGPoint) -> String { "(x=\(num(p.x)),y=\(num(p.y)))" }
    static func sz(_ s: CGSize) -> String { "(w=\(num(s.width)),h=\(num(s.height)))" }
    static func rect(_ r: CGRect) -> String { "(x=\(num(r.minX)),y=\(num(r.minY)),w=\(num(r.width)),h=\(num(r.height)))" }
    static func vp(_ v: GraphViewport) -> String { "(scale=\(num(v.scale)),pan=\(sz(v.pan)))" }
    static func num(_ v: CGFloat) -> String {
        v.isFinite ? String(format: "%.1f", Double(v)) : String(describing: v)
    }
    /// 4-decimal variant for scale-level values (the fit floor's `req=`
    /// field: `num` would print a 0.046 required scale as "0.0").
    static func num4(_ v: CGFloat) -> String {
        v.isFinite ? String(format: "%.4f", Double(v)) : String(describing: v)
    }
    #else
    static func event(_ name: String, _ fields: String...) {}
    static func event(_ name: String, fields: [String]) {}
    static func frame(_ id: String, _ rect: CGRect) {}
    static func pt(_ p: CGPoint) -> String { "" }
    static func sz(_ s: CGSize) -> String { "" }
    static func rect(_ r: CGRect) -> String { "" }
    static func vp(_ v: GraphViewport) -> String { "" }
    static func num(_ v: CGFloat) -> String { "" }
    static func num4(_ v: CGFloat) -> String { "" }
    #endif
}
