import ACP
import SwiftUI
import UISupport

/// A tool call in the transcript viewer: icon, title and permission badge, then the raw input in full.
/// A Hercules tool's title is its ``HerculesToolReading``, with the raw tool name as its tooltip; any
/// other call's is its ACP title.
struct ToolCallDetail: View {
    let call: TranscriptToolCall

    var body: some View {
        let reading = call.herculesReading
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .top, spacing: 6) {
                Image(systemName: ToolCallLine.symbolName(for: call, reading: reading))
                    .foregroundStyle(.secondary)
                Text(reading?.text ?? call.row.title)
                    .fontWeight(.semibold)
                    .textSelection(.enabled)
                    .help(reading == nil ? "" : call.row.title)
                Spacer(minLength: 0)
                if let permission = call.row.permissionValue {
                    PermissionBadge(permission: permission)
                }
            }
            .font(ChatTheme.secondaryFont)
            if let rawInput = call.row.rawInput, !rawInput.isEmpty {
                MonospacedBlock(text: rawInput)
            }
        }
    }
}

/// A tool call in the live Chat: icon and ``TranscriptToolCall/lineText`` on one line,
/// middle-truncated, with the full text as a tooltip, and the call's ``PermissionBadge`` trailing.
struct ToolCallLine: View {
    let call: TranscriptToolCall

    var body: some View {
        let reading = call.herculesReading
        let text = call.lineText(reading: reading)
        HStack(spacing: 6) {
            Image(systemName: Self.symbolName(for: call, reading: reading))
            Text(Self.singleLine(text))
                .lineLimit(1)
                .truncationMode(.middle)
                .help(text)
            Spacer(minLength: 0)
            permissionBadge
        }
        .font(ChatTheme.secondaryFont)
        .foregroundStyle(.secondary)
    }

    /// The call's permission badge; `nil` when the agent never asked.
    var permissionBadge: PermissionBadge? { call.row.permissionValue.map(PermissionBadge.init) }

    /// The SF Symbol for `call`: its ``HerculesToolReading``'s when it has one, otherwise its kind's.
    static func symbolName(for call: TranscriptToolCall) -> String {
        symbolName(for: call, reading: call.herculesReading)
    }

    /// The SF Symbol for `call`, given its ``HerculesToolReading`` already built.
    static func symbolName(for call: TranscriptToolCall, reading: HerculesToolReading?) -> String {
        reading?.symbolName ?? symbolName(for: call.kind)
    }

    /// The SF Symbol for an ACP tool kind, falling back to a wrench for kinds without their own.
    static func symbolName(for kind: ToolKind?) -> String {
        switch kind {
        case .read: "doc.text"
        case .edit: "pencil"
        case .execute: "terminal"
        case .search: "magnifyingglass"
        case .fetch: "globe"
        default: "wrench.and.screwdriver"
        }
    }

    /// `text` with its line breaks folded to spaces, so a multi-line command still reads as one line.
    static func singleLine(_ text: String) -> String {
        text.split(whereSeparator: \.isNewline).joined(separator: " ")
    }
}


/// A tool call's text output in the transcript viewer, in full.
struct ToolResultRow: View {
    let text: String

    var body: some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: "arrow.turn.down.right")
                .font(ChatTheme.secondaryFont)
                .foregroundStyle(.secondary)
            MonospacedBlock(text: text)
        }
        .padding(.leading, 8)
    }
}

/// Selectable monospaced text in a subtle background block, uncapped.
private struct MonospacedBlock: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: ChatTheme.secondarySize, design: .monospaced))
            .foregroundStyle(.secondary)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Color(.controlBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 8))
    }
}

#if DEBUG

#Preview("ToolCallDetail") {
    VStack(spacing: 10) {
        ToolCallDetail(call: PreviewData.shared.toolCall(nil))
        Divider()
        ToolCallDetail(call: PreviewData.shared.toolCall(.read))
        Divider()
        ToolCallDetail(call: PreviewData.shared.toolCall(.search))
        Divider()
        ToolCallDetail(call: PreviewData.shared.toolCall(.execute))
        Divider()
        ToolCallDetail(call: PreviewData.shared.toolCall(.edit))
        Divider()
        ToolCallDetail(call: PreviewData.shared.toolCall(.delete))
        Divider()
        ToolCallDetail(call: PreviewData.shared.toolCall(.fetch))
    }
    .padding()
}

#Preview("Hercules tools — compact") {
    VStack(alignment: .leading, spacing: 8) {
        ForEach(PreviewData.shared.herculesToolCalls, id: \.row.id) { call in
            ToolCallLine(call: call)
        }
    }
    .padding()
    .frame(width: 520)
}

#Preview("Hercules tools — detail") {
    ScrollView {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(PreviewData.shared.herculesToolCalls, id: \.row.id) { call in
                ToolCallDetail(call: call)
                if !call.output.isEmpty {
                    ToolResultRow(text: call.output)
                }
                Divider()
            }
        }
        .padding()
    }
    .frame(width: 520, height: 760)
}

#Preview("ToolResultRow") {
    ToolResultRow(text: "The quick brown fox jumps over the lazy dog.")
        .padding()
}

#endif
