import Testing
import Foundation
import Darwin
@testable import Aglog

/// LIVE connection tests (spec §6.3 M1 acceptance: "status indicator flips when
/// `aglog serve` starts/stops" + real endpoint hits).
///
/// Spins up a REAL server: locates the `aglog` binary (FR-18 probe), provisions a
/// THROWAWAY TerminusDB database (`aglog_test_apple_m1` — never `agentlog`, which is
/// production), writes a small session/activity/knowledge corpus, starts
/// `aglog serve --token …` as a child process on a test port, exercises every
/// endpoint through the typed `ApiClient`, asserts the 401/404/400 error envelopes,
/// then tears down (stop serve, force-delete the throwaway DB, remove the temp dir).
///
/// CI-safety (mirrors the core repo's `t.Skip` discipline): when the `aglog` binary,
/// TerminusDB, or the test port are unavailable, these tests SKIP (print a reason and
/// pass vacuously) rather than fail.
///
/// The TerminusDB address is resolved ONCE per run (launch argument
/// `-aglog-live-test-terminus-url` / environment variable
/// `AGLOG_LIVE_TEST_TERMINUS_URL`, default `http://127.0.0.1:6363` — the CI-VM
/// reverse-tunnel view). HOST-side runs MUST override it: on the host the default
/// address IS the live dogfood TerminusDB. See docs/testing.md for the tunnel
/// contract and the host-side throwaway-stack recipe.
@MainActor
@Suite("Live server connection", .serialized)
struct LiveConnectionTests {
    static let servePort = 18787
    static let database = "aglog_test_apple_m1"

    /// The TerminusDB endpoint every live test (and every spawned `aglog` child
    /// process) targets — health probe, throwaway-DB provisioning, and the
    /// force-delete teardown. Resolved once per run; every fixture derives its
    /// URLs and the children's `AGLOG_URL` from it, so the whole suite hits ONE
    /// stack. The run logs it as `[live] TerminusDB endpoint: … (from …)`.
    private static let terminusEndpoint = LiveTerminusEndpoint.resolve()

    /// Where the live tests' TerminusDB address comes from, in priority order:
    ///
    ///   1. launch argument  `-aglog-live-test-terminus-url <host:port | http://host:port>`
    ///   2. environment      `AGLOG_LIVE_TEST_TERMINUS_URL=<host:port | http://host:port>`
    ///   3. default          `http://127.0.0.1:6363`
    ///
    /// The DEFAULT encodes the CI-VM tunnel contract (docs/testing.md): inside the
    /// Tart VM, a host-side reverse SSH tunnel (`ssh -f -N -R
    /// 6363:127.0.0.1:6364 <vm-user>@<vm-ip>`) maps the VM's 127.0.0.1:6363 to the
    /// HOST's isolated test TerminusDB, so in-VM runs land on the test stack and
    /// never on dogfood — the in-VM harness sets no override, so the default must
    /// stay byte-for-byte `http://127.0.0.1:6363`.
    ///
    /// On the HOST, 127.0.0.1:6363 IS the live dogfood TerminusDB: host-side runs
    /// MUST pass an explicit override pointing at a throwaway instance. A
    /// MALFORMED override fails the suite loudly — it never silently falls back
    /// to the default, because on the host that fallback is dogfood.
    private struct LiveTerminusEndpoint {
        let url: URL
        let source: String

        static let defaultValue = "http://127.0.0.1:6363"
        static let launchArgument = "-aglog-live-test-terminus-url"
        static let environmentKey = "AGLOG_LIVE_TEST_TERMINUS_URL"

        static func resolve() -> LiveTerminusEndpoint {
            let arguments = ProcessInfo.processInfo.arguments
            if let index = arguments.firstIndex(of: launchArgument) {
                let raw = arguments.indices.contains(index + 1) ? arguments[index + 1] : ""
                return LiveTerminusEndpoint(
                    url: validated(raw),
                    source: "launch argument \(launchArgument)"
                )
            }
            if ProcessInfo.processInfo.environment.keys.contains(environmentKey) {
                // Present-but-empty/whitespace is malformed, not absent: it goes
                // through validated() and fails the same loud way as any other
                // bad value. Only an UNSET variable falls through to the default
                // (the in-VM path) — on the host the default is the live dogfood
                // server, so a shell accident (AGLOG_LIVE_TEST_TERMINUS_URL=
                // swift test …) must never resolve silently.
                let raw = ProcessInfo.processInfo.environment[environmentKey]?
                    .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                return LiveTerminusEndpoint(
                    url: validated(raw),
                    source: "environment \(environmentKey)"
                )
            }
            return LiveTerminusEndpoint(
                url: validated(defaultValue),
                source: "default — the CI-VM reverse tunnel (VM 127.0.0.1:6363 → host :6364)"
            )
        }

