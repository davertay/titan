import SwiftUI

/// A failure's message, with the output that explains it — an agent's stderr tail, say — when there is one.
struct FailureMessage: View {
    private let message: Text
    private let detail: String?

    /// A failure whose message is shown as written.
    init(message: String, detail: String? = nil) {
        self.init(message: Text(message), detail: detail)
    }

    /// A failure whose message is markdown, so the commands it names show as code.
    init(markdown: LocalizedStringKey, detail: String? = nil) {
        self.init(message: Text(markdown), detail: detail)
    }

    private init(message: Text, detail: String?) {
        self.message = message
        self.detail = detail
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label {
                message
            } icon: {
                Image(systemName: "exclamationmark.triangle.fill")
            }
            .foregroundStyle(.red)
            .font(.callout)
            if let detail, !detail.isEmpty {
                ScrollView {
                    Text(detail)
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 120)
                .padding(6)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
            }
        }
    }
}
