import SwiftUI

/// M2.6 Tier 1 — the transient anchored quick-look popover (plan Task 21
/// Step 2c). Compact summary AT the node: id/type/label, 2–4 key document
/// fields, the wire degree, and exactly ONE navigation affordance —
/// "Open in Inspector" — which escalates to the docked surface (Tier 2) or
/// the active panel (Tier 3).
///
/// THE ANCHOR-DIVERGENCE RULE: the popover NEVER hosts drill-down. FR-2's
/// unbounded navigation must never leave the popover's arrow pointing at a
/// node the content no longer describes — anything beyond this summary
/// escalates (`GraphModel.escalateFromQuickLook`), the popover dismisses,
/// and the study surface carries the navigation from there.
///
/// Liquid Glass note (spec §6.1): a standard popover picks up the system
/// material automatically — no custom backgrounds, no material overrides.
struct QuickLookPopover: View {
    let model: GraphModel
    let nodeID: String

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            identity
            Divider()
            content
            Divider()
            escalateButton
        }
        .padding(16)
        .frame(minWidth: 240, idealWidth: 260, alignment: .leading)
        // The evidence pair's other half: the popover content's global rect
        // (QuickLookPopover lives in the popover's own window, so this is
        // its ON-SCREEN position) — grep against `quicklook.anchor` to see
        // the popover spawn AT the node, not from the top of the window.
        .modifier(TraceFrame(id: "quicklook.popover"))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("quicklook.popover")
    }

    // MARK: - Identity (always rendered from the payload — instant)

    private var identity: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .font(.headline)
                .lineLimit(2)
            Text(typeLine)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(nodeID)
                .font(.system(.caption2, design: .monospaced))
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
                .lineLimit(1)
        }
    }

    private var label: String {
        model.payload?.nodes.first { $0.id == nodeID }?.label ?? nodeID
    }

    private var typeLine: String {
        let type = model.payload?.nodes.first { $0.id == nodeID }?.type.rawValue ?? "—"
        return "\(type) · degree \(model.degree(of: nodeID))"
    }

    // MARK: - Key fields (the fetched /doc, 2–4 rows)

    @ViewBuilder
    private var content: some View {
        if model.quickLookLoadFailed {
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.triangle")
                    .foregroundStyle(.secondary)
                Text("Couldn't load the document summary.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
            .accessibilityLabel("Document summary unavailable")
        } else if let document = model.quickLookDocument {
            let fields = QuickLookFields.fields(in: document)
            if fields.isEmpty {
                Text("No key fields on this document.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(fields) { field in
                        LabeledContent(field.title) {
                            Text(field.value)
                                .font(.caption)
                                .multilineTextAlignment(.trailing)
                                .lineLimit(2)
                        }
                        .font(.caption)
                    }
                }
            }
        } else {
            HStack(spacing: 6) {
                ProgressView()
                    .controlSize(.small)
                Text("Loading summary…")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .accessibilityLabel("Loading document summary")
        }
    }

    // MARK: - The ONE escalation (anchor-divergence rule)

    private var escalateButton: some View {
        Button {
            model.escalateFromQuickLook()
        } label: {
            Label("Open in Inspector", systemImage: "sidebar.trailing")
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.small)
        .accessibilityIdentifier("quicklook.openInInspector")
        .help("Open the full document in the inspector")
    }
}

/// The popover's 2–4 key document fields, in display order (pure value —
/// unit-tested). Telemetry-owned keys (FR-21) stay inspector-only; this is
/// the SUMMARY tier, so only the fields that identify and characterize the
/// document at a glance.
enum QuickLookFields {
    struct Field: Identifiable, Hashable, Sendable {
        let key: String
        let title: String
        let value: String
        var id: String { key }
    }

    /// First available of Summary/Statement, then Kind, Status, and the
    /// temporal anchor (At for Activity/Knowledge, Started for the rest) —
    /// capped at 4 rows.
    static func fields(in doc: AglogDocument) -> [Field] {
        var fields: [Field] = []
        if let summary = nonEmpty(doc.summary) {
            fields.append(Field(key: "summary", title: "Summary", value: summary))
        } else if let statement = nonEmpty(doc.statement) {
            fields.append(Field(key: "summary", title: "Statement", value: statement))
        }
        if let kind = nonEmpty(doc.kind) {
            fields.append(Field(key: "kind", title: "Kind", value: kind))
        }
        if let status = nonEmpty(doc.status) {
            fields.append(Field(key: "status", title: "Status", value: status))
        }
        if let at = firstNonEmpty([doc.at, doc.startedAt]) {
            fields.append(Field(key: "at", title: doc.startedAt != nil && doc.at == nil ? "Started" : "At", value: at))
        }
        return Array(fields.prefix(4))
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let value, !value.isEmpty else { return nil }
        return value
    }

    private static func firstNonEmpty(_ values: [String?]) -> String? {
        values.compactMap { nonEmpty($0) }.first
    }
}