        /// Accepts `host:port` or a full `http://host:port` base URL (no path),
        /// normalized to a canonical scheme://host:port URL. A malformed override
        /// is a hard failure — see the type documentation above.
        private static func validated(_ raw: String) -> URL {
            let candidate = raw.hasPrefix("http://") ? raw : "http://\(raw)"
            guard let parsed = URL(string: candidate),
                  parsed.scheme == "http",
                  let host = parsed.host(), parsed.port != nil,
                  parsed.path().isEmpty || parsed.path() == "/",
                  parsed.query == nil, parsed.fragment == nil,
                  parsed.user == nil, parsed.password == nil
            else {
                fatalError("""
                    [live] Malformed TerminusDB address override '\(raw)' — expected \
                    host:port or http://host:port (via \(launchArgument) or \
                    \(environmentKey); see docs/testing.md). Refusing to fall back to \
                    the default \(defaultValue): on the host that is the live dogfood \
                    TerminusDB.
                    """)
            }
            // Rebuild canonically via URLComponents — with IPv6 hosts BRACKETED
            // on assignment (Foundation requires it) — so no force-unwrap can
            // trap before the informative failure above.
            var components = URLComponents()
            components.scheme = "http"
            components.host = host.contains(":") ? "[\(host)]" : host
            components.port = parsed.port
            guard let url = components.url else {
                fatalError("""
                    [live] TerminusDB address override '\(raw)' did not survive \
                    canonicalization — refusing to fall back to the default \
                    \(defaultValue): on the host that is the live dogfood \
                    TerminusDB.
                    """)
            }
            return url
        }
    }

    // MARK: - Fixture

    struct Provisioned: Sendable {
        let activityID: String
        let knowledgeID: String
    }

    enum FixtureError: Error, CustomStringConvertible {
        case cli(String)
        case serveStart

        var description: String {
            switch self {
            case .cli(let message): "aglog CLI failed: \(message)"
            case .serveStart: "aglog serve did not come up in time"
            }
        }
    }

    @MainActor
    final class LiveServerFixture {
        let binaryURL: URL
        let servePort: Int
        let terminusBaseURL: URL
        let serverToken: String
        let database: String
        let workDirectory: URL
        private(set) var serveProcess: Process?

