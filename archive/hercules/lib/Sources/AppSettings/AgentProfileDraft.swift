import Agent
import Foundation

/// The editable copy of an Agent profile, committed to it on Save. Blank argument and environment rows
/// are dropped when committed, so a half-typed row never reaches the profile.
struct AgentProfileDraft: Identifiable, Equatable, Sendable {
    /// The profile it edits, or the new profile's ID.
    let id: AgentProfile.ID
    let isNew: Bool
    var name: String
    var command: String
    var arguments: [Argument]
    var environment: [Variable]
    var loginHint: String

    struct Argument: Identifiable, Equatable, Sendable {
        let id = UUID()
        var value: String

        init(value: String = "") {
            self.value = value
        }
    }

    struct Variable: Identifiable, Equatable, Sendable {
        let id = UUID()
        var name: String
        var value: String

        init(name: String = "", value: String = "") {
            self.name = name
            self.value = value
        }
    }

    /// A blank new profile.
    init() {
        id = UUID()
        isNew = true
        name = ""
        command = ""
        arguments = []
        environment = []
        loginHint = ""
    }

    init(_ profile: AgentProfile) {
        id = profile.id
        isNew = false
        name = profile.name
        command = profile.command
        arguments = profile.arguments.map { Argument(value: $0) }
        environment = profile.environment.sorted { $0.key < $1.key }.map { Variable(name: $0.key, value: $0.value) }
        loginHint = profile.loginHint ?? ""
    }

    /// A profile needs a name and a command.
    var canCommit: Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func apply(to profile: inout AgentProfile) {
        profile.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        profile.command = command.trimmingCharacters(in: .whitespacesAndNewlines)
        profile.arguments = arguments.map(\.value).filter { !$0.isEmpty }
        profile.environment = environment
            .map { ($0.name.trimmingCharacters(in: .whitespacesAndNewlines), $0.value) }
            .filter { !$0.0.isEmpty }
            .reduce(into: [:]) { $0[$1.0] = $1.1 }
        let hint = loginHint.trimmingCharacters(in: .whitespacesAndNewlines)
        profile.loginHint = hint.isEmpty ? nil : hint
    }
}
