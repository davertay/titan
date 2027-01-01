import ACP
import Foundation
import Skills
import Store
import Testing

@testable import Agent

/// What a Turn's prompt carries ahead of the user's text (ADR 0013): the house rules, the switched-on
/// tools and the active Skill on a Session's first Turn, and on a later one a note only when the tools or
/// the Skill changed.
@Suite("The Turn preamble")
struct TurnPreambleTests {
    private static let grill = loadSkill(.grillMe)
    private static let carve = loadSkill(.toIssues)
    private static let summary = URL(fileURLWithPath: "/wf/phases/design/summary.md")

    // MARK: The first Turn

    @Test func theFirstTurnCarriesTheHouseRulesTheSwitchedOnToolsAndTheSkill() throws {
        let setup = TurnSetup(switchedOn: .writeArtifact(Self.summary), askUser: true, skill: Self.grill.fileUrl)

        let preamble = try #require(try TurnPreamble.text(for: setup, after: nil))

        #expect(preamble.hasPrefix(try Self.houseRules()))
        let tools = try #require(Self.section("# Tools switched on for this turn", of: preamble))
        #expect(tools.contains("`write_artifact`"))
        #expect(tools.contains("`ask_user`"))
        #expect(!tools.contains("`create_issue`"))
        #expect(preamble.contains("# Your Skill: grill-me"))
        #expect(preamble.contains(Self.grill.folderUrl.path))
        #expect(preamble.hasSuffix(try Self.text(of: Self.grill)))
    }

    @Test func aFirstTurnWithNothingSwitchedOnSaysSo() throws {
        let setup = TurnSetup(switchedOn: nil, askUser: false, skill: Self.grill.fileUrl)

        let preamble = try #require(try TurnPreamble.text(for: setup, after: nil))

        let tools = try #require(Self.section("# Tools switched on for this turn", of: preamble))
        #expect(tools.contains("None: `create_issue`, `write_artifact` and `ask_user` are all switched off."))
    }

    @Test func aFirstTurnWithoutASkillSaysSo() throws {
        let setup = TurnSetup(switchedOn: nil, askUser: true, skill: nil)

        let preamble = try #require(try TurnPreamble.text(for: setup, after: nil))

        #expect(preamble.hasPrefix(try Self.houseRules()))
        #expect(preamble.contains("no Skill is active"))
    }

    // MARK: Later Turns

    @Test func aLaterTurnWithNoChangeCarriesNoNote() throws {
        let setup = TurnSetup(switchedOn: nil, askUser: true, skill: Self.grill.fileUrl)

        #expect(try TurnPreamble.text(for: setup, after: setup) == nil)
    }

    /// A `write_artifact` switch carries a path, but the tool is the same whatever its path.
    @Test func aLaterTurnReadFromItsPredecessorsRowWithNoChangeCarriesNoNote() throws {
        let row = TurnRow(
            id: UUID(), sessionID: UUID(), switchedOnTool: HerculesMCP.writeArtifactToolName,
            artifactPath: Self.summary.path, askUserSwitchedOn: true, skillPath: Self.grill.fileUrl.path,
            createdAt: .distantPast, updatedAt: .distantPast
        )
        let prd = URL(fileURLWithPath: "/wf/phases/prd/prd.md")
        let setup = TurnSetup(switchedOn: .writeArtifact(prd), askUser: true, skill: Self.grill.fileUrl)

        #expect(try TurnPreamble.text(for: setup, after: TurnSetup(row)) == nil)
    }

    @Test func aLaterTurnWhoseToolsChangedCarriesANoteSayingWhich() throws {
        let previous = TurnSetup(switchedOn: nil, askUser: true, skill: Self.grill.fileUrl)
        let setup = TurnSetup(switchedOn: .createIssue, askUser: false, skill: Self.grill.fileUrl)

        let note = try #require(try TurnPreamble.text(for: setup, after: previous))

        #expect(note.contains("`create_issue` is now switched on"))
        #expect(note.contains("`ask_user` is now switched off"))
        // Only what changed: neither the house rules nor the unchanged Skill come again.
        #expect(!note.contains(try Self.houseRules()))
        #expect(!note.contains("Skill"))
    }