        init(binaryURL: URL, servePort: Int, terminusBaseURL: URL, database: String) throws {
            self.binaryURL = binaryURL
            self.servePort = servePort
            self.terminusBaseURL = terminusBaseURL
            self.serverToken = UUID().uuidString
            self.database = database
            self.workDirectory = FileManager.default.temporaryDirectory
                .appending(path: "aglog-live-\(UUID().uuidString)", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(
                at: workDirectory, withIntermediateDirectories: true
            )
        }

        var serveURL: URL { URL(string: "http://127.0.0.1:\(servePort)")! }

        /// Point every child process at the throwaway DB — NEVER the production DB.
        /// `AGLOG_URL` follows the resolved TerminusDB endpoint (see
        /// `LiveTerminusEndpoint` / docs/testing.md), so the CLI provisioning, the
        /// serve daemon, and the teardown all hit the same isolated stack.
        var childEnvironment: [String: String] {
            var env = ProcessInfo.processInfo.environment
            env["AGLOG_URL"] = terminusBaseURL.absoluteString
            env["AGLOG_USER"] = "admin"
            env["AGLOG_KEY"] = "root"
            env["AGLOG_ACCOUNT"] = "admin"
            env["AGLOG_DB"] = database
            return env
        }

        // MARK: CLI + process plumbing

        @discardableResult
        func runCLI(_ arguments: String...) throws -> String {
            let process = Process()
            process.executableURL = binaryURL
            process.arguments = arguments
            process.currentDirectoryURL = workDirectory
            process.environment = childEnvironment
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = pipe
            try process.run()
            process.waitUntilExit()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            let output = String(decoding: data, as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard process.terminationStatus == 0 else {
                throw FixtureError.cli("aglog \(arguments.first ?? "") → status \(process.terminationStatus): \(output)")
            }
            print("[live] aglog \(arguments.joined(separator: " ")) → \(output)")
            return output
        }

        func provision() throws -> Provisioned {
            _ = try runCLI("init")
            _ = try runCLI(
                "session", "start", "--actor", "hermes",
                "--project", "Aglog Apple M1",
                "--summary", "M1 live connection test"
            )
            // Logged WITHOUT --outcome on purpose: the review pass asserts the
            // activity_without_outcome finding against this activity.
            let activityID = try runCLI(
                "log", "--kind", "implement",
                "--summary", "built the typed API client",
                "--mentions", "sacct,swift"
            )
            let knowledgeID = try runCLI(
                "know", "Swift Testing decodes all 13 vendored fixtures",
                "--about", "sacct"
            )
            return Provisioned(activityID: activityID, knowledgeID: knowledgeID)
        }

        func startServe() throws {
            let process = Process()
            process.executableURL = binaryURL
            process.arguments = ["serve", "--port", String(servePort), "--token", serverToken]
            process.currentDirectoryURL = workDirectory
            process.environment = childEnvironment
            try process.run()
            serveProcess = process
            print("[live] aglog serve started on port \(servePort) (pid \(process.processIdentifier))")
        }

        func waitForServe(maxSeconds: Int = 10) async throws {
            let client = ApiClient(baseURL: serveURL, token: serverToken)
            let deadline = Date().addingTimeInterval(TimeInterval(maxSeconds))
            while Date() < deadline {
                if (try? await client.meta()) != nil { return }
                try await Task.sleep(for: .milliseconds(200))
            }
            throw FixtureError.serveStart
        }

        func stopServe() {
            guard let process = serveProcess else { return }
            if process.isRunning { process.terminate() }
            let deadline = Date().addingTimeInterval(5)
            while process.isRunning && Date() < deadline {
                Thread.sleep(forTimeInterval: 0.1)
            }
            if process.isRunning {
                kill(process.processIdentifier, SIGKILL)
            }
            serveProcess = nil
            print("[live] aglog serve stopped")
        }

        // MARK: TerminusDB side

        /// Async HTTP status helper (nil = connection failed / timed out).
        private func statusCode(
            _ url: URL, method: String = "GET", timeout: TimeInterval = 4
        ) async -> Int? {
            var request = URLRequest(url: url)
            request.httpMethod = method
            request.timeoutInterval = timeout
            request.setValue(
                "Basic " + Data("admin:root".utf8).base64EncodedString(),
                forHTTPHeaderField: "Authorization"
            )
            guard let (_, response) = try? await URLSession.shared.data(for: request),
                  let http = response as? HTTPURLResponse else { return nil }
            return http.statusCode
        }

        func terminusDBIsUp() async -> Bool {
            let status = await statusCode(terminusBaseURL.appending(path: "api/info"))
            print("[live] TerminusDB \(terminusBaseURL.absoluteString)/api/info → HTTP \(status.map(String.init) ?? "unreachable")")
            return status == 200
        }

        /// True when nothing is listening on the serve port (a refused connect).
        func servePortIsFree() async -> Bool {
            var request = URLRequest(url: serveURL.appending(path: "api/v1/meta"))
            request.timeoutInterval = 1
            let gotResponse = (try? await URLSession.shared.data(for: request)) != nil
            if gotResponse { print("[live] port \(servePort) is already in use") }
            return !gotResponse
        }

        /// Force-deletes the throwaway DB (safe on a missing DB).
        @discardableResult
        func deleteDatabase() async -> Int? {
            var components = URLComponents(
                url: terminusBaseURL.appending(path: "api/db/admin/\(database)"),
                resolvingAgainstBaseURL: false
            )!
            components.queryItems = [URLQueryItem(name: "force", value: "true")]
            let status = await statusCode(components.url!, method: "DELETE", timeout: 10)
            print("[live] TerminusDB delete \(database)?force=true → HTTP \(status.map(String.init) ?? "unreachable")")
            return status
        }

        func teardown() async {
            stopServe()
            _ = await deleteDatabase()
            try? FileManager.default.removeItem(at: workDirectory)
        }
    }

    /// Runs `body` against a fresh throwaway server, with best-effort teardown on all
    /// paths. Skips (returns) when live prerequisites are unavailable.
    static func withLiveServer(
        _ body: (LiveServerFixture, Provisioned) async throws -> Void
    ) async throws {
        // Resolve the endpoint FIRST — a malformed override must fail loudly
        // even when the binary is also missing (otherwise the skip guard below
        // would hide the override problem entirely).
        print("[live] TerminusDB endpoint: \(Self.terminusEndpoint.url.absoluteString) (from \(Self.terminusEndpoint.source))")
        guard let binaryURL = ServerBinaryLocator.locate() else {
            print("[live] SKIPPED: no `aglog` binary found (FR-18 probe)")
            return
        }
        print("[live] binary: \(binaryURL.path)")
        let fixture = try LiveServerFixture(
            binaryURL: binaryURL,
            servePort: servePort,
            terminusBaseURL: Self.terminusEndpoint.url,
            database: database
        )
        guard await fixture.terminusDBIsUp() else {
            print("[live] SKIPPED: TerminusDB is not running at \(Self.terminusEndpoint.url.absoluteString)")
            return
        }
        guard await fixture.servePortIsFree() else {
            print("[live] SKIPPED: port \(servePort) is in use")
            return
        }
        defer { fixture.stopServe() } // safety net for pre-teardown throws
        _ = await fixture.deleteDatabase() // self-heal a leaked throwaway DB, if any
        let provisioned = try fixture.provision()
        try fixture.startServe()
        try await fixture.waitForServe()
        do {
            try await body(fixture, provisioned)
        } catch {
            await fixture.teardown()
            throw error
        }
        await fixture.teardown()
    }

    // MARK: - Tests

    @Test("Live endpoints: 200s via the typed client + 401/404/400 error envelopes")
    func liveEndpointsRespondThroughTheTypedClient() async throws {
        var evidence: [String: String] = [:]

        try await Self.withLiveServer { fixture, provisioned in
            let client = ApiClient(baseURL: fixture.serveURL, token: fixture.serverToken)
            let tokenless = ApiClient(baseURL: fixture.serveURL, token: nil)

            // 1. meta → 200 (with bearer token).
            let meta = try await client.meta()
            #expect(meta.product == "aglog")
            #expect(meta.api == 1)
            #expect(meta.isUp == true)
            #expect(meta.database == "admin/\(fixture.database)")
            evidence["GET /meta (token)"] = "200 product=\(meta.product) api=\(meta.api) db=\(meta.database)"

            // 2. meta without token → 401 unauthorized envelope (§3.1: configuration error).
            do {
                _ = try await tokenless.meta()
                Issue.record("Expected 401 without bearer token")
            } catch let error as AglogAPIError {
                #expect(error.code == .unauthorized)
                #expect(error.httpStatusCode == 401)
                #expect(error.message == "missing or invalid bearer token")
                evidence["GET /meta (no token)"] = "401 unauthorized (envelope decoded, message verbatim)"
            }

            // 3. graph → 200, typed nodes/links.
            let graph = try await client.graph(days: nil, project: nil, ref: nil)
            let projectNode = graph.nodes.first { $0.id == "Project/aglog-apple-m1" }
            #expect(projectNode?.type == .project)
            #expect(graph.nodes.contains { $0.id == "Actor/hermes" })
            #expect(graph.nodes.contains { $0.id == "Concept/sacct" })
            #expect(graph.nodes.contains { $0.id == "Concept/swift" })
            // Single activity attributed solely to the session primary → NO `actors`
            // link may render (§3.2 deviation-edge rule).
            #expect(!graph.links.contains { $0.rel == .actors })
            evidence["GET /graph"] = "200 nodes=\(graph.nodes.count) links=\(graph.links.count)"

            // 3b. FR-6: the filtered re-query path — days + project parameters live
            // against a real server (M2 filter wiring).
            let filtered = try await client.graph(days: 7, project: "Project/aglog-apple-m1", ref: nil)
            #expect(filtered.nodes.contains { $0.id == "Project/aglog-apple-m1" })
            #expect(filtered.nodes.count <= graph.nodes.count)
            evidence["GET /graph?days=7&project=…"] =
                "200 nodes=\(filtered.nodes.count) links=\(filtered.links.count)"

            // 3c. FR-21: rawDocument returns the verbatim /doc payload; the typed
            // decode of the same bytes agrees.
            let rawConcept = try await client.rawDocument(id: "Concept/sacct", ref: nil)
            let typedFromRaw = try JSONDecoder().decode(AglogDocument.self, from: rawConcept)
            #expect(typedFromRaw.id == "Concept/sacct")
            #expect(typedFromRaw.label == "sacct")
            #expect(String(decoding: rawConcept, as: UTF8.self).contains("Concept/sacct"))
            evidence["GET /doc raw bytes (FR-21)"] =
                "200 bytes=\(rawConcept.count) type=\(typedFromRaw.type)"

            // 4. projects → 200, sorted array.
            let projects = try await client.projects(ref: nil)
            #expect(projects.map(\.id) == ["Project/aglog-apple-m1"])
            evidence["GET /projects"] = "200 \(projects.map(\.id))"

            // 5. doc (existing) → 200, raw schema fields verbatim.
            let concept = try await client.document(id: "Concept/sacct", ref: nil)
            #expect(concept.type == "Concept")
            #expect(concept.label == "sacct")
            evidence["GET /doc?id=Concept/sacct"] = "200 type=\(concept.type) label=\(concept.label ?? "")"

            // 6. doc (missing) → 404 not_found envelope (the M1-spec'd error case).
            do {
                _ = try await client.document(id: "Concept/missing", ref: nil)
                Issue.record("Expected 404 for Concept/missing")
            } catch let error as AglogAPIError {
                #expect(error.code == .notFound)
                #expect(error.httpStatusCode == 404)
                #expect(error.message == "Concept/missing not found")
                evidence["GET /doc?id=Concept/missing"] = "404 not_found (message verbatim)"
            }

            // 7. timeline → 200, raw docs sorted, sets present.
            let timeline = try await client.timeline(project: "Project/aglog-apple-m1", days: nil, ref: nil)
            #expect(timeline.project.id == "Project/aglog-apple-m1")
            #expect(timeline.sessions.count == 1)
            #expect(timeline.activities.map(\.id) == [provisioned.activityID])
            #expect(timeline.activities[0].outcome == nil) // logged without --outcome
            #expect(timeline.activities[0].mentions?.contains("Concept/sacct") == true)
            #expect(timeline.knowledge.map(\.id) == [provisioned.knowledgeID])
            #expect(timeline.knowledge[0].discoveredIn == provisioned.activityID)
            evidence["GET /timeline?project=Project/aglog-apple-m1"] =
                "200 sessions=\(timeline.sessions.count) activities=\(timeline.activities.count) knowledge=\(timeline.knowledge.count)"

            // 8. workstream → canonical markdown bytes.
            let markdown = try await client.workstream(project: "Project/aglog-apple-m1", days: nil, ref: nil)
            let text = String(decoding: markdown, as: UTF8.self)
            #expect(text.hasPrefix("# Workstream: Aglog Apple M1"))
            #expect(text.contains(provisioned.activityID))
            #expect(text.contains("- [\(provisioned.knowledgeID)]"))
            evidence["GET /workstream"] = "200 text/markdown bytes=\(markdown.count)"

            // 9. review (days omitted → server default 7, spec §3.2).
            let review = try await client.review(days: nil, ref: nil)
            #expect(review.windowDays == 7)
            #expect(review.counts.projects == 1)
            #expect(review.counts.activities == 1)
            let outcomeless = review.findings.first {
                $0.kind == .activityWithoutOutcome && $0.subject == provisioned.activityID
            }
            #expect(outcomeless != nil)
            #expect(outcomeless?.suggestedPredicate == nil)
            evidence["GET /review"] = "200 window_days=\(review.windowDays) findings=\(review.findings.count)"

            // 10. POST /link → 200 `linked`, then `already_linked` on repeat (Set dedupe).
            let linkRequest = LinkRequest(
                subject: provisioned.knowledgeID,
                predicate: .about,
                object: "Concept/swift",
                author: "m1-live-test"
            )
            let first = try await client.link(linkRequest)
            #expect(first.result == .linked)
            let second = try await client.link(linkRequest)
            #expect(second.result == .alreadyLinked)
            evidence["POST /link (about → Concept/swift)"] =
                "200 linked, then already_linked (Set dedupe)"

            // 11. POST /link with an out-of-whitelist predicate → 400
            // predicate_not_allowed envelope. The typed client cannot express this;
            // go through URLSession so the live envelope shape stays honest.
            var rawRequest = URLRequest(url: fixture.serveURL.appending(path: "api/v1/link"))
            rawRequest.httpMethod = "POST"
            rawRequest.setValue("Bearer \(fixture.serverToken)", forHTTPHeaderField: "Authorization")
            rawRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
            rawRequest.httpBody = try JSONSerialization.data(withJSONObject: [
                "subject": provisioned.activityID,
                "predicate": "hates",
                "object": "Concept/sacct",
            ])
            let (rawData, rawResponse) = try await URLSession.shared.data(for: rawRequest)
            let rawHTTP = try #require(rawResponse as? HTTPURLResponse)
            #expect(rawHTTP.statusCode == 400)
            let envelope = try JSONDecoder().decode(APIErrorEnvelope.self, from: rawData)
            #expect(envelope.code == .predicateNotAllowed)
            #expect(envelope.message.contains("\"hates\""))
            #expect(envelope.message.contains("allowed:"))
            evidence["POST /link (predicate hates)"] = "400 predicate_not_allowed (envelope decoded)"

            // 12. M2.12 — meta.revision is the head commit id, self-consistent
            // with /revisions' newest row (spec §3.2: "meta's revision is head").
            // NOTE: the POST /link above created a commit, so meta is
            // re-read HERE — the self-consistency claim is about the pair
            // of calls, not the test's own ordering.
            let freshMeta = try await client.meta()
            #expect(!freshMeta.revision.isEmpty, "a live database with commits reports its head revision")
            let revisions = try await client.revisions(limit: 10)
            #expect(!revisions.isEmpty)
            #expect(revisions[0].id == freshMeta.revision,
                    "meta.revision == the newest revisions row (head)")
            // Newest-first: timestamps descending (deterministic ordering).
            let timestamps = revisions.map(\.timestamp)
            #expect(timestamps == timestamps.sorted(by: >))
            #expect(revisions.allSatisfy { !$0.author.isEmpty && !$0.message.isEmpty })
            evidence["GET /revisions?limit=10"] =
                "200 commits=\(revisions.count) head=\(revisions[0].shortID)"

            // 13. M2.12 — ref pinning: a valid commit id pins the read; the
            // pinned graph answers 200 from that commit's state; an unknown
            // ref answers 404 not_found (never a silently degraded head
            // read, spec §3.2 *Revision pinning*).
            let pinnedRef = revisions[0].id
            let pinnedGraph = try await client.graph(days: nil, project: nil, ref: pinnedRef)
            #expect(!pinnedGraph.nodes.isEmpty)
            #expect(pinnedGraph.nodes.contains { $0.id == "Concept/sacct" })
            evidence["GET /graph?ref=<head>"] = "200 pinned nodes=\(pinnedGraph.nodes.count)"

            do {
                _ = try await client.graph(days: nil, project: nil, ref: "not-a-real-commit-id")
                Issue.record("Expected 404 for an unknown ref")
            } catch let error as AglogAPIError {
                #expect(error.code == .notFound)
                #expect(error.httpStatusCode == 404)
                evidence["GET /graph?ref=<unknown>"] = "404 not_found (envelope decoded)"
            }

            // Persist the evidence file for the M1 report.
            let path = URL(fileURLWithPath: "/tmp/aglog-m1-live-evidence.json")
            let payload = try JSONSerialization.data(
                withJSONObject: ["database": fixture.database, "endpoints": evidence],
                options: [.prettyPrinted, .sortedKeys]
            )
            try payload.write(to: path)
            print("[live] evidence written to \(path.path)")
        }
    }

