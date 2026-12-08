import SwiftUI
import UniformTypeIdentifiers

/// FR-2: the trailing inspector pane — the selected node's full `/doc` document
/// with clickable references (unbounded drill-down), a back/breadcrumb stack,
/// FR-21 research telemetry fields (inspector-only), and export/copy of the raw
/// document JSON (the verbatim `/doc` payload).
///
/// Liquid Glass note (spec §6.1): this is a standard `.inspector` pane — no
/// custom background, no material overrides; Liquid Glass arrives free.
struct InspectorView: View {
    @State private var isSaving = false

    let model: InspectorModel
    let rootID: String?
    /// The already-loaded `/graph` payload. Cross-reference labels and the
    /// graph-derived type sections (Session activities, Concept mentions,
    /// Actor sessions, Project/Repository rollups) read this value; no new
    /// endpoint or fetch is introduced. Nil is valid: ids fall back to
    /// their raw form and graph-only sections stay absent.
    var graph: GraphPayload? = nil

    var body: some View {
        Group {
            switch model.phase {
            case .nothingSelected:
                ContentUnavailableView(
                    "Nothing selected",
                    systemImage: "sidebar.trailing",
                    description: Text("Click a node in the graph to inspect its document.")
                )
                // Fill the inspector column (mirroring the .loading case):
                // without this the empty state sizes intrinsically and a
                // short state view centers in the .inspector region instead
                // of pinning to the top (VM-suite evidence from the
                // panel-header era: the header stack rendered centered at
                // y=431 in an 800-tall panel, top blank — the mechanism
                // outlived the header: any intrinsically-sized state view
                // under the docked inspector rides out of position).
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .textSelection(.enabled)
            case .loading:
                ProgressView("Loading document…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .populated:
                populatedContent
            case .failed:
                if model.current != nil {
                    // Keep the current document visible; the failure banner overlays.
                    populatedContent
                } else {
                    ContentUnavailableView {
                        Label("Couldn't load the document", systemImage: "exclamationmark.triangle")
                    } description: {
                        // The verbatim failure detail rides the shared
                        // selectable component (the copyable-error rule,
                        // 2026-12-03 report).
                        if case .failed(let message) = model.phase { CopyableMessageText(text: message) }
                    } actions: {
                        Button("Retry") { Task { await model.retry() } }
                    }
                    .textSelection(.enabled)
                }
            }
        }
        .task(id: rootID) {
            if let rootID { await model.open(rootID) }
        }
    }

    // MARK: - Populated

    @ViewBuilder
    private var populatedContent: some View {
        if let entry = model.current {
            let presentation = DocumentPresentation.make(document: entry.document, graph: graph)
            Form {
                identitySection(entry.document, presentation: presentation)
                if model.canGoBack {
                    breadcrumbSection
                }
                if presentation.isKnownType {
                    DocumentTypeDetailView(presentation: presentation) { target in
                        Task { await model.drill(to: target) }
                    }
                } else {
                    // Additive schema safety: unknown/future @type values
                    // keep the exact pre-type-aware rendering.
                    fieldsSection(entry.document)
                    referencesSection(entry.document)
                }
                telemetrySection(entry.document)
                exportSection(entry)
            }
            .formStyle(.grouped)
            .overlay(alignment: .top) {
                if case .failed(let message) = model.phase { failureBanner(message) }
            }
        }
    }

    private func identitySection(
        _ document: AglogDocument,
        presentation: DocumentPresentation
    ) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 8) {
                Text(presentation.title)
                    .font(.headline)
                    .multilineTextAlignment(.leading)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("inspector.identity.title")

                LabeledContent("Type") {
                    if let type = presentation.nodeType {
                        Label(presentation.typeTitle, systemImage: NodeTypeIcon.symbol(for: type))
                            .foregroundStyle(NodeTypeColor.color(for: type))
                            .accessibilityIdentifier("inspector.identity.type")
                    } else {
                        Label(presentation.typeTitle, systemImage: "doc.text")
                            .foregroundStyle(.secondary)
                            .accessibilityIdentifier("inspector.identity.type")
                    }
                }

                LabeledContent("ID") {
                    Text(document.id)
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                        .lineLimit(2)
                        .accessibilityIdentifier("inspector.identity.id")
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("inspector.identity")
        } header: {
            Label("Document", systemImage: "doc.text")
        }
    }

    /// Back/breadcrumb navigation over the drill-down stack (FR-2).
    ///
    /// 2026-12-03 crash (user-reported EXC_BREAKPOINT: `closure #3 … in
    /// breadcrumbSection.getter` → `Array._checkSubscript`, inside
    /// `ForEachChild.updateValue()` — viewing a Repository node, clicking an
    /// edge): the ForEach subscripted the LIVE `@Observable` array inside an
    /// offset-identity body, so a stack mutation landing in the same SwiftUI
    /// transaction (the click's drill-down, or a selection change resetting
    /// the stack through `open`) left a child evaluating a stale index
    /// against the mutated array — out of bounds. The fix is VALUE SEMANTICS:
    /// capture the path ONCE per view update and read ONLY the snapshot —
    /// a mid-transaction mutation cannot invalidate children built against
    /// the captured value; SwiftUI rebuilds with the next update's fresh
    /// snapshot. Offset identity is deliberate (drill-down paths may legally
    /// revisit a document, so id-by-element would collide on duplicate ids).
    private var breadcrumbSection: some View {
        let path = model.breadcrumb
        return Section("Path") {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    Button {
                        model.pop()
                    } label: {
                        Label("Back", systemImage: "chevron.backward")
                            .labelStyle(.iconOnly)
                    }
                    .accessibilityLabel("Go back to previous document")
                    .help("Go back")

                    ForEach(path.indices, id: \.self) { index in
                        let id = path[index]
                        if index < path.count - 1 {
                            Button(id) { model.pop(to: index) }
                                .buttonStyle(.link)
                                .lineLimit(1)
                                .help("Back to \(id)")
                        } else {
                            Text(id)
                                .font(.system(.caption, design: .monospaced))
                                .lineLimit(1)
                                .foregroundStyle(.secondary)
                        }
                        if index < path.count - 1 {
                            Image(systemName: "chevron.right")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                        }
                    }
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Drill-down path, \(path.count) documents deep")
        }
    }

