import Foundation
import Skills
import Store

/// What a Turn is set up with that the agent has to be told about: the Hercules tools switched on for it
/// and the Skill active for it (ADR 0012, ADR 0013).
struct TurnSetup {
    /// The switched tools on for the Turn: the Turn's own switch, then `ask_user`.
    var tools: [SwitchedTool]
    /// The active Skill's `SKILL.md`, or `nil` when none is.
    var skill: URL?

    init(switchedOn tool: TurnTool?, askUser: Bool, skill: URL?) {
        tools = [tool.map(SwitchedTool.init), askUser ? .askUser : nil].compactMap { $0 }
        self.skill = skill
    }

    /// The setup a recorded Turn ran with.
    init(_ row: TurnRow) {
        self.init(
            switchedOn: row.switchedOn,
            askUser: row.askUserSwitchedOn,
            skill: row.skillPath.map { URL(fileURLWithPath: $0) }
        )
    }
}

/// A Hercules tool a Turn can switch on (ADR 0012): the Turn's own ``TurnTool``, or `ask_user`, which has a
/// switch of its own. A `write_artifact` switch is the same tool whatever path it carries.
enum SwitchedTool: CaseIterable {
    case createIssue
    case writeArtifact
    case askUser

    init(_ tool: TurnTool) {
        switch tool {
        case .createIssue: self = .createIssue
        case .writeArtifact: self = .writeArtifact
        }
    }

    /// The tool's MCP name.
    var name: String {
        switch self {
        case .createIssue: HerculesMCP.createIssueToolName
        case .writeArtifact: HerculesMCP.writeArtifactToolName
        case .askUser: HerculesMCP.askUserToolName
        }
    }
}

/// What a Turn's prompt carries ahead of the user's text (ADR 0013). An ACP agent has no appended system
/// prompt, so a Session's first Turn carries the house rules, the tools switched on for it and the active
/// Skill; a later Turn carries a short note only when its tools or its Skill changed since the Turn
/// before, saying what changed, and nothing at all when neither did.
enum TurnPreamble {
    /// The bundled house rules. A missing document is a broken build rather than a condition to handle —
    /// the same call the Skills make about theirs.
    static let houseRules: URL = {
        let url = Bundle.module.url(
            forResource: "house-rules",
            withExtension: "md",
            subdirectory: "Resources"
        )
        guard let url else {
            preconditionFailure("Missing the house-rules document")
        }
        return url
    }()

    /// The text that goes ahead of a Turn set up with `setup`: the full preamble when there is no
    /// `previous` Turn, a note when the tools or the Skill changed since `previous`, and `nil` otherwise.
    /// Throws `AgentError.inputUnreadable` when the Skill it has to deliver can't be read.
    static func text(for setup: TurnSetup, after previous: TurnSetup?) throws -> String? {
        guard let previous else { return try firstTurn(setup) }
        return try changeNote(for: setup, since: previous)
    }

    private static func firstTurn(_ setup: TurnSetup) throws -> String {
        var sections = [try read(houseRules), toolsSection(setup.tools)]
        if let skill = setup.skill {
            sections.append(try skillSection(skill))
        } else {
            sections.append("# Your Skill\n\nNone: no Skill is active for this session.")
        }
        return sections.joined(separator: "\n\n")
    }

    private static func toolsSection(_ tools: [SwitchedTool]) -> String {
        let list = tools.isEmpty
            ? "None: \(allSwitchedTools) are all switched off."
            : tools.map { "- `\($0.name)` — \(purpose(of: $0))." }.joined(separator: "\n")
        return "# Tools switched on for this turn\n\n\(list)"
    }

    /// Every switched tool's name, as a list in prose: "`a`, `b` and `c`".
    private static var allSwitchedTools: String {
        let names = SwitchedTool.allCases.map { "`\($0.name)`" }
        return names.dropLast().joined(separator: ", ") + " and " + names[names.count - 1]
    }

    private static func changeNote(for setup: TurnSetup, since previous: TurnSetup) throws -> String? {
        var changes = setup.tools.filter { !previous.tools.contains($0) }
            .map { "- `\($0.name)` is now switched on — \(purpose(of: $0))." }
        changes += previous.tools.filter { !setup.tools.contains($0) }
            .map { "- `\($0.name)` is now switched off." }

        let skillChanged = setup.skill?.path != previous.skill?.path
        if skillChanged {
            switch (previous.skill, setup.skill) {
            case (let old?, let new?):
                changes.append("- Your Skill is now \(name(of: new)), in place of \(name(of: old)). It follows in full.")
            case (nil, let new?):
                changes.append("- Your Skill is now \(name(of: new)). It follows in full.")
            case (let old?, nil):
                changes.append("- You no longer have a Skill: \(name(of: old)) no longer applies.")
            case (nil, nil):
                break
            }
        }
        guard !changes.isEmpty else { return nil }

        var note = "# Note from Hercules: changed since the last turn\n\n" + changes.joined(separator: "\n")
        if skillChanged, let skill = setup.skill {
            note += try "\n\n" + skillSection(skill)
        }
        return note
    }

    private static func skillSection(_ skill: URL) throws -> String {
        let text = try read(skill)
        let resource = SkillResource(fileUrl: skill)
        return """
        # Your Skill: \(resource.name)

        Follow this Skill until Hercules tells you it has changed. Its folder, \
        `\(resource.folderUrl.path)`, holds the files and scripts it refers to. Call \
        `\(HerculesMCP.loadSkillToolName)` to read it again at any time.

        \(text)
        """
    }

    private static func name(of skill: URL) -> String {
        SkillResource(fileUrl: skill).name
    }

    private static func purpose(of tool: SwitchedTool) -> String {
        switch tool {
        case .createIssue: "create the Workflow's Issues, one call per Issue"
        case .writeArtifact: "save this Phase's document; Hercules decides where it goes"
        case .askUser: "put a question to the user and wait for their answer"
        }
    }

    private static func read(_ url: URL) throws -> String {
        do {
            return try String(contentsOf: url, encoding: .utf8)
        } catch {
            throw AgentError.inputUnreadable(url, underlying: error)
        }
    }
}