    @Test("M2.6: live /cluster — typed assignments, k echo, determinism (throwaway DB)")
    func liveClusterEndpointThroughTheTypedClient() async throws {
        var evidence: [String: String] = [:]

        try await Self.withLiveServer { fixture, _ in
            // Seed two semantically distinct activity groups (the core
            // repo's live-cluster pattern) so non-trivial clusters are
            // possible once the ASYNC vector index catches up (spec §3.2).
            let groups: [[String]] = [
                [
                    "tuned postgresql autovacuum thresholds on the reports database",
                    "rebalanced postgresql vacuum workers to cut table bloat",
                    "documented postgresql vacuum tuning parameters for the ops runbook",
                ],
                [
                    "refactored the react dashboard components to typescript strict mode",
                    "migrated react class components to typescript hooks",
                    "added typescript generics to the react form widgets",
                ],
            ]
            for summary in groups.flatMap({ $0 }) {
                _ = try fixture.runCLI("log", "--kind", "implement", "--summary", summary)
            }

            let client = ApiClient(baseURL: fixture.serveURL, token: fixture.serverToken)
            let graph = try await client.graph(days: nil, project: nil, ref: nil)
            let nodeIDs = Set(graph.nodes.map(\.id))

            // The k echo is server-side coercion (spec §3.2) — deterministic,
            // no vectors needed: omitted → the server's default 5; explicit
            // 2 → 2. A stack without the vector index answers 500
            // `server_error` — that IS the client contract's other branch
            // (surface friendly, disable the mode), so assert it too.
            let first: ClusterResponse
            do {
                first = try await client.cluster(k: nil)
            } catch let error as AglogAPIError where error.code == .serverError {
                #expect(error.httpStatusCode == 500)
                print("[live] vector stack unavailable — the 500 server_error path asserted instead")
                evidence["GET /cluster (no vector stack)"] = "500 server_error (envelope decoded)"
                return
            }
            #expect(first.k == 5, "omitted k echoes the server default")

            // Assignments cover EVERY /graph node id (spec §3.2 universe rule).
            #expect(Set(first.assignments.keys) == nodeIDs,
                    "assignments must cover the graph universe; \(nodeIDs.count) nodes")
            #expect(first.counts.nodes == nodeIDs.count)
            #expect(first.counts.clusters == Set(first.assignments.values).count)
            #expect(first.assignments.values.allSatisfy { $0.hasPrefix("C") })

            // Determinism (normative): identical OBSERVABLE state → identical
            // assignments. The vector index is asynchronous (spec §3.2: a
            // recently committed document may cluster singly until the index
            // catches up), so determinism is gated on INDEX STABILITY — two
            // consecutive calls agreeing — not on wall-clock timing.
            let k2 = try await client.cluster(k: 2)
            #expect(k2.k == 2, "the effective k is echoed")

            var previous = k2
            var current = try await client.cluster(k: 2)
            var stable = current.assignments == previous.assignments
            let deadline = Date().addingTimeInterval(15)
            while !stable, Date() < deadline {
                try await Task.sleep(for: .seconds(1))
                previous = current
                current = try await client.cluster(k: 2)
                stable = current.assignments == previous.assignments
            }
            #expect(stable, "consecutive /cluster calls must agree once the index settles: \(previous.counts.clusters) → \(current.counts.clusters) clusters")

            let split = current.counts.clusters < current.counts.nodes
            print("[live] /cluster k=2: \(current.counts.nodes) nodes → \(current.counts.clusters) clusters\(split ? " (semantic split materialized)" : " (still singletons — no split observed within 15s)")")
            evidence["GET /cluster?k=2"] =
                "200 nodes=\(current.counts.nodes) clusters=\(current.counts.clusters) stable=\(stable)"

            let path = URL(fileURLWithPath: "/tmp/aglog-m26-live-cluster-evidence.json")
            let payload = try JSONSerialization.data(
                withJSONObject: ["database": fixture.database, "endpoints": evidence],
                options: [.prettyPrinted, .sortedKeys]
            )
            try payload.write(to: path)
            print("[live] evidence written to \(path.path)")
        }
    }