    private func fieldsSection(_ document: AglogDocument) -> some View {
        Section("Fields") {
            let fields = DocumentFields.fields(in: document)
            if fields.isEmpty {
                Text("No scalar fields on this document.")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(fields) { field in
                    LabeledContent(field.title) {
                        Text(field.value)
                            .multilineTextAlignment(.trailing)
                            .textSelection(.enabled)
                    }
                }
            }
        }
    }

    /// FR-2: clickable references — clicking drills down into the referenced
    /// document (the graph selection follows once the user returns to it).
    private func referencesSection(_ document: AglogDocument) -> some View {
        Section("References") {
            let references = DocumentReferences.references(in: document)
            if references.isEmpty {
                Text("No references from this document.")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(references) { reference in
                    Button {
                        Task { await model.drill(to: reference.target) }
                    } label: {
                        LabeledContent {
                            HStack(spacing: 4) {
                                Text(reference.target)
                                    .font(.system(.caption, design: .monospaced))
                                    .lineLimit(1)
                                Image(systemName: "chevron.right")
                                    .font(.caption2)
                                    .foregroundStyle(.tertiary)
                            }
                        } label: {
                            Text(reference.field)
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(reference.field) reference, \(reference.target)")
                    .help("Open \(reference.target)")
                }
            }
        }
    }

    /// FR-21: research telemetry — rendered ONLY here (the generic sections
    /// exclude these keys; default graph/timeline views never see them).
    private func telemetrySection(_ document: AglogDocument) -> some View {
        let fields = ResearchTelemetry.fields(for: document)
        return Group {
            if !fields.isEmpty {
                Section {
                    ForEach(fields) { field in
                        if let target = field.referenceTarget {
                            Button {
                                Task { await model.drill(to: target) }
                            } label: {
                                LabeledContent(field.title) {
                                    HStack(spacing: 4) {
                                        Text(field.value)
                                            .font(.system(.caption, design: .monospaced))
                                            .lineLimit(1)
                                        Image(systemName: "chevron.right")
                                            .font(.caption2)
                                            .foregroundStyle(.tertiary)
                                    }
                                }
                                .buttonStyle(.plain)
                            }
                            .accessibilityLabel("\(field.title) telemetry, \(field.value)")
                            .help("Open \(field.value)")
                        } else {
                            LabeledContent(field.title) {
                                Text(field.value)
                                    .multilineTextAlignment(.trailing)
                                    .textSelection(.enabled)
                            }
                        }
                    }
                } header: {
                    Label("Research telemetry", systemImage: "waveform.path.ecg")
                } footer: {
                    Text("Provenance fields shown in the inspector only.")
                }
            }
        }
    }

    /// FR-21: export/copy of the raw document JSON — the verbatim `/doc` bytes.
    private func exportSection(_ entry: InspectorModel.Entry) -> some View {
        Section {
            LabeledContent("Payload", value: byteCount(entry.rawJSON.count))
            HStack {
                Button {
                    PasteboardWriter.copy(String(decoding: entry.rawJSON, as: UTF8.self))
                } label: {
                    Label("Copy JSON", systemImage: "doc.on.doc")
                }
                .accessibilityLabel("Copy the raw document JSON")

                Button {
                    isSaving = true
                } label: {
                    Label("Save…", systemImage: "square.and.arrow.down")
                }
                .accessibilityLabel("Save the raw document JSON to a file")
            }
            .fileExporter(
                isPresented: $isSaving,
                document: RawJSONDocument(data: entry.rawJSON),
                contentType: .json,
                defaultFilename: defaultFilename(for: entry.document),
                onCompletion: { _ in }
            )
        } header: {
            Label("Raw document", systemImage: "curlybraces")
        }
    }

    private func failureBanner(_ message: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle")
                .foregroundStyle(.secondary)
            CopyableMessageText(text: message)
                .lineLimit(2)
            Spacer(minLength: 8)
            Button("Retry") { Task { await model.retry() } }
                .controlSize(.small)
        }
        .padding(EdgeInsets(top: 8, leading: 12, bottom: 8, trailing: 12))
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
        .padding(.horizontal, 12)
        .padding(.top, 8)
        .accessibilityElement(children: .combine)
    }

    private func byteCount(_ count: Int) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(count), countStyle: .file)
    }

    private func defaultFilename(for document: AglogDocument) -> String {
        let slug = document.id
            .replacingOccurrences(of: "/", with: "-")
            .lowercased()
        return slug + ".json"
    }
}

/// `FileDocument` wrapper so the save panel writes the payload bytes verbatim
/// (FR-21 export = the raw `/doc` payload, byte-for-byte).
struct RawJSONDocument: FileDocument {
    nonisolated static var readableContentTypes: [UTType] { [.json] }

    let data: Data

    init(data: Data) { self.data = data }

    nonisolated init(configuration: ReadConfiguration) throws {
        data = configuration.file.regularFileContents ?? Data()
    }

    nonisolated func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}