    @Test func aLaterTurnWhoseSkillChangedCarriesANoteWithTheNewSkill() throws {
        let previous = TurnSetup(switchedOn: nil, askUser: true, skill: Self.grill.fileUrl)
        let setup = TurnSetup(switchedOn: nil, askUser: true, skill: Self.carve.fileUrl)

        let note = try #require(try TurnPreamble.text(for: setup, after: previous))

        #expect(note.contains("Your Skill is now to-issues, in place of grill-me"))
        #expect(note.contains(Self.carve.folderUrl.path))
        #expect(note.hasSuffix(try Self.text(of: Self.carve)))
        #expect(!note.contains("is now switched"))
        #expect(!note.contains(try Self.houseRules()))
    }

    @Test func aLaterTurnThatDropsTheSkillSaysSo() throws {
        let previous = TurnSetup(switchedOn: nil, askUser: false, skill: Self.grill.fileUrl)
        let setup = TurnSetup(switchedOn: nil, askUser: false, skill: nil)

        let note = try #require(try TurnPreamble.text(for: setup, after: previous))

        #expect(note.contains("You no longer have a Skill: grill-me no longer applies."))
    }

    // MARK: The prompt

    /// The preamble is its own block ahead of the user's text, which goes as typed.
    @Test func thePreambleLeadsThePromptAsItsOwnBlock() {
        let blocks = LiveAgentClient.promptContent("Build it", preamble: "Rules.", inputs: nil)

        #expect(blocks == [.text(TextContent(text: "Rules.")), .text(TextContent(text: "Build it"))])
        #expect(LiveAgentClient.promptContent("Build it", preamble: nil, inputs: nil) == [.text(TextContent(text: "Build it"))])
    }

    /// Every Skill's folder sits in the one extra directory, so a Turn can switch Skills mid-Session.
    @Test func theFolderOfEverySkillIsAmongTheExtraDirectories() {
        let root = URL(fileURLWithPath: "/wf")
        let added = URL(fileURLWithPath: "/added")
        let directories = LiveAgentClient.additionalDirectories(
            inputs: InputBundle(root: root, relativePaths: []), addDirs: [added]
        )

        #expect(directories == [root, added, skillsFolder])
        #expect(Self.grill.folderUrl.deletingLastPathComponent().standardizedFileURL == skillsFolder.standardizedFileURL)
        #expect(Self.carve.folderUrl.deletingLastPathComponent().standardizedFileURL == skillsFolder.standardizedFileURL)
    }

    // MARK: The house rules

    /// The document ships in the bundle. A missing one would leave every Session unsteered, which is the
    /// failure the document exists to prevent.
    @Test func theHouseRulesAreBundledAndReadable() throws {
        #expect(FileManager.default.fileExists(atPath: TurnPreamble.houseRules.path))
        #expect(!(try Self.houseRules().isEmpty))
    }

    /// The model reaches a tool by its name, and the names it is told are the ones the servers it arrives
    /// with actually serve and are named, rather than copies that can drift from them.
    @Test func theHouseRulesNameTheToolsTheServersServe() throws {
        let sessionID = Session.ID(rawValue: UUID())
        let tools = MCPServer.herculesTools(
            command: "/path/to/Hercules", databasePath: "/tmp/wf/workflow.sqlite", workflowID: UUID(),
            sessionID: sessionID.rawValue, kind: .design,
            channelDirectory: QuestionChannel.directory(forSession: sessionID)
        )
        let rules = try Self.houseRules()

        let served = [
            HerculesMCP.askUserToolName, HerculesMCP.loadSkillToolName,
            HerculesMCP.createIssueToolName, HerculesMCP.writeArtifactToolName,
        ]
        for tool in served {
            #expect(rules.contains("`\(tool)`"))
        }
        #expect(rules.contains("`\(tools.name)`"))
        // Claude Code's name for the tool the "ask no other way" rule depends on the agent recognising.
        #expect(rules.contains("`mcp__\(tools.name)__\(HerculesMCP.askUserToolName)`"))
    }

    // MARK: Helpers

    private static func houseRules() throws -> String {
        try String(contentsOf: TurnPreamble.houseRules, encoding: .utf8)
    }

    private static func text(of skill: SkillResource) throws -> String {
        try String(contentsOf: skill.fileUrl, encoding: .utf8)
    }

    /// The text of the preamble's section headed `heading`, up to the next top-level heading.
    private static func section(_ heading: String, of preamble: String) -> String? {
        guard let start = preamble.range(of: heading + "\n") else { return nil }
        let rest = preamble[start.upperBound...]
        let end = rest.range(of: "\n# ")?.lowerBound ?? rest.endIndex
        return String(rest[..<end])
    }
}