    @Test("FR-17: AppModel flips connected → disconnected when serve stops")
    func appModelConnectionStateFlipsWithServerLifecycle() async throws {
        try await Self.withLiveServer { fixture, _ in
            let suiteName = "aglog-m1-flip-test"
            let defaults = UserDefaults(suiteName: suiteName)!
            defer { defaults.removePersistentDomain(forName: suiteName) }
            let keychainService = "edu.upenn.parcc.aglog.tests"
            defer { KeychainStore.delete(service: keychainService, account: "bearer-token") }

            let config = AppConfig(defaults: defaults, keychainService: keychainService)
            config.baseURLString = "http://127.0.0.1:\(fixture.servePort)"
            config.token = fixture.serverToken
            let model = AppModel(config: config)

            // Freshly launched app state: idle.
            #expect(model.state == .idle)

            // Server up → probe flips to connected with live meta.
            await model.probeOnce()
            #expect(model.state == .connected)
            #expect(model.meta?.database == "admin/\(fixture.database)")
            #expect(model.meta?.isUp == true)
            print("[live] AppModel → connected (meta database \(model.meta?.database ?? "?"))")

            // Server down → probe flips to disconnected with a surfaced error (FR-17:
            // no crash, view state preserved, Reconnect available).
            fixture.stopServe()
            await model.probeOnce()
            #expect(model.state == .disconnected)
            #expect(model.meta == nil)
            #expect(model.lastError != nil)
            print("[live] AppModel → disconnected (\(model.lastError ?? "?"))")
        }
    }

