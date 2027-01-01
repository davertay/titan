import Store
import SwiftUI

/// How Hercules answered the agent's permission request for a tool call, at the trailing edge of the
/// call's line: a small green check for allowed; a red slashed circle and the word "Denied" for refused,
/// the one verdict that must jump out. A call the agent never asked about has no badge.
struct PermissionBadge: View {
    let permission: ToolCallPermission

    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: symbolName)
            if let label { Text(label) }
        }
        .foregroundStyle(tint)
        .help(help)
    }

    var symbolName: String {
        switch permission {
        case .allowed: "checkmark"
        case .refused: "nosign"
        }
    }

    /// The word beside the symbol; only a refusal has one.
    var label: String? {
        switch permission {
        case .allowed: nil
        case .refused: "Denied"
        }
    }

    var tint: Color {
        switch permission {
        case .allowed: .green
        case .refused: .red
        }
    }

    /// The tooltip naming the verdict.
    var help: String {
        switch permission {
        case .allowed: "Permission allowed"
        case .refused: "Permission denied"
        }
    }
}

#if DEBUG

#Preview("Allowed") {
    PermissionBadge(permission: .allowed)
        .padding()
}

#Preview("Refused") {
    PermissionBadge(permission: .refused)
        .padding()
}

#endif