    // MARK: - M3: timeline, knowledge, workstream export (throwaway DB)

    @Test("M3: live LibraryModel — projects, timeline sections, knowledge, export byte-verbatim")
    func m3LibraryModelTimelineKnowledgeAndExportLive() async throws {
        var evidence: [String: String] = [:]

        try await Self.withLiveServer { fixture, provisioned in
            let client = ApiClient(baseURL: fixture.serveURL, token: fixture.serverToken)
            let projectID = "Project/aglog-apple-m1"

            // FR-1: the dynamic projects list over the live server.
            let projects = try await client.projects(ref: nil)
            #expect(projects.map(\.id) == [projectID])
            evidence["GET /projects"] = "200 \(projects.map(\.id))"

            // The LibraryModel over the live client: the exact paths the app drives.
            let library = LibraryModel(service: { client }, defaultDays: 0)
            #expect(library.projectsPhase == .loading)
            await library.loadProjects()
            #expect(library.projectsPhase == .populated)
            #expect(library.selectedProjectID == nil, "nothing is selected until the user picks a project")

            // FR-8: selecting the project fetches + sections the timeline.
            await library.selectProject(projectID)
            #expect(library.timelinePhase == .populated)
            let sections = library.sections
            #expect(sections.count == 1, "one provisioned session")
            #expect(sections[0].activityCount == 1)
            #expect(sections[0].knowledgeCount == 1, "the provisioned lesson callouts its discovered_in activity")
            let rowIDs = sections[0].rows.map(\.id)
            #expect(rowIDs.last == provisioned.knowledgeID, "the callout row follows its anchor")
            #expect(sections[0].rows.first?.kind == .activity)

            // FR-9: the histogram derives from the same payload (1 activity → 1 bin).
            #expect(library.histogram.count == 1)
            #expect(library.histogram[0].count == 1)

            // FR-11/FR-12: knowledge anatomy + client-side term search, live.
            let entries = library.knowledgeEntries
            #expect(entries.count == 1)
            #expect(entries[0].about == ["Concept/sacct"])
            #expect(entries[0].discoveredIn == provisioned.activityID)
            library.knowledgeSearchText = "sacct"
            #expect(library.filteredKnowledgeEntries.count == 1)
            library.knowledgeSearchText = "nomatch-term"
            #expect(library.filteredKnowledgeEntries.isEmpty)
            library.knowledgeSearchText = ""

            // The discovered-in session attribution (the knowledge view's link).
            #expect(library.session(ofActivity: provisioned.activityID)?.id != nil)

            // Reveal: the same-activity re-reveal must re-fire (epoch).
            library.reveal(activityID: provisioned.activityID)
            let first = library.revealRequest
            library.reveal(activityID: provisioned.activityID)
            #expect(library.revealRequest?.epoch != first?.epoch)

            // FR-10 — THE byte gate: the client's /workstream bytes vs the
            // CLI's `aglog workstream` rendering. Two known non-substantive
            // deltas: the renderer stamps "generated <RFC3339>" at second
            // granularity (a CLI run and an HTTP fetch a second apart differ
            // only there), and the test's CLI capture trims the trailing
            // newline. Normalize exactly those, then compare byte-for-byte
            // (spec §6.4 Behavior diff gate; the verbatim servedBytes →
            // export-file identity is asserted below, untouched).
            let servedBytes = try await client.workstream(project: projectID, days: nil, ref: nil)
            let cliText = try fixture.runCLI("workstream", "--project", "Aglog Apple M1")
            if servedBytes == Data(cliText.utf8) {
                evidence["GET /workstream vs CLI"] = "byte-identical (same generation second)"
            } else {
                let normalizedServed = try Self.normalizeRenderDeltas(servedBytes)
                let normalizedCLI = try Self.normalizeRenderDeltas(Data(cliText.utf8))
                #expect(normalizedServed == normalizedCLI,
                        "workstream bytes differ beyond the generated-timestamp segment / trailing newline")
                evidence["GET /workstream vs CLI"] =
                    "identical modulo the generated timestamp (renderer stamps wall-clock seconds)"
            }
            #expect(String(decoding: servedBytes, as: UTF8.self).hasPrefix("# Workstream: Aglog Apple M1"))

            // The export path end-to-end: fetch → injected panel → file, with
            // the suggested filename slug, and the FILE byte-verbatim (FR-10).
            let destination = FileManager.default.temporaryDirectory
                .appending(path: "aglog-m3-live-export-\(UUID().uuidString).md")
            var suggestedNames: [String] = []
            library.savePanelPresenter = { name in
                suggestedNames.append(name)
                return destination
            }
            await library.exportWorkstream()
            #expect(suggestedNames == ["workstream-aglog-apple-m1.md"],
                    "FR-10 filename suggestion: workstream-<slug>.md")
            guard case .succeeded(let url) = library.exportPhase else {
                Issue.record("live export did not succeed: \(library.exportPhase)")
                return
            }
            #expect(url == destination)
            let written = try Data(contentsOf: destination)
            // VERBATIM modulo the renderer's generated-timestamp segment: the
            // export performs its own /workstream fetch, and the renderer stamps
            // `generated` at SECOND granularity — two fetches crossing a second
            // boundary differ in that one segment with fully correct code. The
            // served-vs-CLI comparison above normalizes the same delta; the
            // byte-verbatim guarantee holds for everything the server controls.
            if written == servedBytes {
                evidence["Export (FR-10)"] = "bytes=\(written.count) filename=\(suggestedNames.first ?? "?") (byte-identical, same generation second)"
            } else {
                let normalizedWritten = try Self.normalizeRenderDeltas(written)
                let normalizedServed = try Self.normalizeRenderDeltas(servedBytes)
                #expect(normalizedWritten == normalizedServed,
                        "the exported file must carry the server bytes VERBATIM (modulo the renderer's generated-timestamp segment)")
                evidence["Export (FR-10)"] = "bytes=\(written.count) filename=\(suggestedNames.first ?? "?") identical modulo the generation second"
            }

            try? FileManager.default.removeItem(at: destination)

            let path = URL(fileURLWithPath: "/tmp/aglog-m3-live-evidence.json")
            let payload = try JSONSerialization.data(
                withJSONObject: ["database": fixture.database, "endpoints": evidence],
                options: [.prettyPrinted, .sortedKeys]
            )
            try payload.write(to: path)
            print("[live] M3 evidence written to \(path.path)")
        }
    }

    /// Normalizes the two known non-substantive deltas between a CLI capture
    /// and a served /workstream body: the `generated <RFC3339>` stamp (the
    /// renderer stamps wall-clock seconds) and the trailing newline (the CLI
    /// capture trims it). Everything else must match byte-for-byte.
    private static func normalizeRenderDeltas(_ data: Data) throws -> Data {
        let text = try #require(String(data: data, encoding: .utf8))
        let regularized = text.replacingOccurrences(
            of: #"generated [0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(\.[0-9]+)?Z"#,
            with: "generated <ts>",
            options: .regularExpression
        )
        return Data(regularized.trimmingCharacters(in: .whitespacesAndNewlines).utf8)
    }
}
