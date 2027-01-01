import Dependencies
import ACP
import Foundation
import Store
import Testing

@testable import Agent

@Suite("AppConfig")
struct AppConfigTests {
    private func tempFile() -> URL {
        FileManager.default.temporaryDirectory
            .appending(component: UUID().uuidString)
            .appending(component: "config.json")
    }

    @Test func roundTripsThroughEncodeDecode() throws {
        var codex = AgentProfile.codexACP
        codex.recordConnect(of: codex.launch, result: .passed(models: .empty))
        let config = AppConfig(
            agentProfiles: [codex, .openCode],
            usesAllPhasesAgentChoice: false,
            phaseAgentChoices: [.execute: .init(profile: codex.id, model: "gpt-5.5", effort: "high", fastMode: "on")],
            gitHubCLIPath: "~/bin/gh"
        )
        let data = try JSONEncoder().encode(config)
        let decoded = try JSONDecoder().decode(AppConfig.self, from: data)
        #expect(decoded == config)
    }

    @Test func loadOfMissingFileYieldsDefaults() {
        let config = AppConfig.load(from: tempFile())
        #expect(config == AppConfig())
    }

    @Test func loadOfEmptyFileYieldsDefaults() throws {
        let url = tempFile()
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data().write(to: url)
        #expect(AppConfig.load(from: url) == AppConfig())
    }

    @Test func loadOfMalformedFileYieldsDefaults() throws {
        let url = tempFile()
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data("not json {".utf8).write(to: url)
        #expect(AppConfig.load(from: url) == AppConfig())
    }

    @Test func saveCreatesDirectoryAndRoundTrips() throws {
        let url = tempFile()
        let config = AppConfig(agentProfiles: [.openCode])
        try config.save(to: url)
        #expect(FileManager.default.fileExists(atPath: url.path))
        #expect(AppConfig.load(from: url) == config)
    }

    @Test func saveProducesPrettyKeyOrderedJSON() throws {
        let url = tempFile()
        let profileID = try #require(UUID(uuidString: "00000000-0000-0000-0000-000000000001"))
        let config = AppConfig(
            agentProfiles: [
                AgentProfile(
                    id: profileID,
                    name: "OpenCode",
                    command: "opencode",
                    arguments: ["acp"],
                    environment: ["OPENCODE_LOG": "debug"],
                    connection: .disconnected(.notLoggedIn)
                ),
            ],
            usesAllPhasesAgentChoice: false,
            phaseAgentChoices: [.execute: .init(profile: profileID, model: "opus")]
        )
        try config.save(to: url)
        let json = try String(contentsOf: url, encoding: .utf8)
        let expected = """
        {
          "agentProfiles" : [
            {
              "arguments" : [
                "acp"
              ],
              "command" : "opencode",
              "disconnectReason" : "notLoggedIn",
              "environment" : {
                "OPENCODE_LOG" : "debug"
              },
              "id" : "00000000-0000-0000-0000-000000000001",
              "isConnected" : false,
              "name" : "OpenCode"
            }
          ],
          "phaseAgentChoices" : {
            "execute" : {
              "model" : "opus",
              "profile" : "00000000-0000-0000-0000-000000000001"
            }
          },
          "usesAllPhasesAgentChoice" : false
        }
        """
        #expect(json == expected)
    }

    // MARK: Agent profiles

    @Test func aConfigWithoutProfilesStartsWithTheReadyMadeOnesDisconnected() throws {
        let decoded = try JSONDecoder().decode(AppConfig.self, from: Data("{}".utf8))
        #expect(decoded.agentProfiles.map(\.command) == ["claude-agent-acp", "codex-acp", "opencode", "grok"])
        #expect(decoded.agentProfiles.allSatisfy { $0.connection == .disconnected(nil) })
        #expect(decoded.agentProfiles.allSatisfy { $0.loginHint != nil })
        #expect(decoded.phaseAgentChoices.isEmpty)
        #expect(decoded.usesAllPhasesAgentChoice)
        #expect(decoded.allPhasesAgentChoice == .init())
    }

    @Test func theReadyMadeGrokProfileRunsGrokAgentStdioWithoutUpdating() throws {
        let decoded = try JSONDecoder().decode(AppConfig.self, from: Data("{}".utf8))
        let grok = try #require(decoded.agentProfiles.last)
        #expect(grok.id == UUID(uuidString: "A6E0C1A0-5C1D-4E0A-9C6B-000000000004"))
        #expect(grok.name == "Grok")
        #expect(grok.launch == AgentLaunch(command: "grok", arguments: ["agent", "stdio"], environment: ["GROK_DISABLE_AUTOUPDATER": "1"]))
        #expect(grok.loginHint == "Log in with Grok: run `grok login`.")
        #expect(grok.connection == .disconnected(nil))
    }

    @Test func deletedReadyMadeProfilesStayDeleted() throws {
        let decoded = try JSONDecoder().decode(AppConfig.self, from: Data(#"{ "agentProfiles": [] }"#.utf8))
        #expect(decoded.agentProfiles.isEmpty)
    }

    @Test func aConfigWithProfilesGetsNoNewReadyMadeOnes() throws {
        let url = tempFile()
        try AppConfig(agentProfiles: [.claudeAgentACP, .codexACP, .openCode]).save(to: url)
        #expect(AppConfig.load(from: url).agentProfiles == [.claudeAgentACP, .codexACP, .openCode])
    }

    @Test func aProfileThatDoesntDecodeIsDroppedAndTheRestKept() throws {
        let url = tempFile()
        let custom = AgentProfile(name: "Local", command: "~/bin/my-agent")
        let config = AppConfig(agentProfiles: [custom], usesAllPhasesAgentChoice: false, phaseAgentChoices: [.design: .init(profile: custom.id)])
        try config.save(to: url)
        // Hand-edited: a second profile missing its `command`.
        var json = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        var profiles = try #require(json["agentProfiles"] as? [[String: Any]])
        profiles.append(["id": UUID().uuidString, "name": "Broken"])
        json["agentProfiles"] = profiles
        try JSONSerialization.data(withJSONObject: json).write(to: url)

        #expect(AppConfig.load(from: url) == config)
    }

    @Test func profilesAndPhaseChoicesPersistAcrossLaunches() throws {
        let url = tempFile()
        var codex = AgentProfile.codexACP
        codex.recordConnect(of: codex.launch, result: .passed(models: .empty))
        let custom = AgentProfile(
            name: "Local",
            command: "~/bin/my-agent",
            arguments: ["--acp", "--quiet"],
            environment: ["MY_AGENT_HOME": "/tmp/agent"]
        )
        let config = AppConfig(
            agentProfiles: [codex, custom],
            usesAllPhasesAgentChoice: false,
            phaseAgentChoices: [.design: .init(profile: codex.id), .validate: .init(profile: codex.id)]
        )
        try config.save(to: url)

        let loaded = AppConfig.load(from: url)
        #expect(loaded == config)
        #expect(loaded.agentProfiles.map(\.isConnected) == [true, false])
    }

    @Test func aPhaseRunsOnlyWithAConnectedProfile() throws {
        var connected = AgentProfile.openCode
        connected.recordConnect(of: connected.launch, result: .passed(models: .empty))
        let disconnected = AgentProfile.claudeAgentACP
        let config = AppConfig(
            agentProfiles: [connected, disconnected],
            usesAllPhasesAgentChoice: false,
            phaseAgentChoices: [
                .design: .init(profile: connected.id),
                .execute: .init(profile: disconnected.id),
                .validate: .init(profile: UUID()),
                .allocate: .init(model: "opus"),
            ]
        )

        #expect(try config.agentProfile(for: .design) == connected)
        expectThrows(.agentProfileDisconnected(name: disconnected.name)) { try config.agentProfile(for: .execute) }
        expectThrows(.agentNotConfigured(phase: .validate)) { try config.agentProfile(for: .validate) }
        expectThrows(.agentNotConfigured(phase: .allocate)) { try config.agentProfile(for: .allocate) }
    }

    @Test func aSessionReconnectsOnlyWithItsConnectedProfile() throws {
        var connected = AgentProfile.openCode
        connected.recordConnect(of: connected.launch, result: .passed(models: .empty))
        let disconnected = AgentProfile.claudeAgentACP
        let deleted = UUID()
        let config = AppConfig(agentProfiles: [connected, disconnected])

        #expect(try config.agentProfile(recorded: connected.id) == connected)
        expectThrows(.agentProfileDisconnected(name: disconnected.name)) { try config.agentProfile(recorded: disconnected.id) }
        expectThrows(.agentProfileDeleted(id: deleted)) { try config.agentProfile(recorded: deleted) }
    }

    @Test func changingHowAProfileStartsDisconnectsIt() {
        var profile = AgentProfile.openCode
        profile.recordConnect(of: profile.launch, result: .passed(models: .empty))

        profile.name = "OpenCode (work)"
        profile.loginHint = "Run `opencode auth login --work`."
        #expect(profile.isConnected)

        for edit: (inout AgentProfile) -> Void in [
            { $0.command = "/opt/homebrew/bin/opencode" },
            { $0.arguments = ["acp", "--print-logs"] },
            { $0.environment = ["OPENCODE_LOG": "debug"] },
        ] {
            var edited = profile
            edit(&edited)
            #expect(edited.connection == .disconnected(nil))
        }
    }

    // MARK: Models

    private let models = ConfigChoices(
        choices: [
            .init(value: "opus", name: "Opus 5.5"),
            .init(value: "claude-fable-5-1[1m]", name: "Fable 5.1", description: "Requires usage credits"),
        ],
        defaultValue: "opus"
    )

    private let modelOptions: PerModelOptions = {
        let effort = ConfigChoices(choices: [.init(value: "low", name: "Low"), .init(value: "high", name: "High")], defaultValue: "high")
        let fastMode = ConfigChoices(choices: [.init(value: "on", name: "On"), .init(value: "off", name: "Off")], defaultValue: "off")
        return PerModelOptions(
            agentDefault: ModelOptions(effort: effort, fastMode: fastMode),
            models: ["opus": ModelOptions(effort: effort, fastMode: fastMode), "claude-fable-5-1[1m]": ModelOptions()]
        )
    }()

    @Test func aConnectSavesTheModelsAndOptionsItFoundAndTheySurviveSavingAndLoading() throws {
        let url = tempFile()
        var claude = AgentProfile.claudeAgentACP
        claude.recordConnect(of: claude.launch, result: .passed(models: models, modelOptions: modelOptions))
        var codex = AgentProfile.codexACP
        codex.recordConnect(of: codex.launch, result: .passed(models: .empty))
        try AppConfig(agentProfiles: [claude, codex, .openCode]).save(to: url)

        let loaded = AppConfig.load(from: url)
        #expect(loaded.agentProfiles.map(\.models) == [models, .empty, nil])
        #expect(loaded.agentProfiles.map(\.modelOptions) == [modelOptions, .empty, nil])
    }

    @Test func aConfigSavedBeforeModelsLoadsWithEveryProfileDisconnected() throws {
        let json = """
        {
          "agentProfiles" : [
            { "id" : "A6E0C1A0-5C1D-4E0A-9C6B-000000000001", "name" : "Claude", "command" : "claude-agent-acp", "isTested" : true },
            { "id" : "00000000-0000-0000-0000-000000000001", "name" : "Local", "command" : "~/bin/my-agent" }
          ],
          "allPhasesAgentChoice" : { "profile" : "A6E0C1A0-5C1D-4E0A-9C6B-000000000001" }
        }
        """
        let decoded = try JSONDecoder().decode(AppConfig.self, from: Data(json.utf8))
        #expect(decoded.agentProfiles.map(\.name) == ["Claude", "Local"])
        // Claude was connected before Hercules looked for models, so it must connect again.
        #expect(decoded.agentProfiles.map(\.connection) == [.disconnected(nil), .disconnected(nil)])
        #expect(decoded.agentProfiles.allSatisfy { $0.models == nil && $0.modelOptions == nil })
        expectThrows(.agentProfileDisconnected(name: "Claude")) { try decoded.agentProfile(for: .design) }
    }

    @Test func aModelListThatDoesntDecodeIsDroppedAndTheProfileKeptDisconnected() throws {
        let json = """
        { "id" : "00000000-0000-0000-0000-000000000001", "name" : "Local", "command" : "~/bin/my-agent",
          "isConnected" : true, "models" : { "choices" : "not a list" }, "modelOptions" : { "agentDefault" : {}, "models" : {} } }
        """
        let profile = try JSONDecoder().decode(AgentProfile.self, from: Data(json.utf8))
        #expect(profile.name == "Local")
        #expect(profile.connection == .disconnected(nil))
    }

    @Test func aProfileConnectedBeforePerModelOptionsLoadsDisconnected() throws {
        let json = """
        { "id" : "A6E0C1A0-5C1D-4E0A-9C6B-000000000001", "name" : "Claude", "command" : "claude-agent-acp",
          "isTested" : true, "models" : { "choices" : [ { "value" : "opus", "name" : "Opus 5.5" } ], "defaultValue" : "opus" } }
        """
        let profile = try JSONDecoder().decode(AgentProfile.self, from: Data(json.utf8))
        #expect(profile.connection == .disconnected(nil))
        #expect(profile.models == nil)
        #expect(profile.modelOptions == nil)
    }

    @Test func aProfileConnectedWithModelsAndTheirOptionsLoadsConnected() throws {
        let saved = try JSONEncoder().encode(PerModelOptions.empty)
        let json = """
        { "id" : "A6E0C1A0-5C1D-4E0A-9C6B-000000000001", "name" : "Claude", "command" : "claude-agent-acp",
          "isTested" : true, "models" : { "choices" : [ { "value" : "opus", "name" : "Opus 5.5" } ], "defaultValue" : "opus" },
          "modelOptions" : \(String(decoding: saved, as: UTF8.self)) }
        """
        let profile = try JSONDecoder().decode(AgentProfile.self, from: Data(json.utf8))
        #expect(profile.connection == .connected(
            models: ConfigChoices(choices: [.init(value: "opus", name: "Opus 5.5")], defaultValue: "opus"),
            modelOptions: .empty
        ))
    }

    @Test func perModelOptionsThatDontDecodeAreDroppedAndTheProfileKeptDisconnected() throws {
        let json = """
        { "id" : "00000000-0000-0000-0000-000000000001", "name" : "Local", "command" : "~/bin/my-agent",
          "isConnected" : true, "models" : { "choices" : [] }, "modelOptions" : { "models" : "not a map" } }
        """
        let profile = try JSONDecoder().decode(AgentProfile.self, from: Data(json.utf8))
        #expect(profile.name == "Local")
        #expect(profile.connection == .disconnected(nil))
    }

    @Test(arguments: [ProfileConnection.disconnected(nil)] + DisconnectReason.allCases.map { .disconnected($0) } + [
        .connected(models: ConfigChoices(choices: [.init(value: "opus", name: "Opus 5.5")], defaultValue: "opus"), modelOptions: .empty),
    ])
    func eachConnectionStateSurvivesSavingAndLoading(connection: ProfileConnection) throws {
        let profile = AgentProfile(name: "Local", command: "~/bin/my-agent", connection: connection)
        let loaded = try JSONDecoder().decode(AgentProfile.self, from: JSONEncoder().encode(profile))
        #expect(loaded == profile)
    }

    @Test func eachPhasesChoiceSurvivesSavingAndLoading() throws {
        let url = tempFile()
        var claude = AgentProfile.claudeAgentACP
        claude.recordConnect(of: claude.launch, result: .passed(models: models))
        let config = AppConfig(
            agentProfiles: [claude],
            usesAllPhasesAgentChoice: false,
            phaseAgentChoices: [
                .design: .init(profile: claude.id, model: "claude-fable-5-1[1m]"),
                .execute: .init(profile: claude.id, model: "opus", effort: "high", fastMode: "on"),
            ]
        )
        try config.save(to: url)

        let loaded = AppConfig.load(from: url)
        #expect(loaded == config)
        #expect(loaded.model(for: .design) == "claude-fable-5-1[1m]")
        #expect(loaded.model(for: .execute) == "opus")
        #expect(loaded.effort(for: .design) == nil)
        #expect(loaded.effort(for: .execute) == "high")
        #expect(loaded.fastMode(for: .design) == nil)
        #expect(loaded.fastMode(for: .execute) == "on")
    }

    @Test func aChoiceMissingKeysLeavesThemOnTheAgentDefault() throws {
        let json = """
        {
          "agentProfiles" : [],
          "phaseAgentChoices" : { "design" : { "profile" : "A6E0C1A0-5C1D-4E0A-9C6B-000000000001" }, "execute" : {} }
        }
        """
        let decoded = try JSONDecoder().decode(AppConfig.self, from: Data(json.utf8))
        #expect(decoded.phaseAgentChoices == [
            .design: .init(profile: AgentProfile.claudeAgentACP.id),
            .execute: .init(),
        ])
        #expect(decoded.model(for: .design) == nil)
    }

    @Test func aChoiceForAPhaseThisBuildDoesntKnowIsDropped() throws {
        let json = """
        { "agentProfiles" : [], "phaseAgentChoices" : { "design" : { "model" : "opus" }, "someday" : { "model" : "sonnet" } } }
        """
        let decoded = try JSONDecoder().decode(AppConfig.self, from: Data(json.utf8))
        #expect(decoded.phaseAgentChoices == [.design: .init(model: "opus")])
    }

    /// No migration: Hercules hasn't shipped, so the Phase choices of an older config are dropped, and
    /// the user picks again.
    @Test func theOldPerPhaseMapsAreNeitherReadNorWritten() throws {
        let url = tempFile()
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let json = """
        {
          "agentProfiles" : [],
          "phaseAgentProfiles" : { "design" : "A6E0C1A0-5C1D-4E0A-9C6B-000000000001" },
          "phaseModels" : { "design" : "opus" }
        }
        """
        try Data(json.utf8).write(to: url)

        let loaded = AppConfig.load(from: url)
        #expect(loaded.phaseAgentChoices.isEmpty)

        try loaded.save(to: url)
        let saved = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        #expect(Set(saved.keys) == ["agentProfiles", "usesAllPhasesAgentChoice", "phaseAgentChoices"])
    }

    @Test func choosingAnotherProfilePutsThePhaseBackOnTheAgentDefault() {
        let claude = AgentProfile.claudeAgentACP
        let codex = AgentProfile.codexACP
        var config = AppConfig(
            agentProfiles: [claude, codex],
            usesAllPhasesAgentChoice: false,
            phaseAgentChoices: [
                .design: .init(profile: claude.id, model: "opus", effort: "high", fastMode: "on"),
                .execute: .init(profile: claude.id, model: "opus"),
            ]
        )

        config.chooseAgentProfile(claude.id, for: .phase(.design))
        #expect(config.model(for: .design) == "opus")
        #expect(config.effort(for: .design) == "high")
        #expect(config.fastMode(for: .design) == "on")

        config.chooseAgentProfile(codex.id, for: .phase(.design))
        #expect(config.phaseAgentChoices == [
            .design: .init(profile: codex.id),
            .execute: .init(profile: claude.id, model: "opus"),
        ])

        config.chooseAgentProfile(nil, for: .phase(.execute))
        #expect(config.phaseAgentChoices == [.design: .init(profile: codex.id)])
    }

    @Test func choosingAModelKeepsThePhasesProfile() {
        let claude = AgentProfile.claudeAgentACP
        var config = AppConfig(agentProfiles: [claude], usesAllPhasesAgentChoice: false, phaseAgentChoices: [.design: .init(profile: claude.id)])

        config.chooseModel("opus", for: .phase(.design))
        #expect(config.phaseAgentChoices == [.design: .init(profile: claude.id, model: "opus")])

        config.chooseModel(nil, for: .phase(.design))
        #expect(config.phaseAgentChoices == [.design: .init(profile: claude.id)])
    }

    /// Connecting the profile found Low and High, and On and Off, on the agent's default model and on Opus,
    /// and neither option on Fable.
    @Test func choosingAModelKeepsTheEffortAndFastModeOnlyWhileTheNewModelOffersThem() {
        var claude = AgentProfile.claudeAgentACP
        claude.recordConnect(of: claude.launch, result: .passed(models: models, modelOptions: modelOptions))
        var config = AppConfig(
            agentProfiles: [claude],
            usesAllPhasesAgentChoice: false,
            phaseAgentChoices: [.design: .init(profile: claude.id, model: "opus", effort: "high", fastMode: "on")]
        )

        config.chooseModel(nil, for: .phase(.design))
        #expect(config.effort(for: .design) == "high")
        #expect(config.fastMode(for: .design) == "on")

        config.chooseModel("opus", for: .phase(.design))
        #expect(config.effort(for: .design) == "high")
        #expect(config.fastMode(for: .design) == "on")

        config.chooseModel("claude-fable-5-1[1m]", for: .phase(.design))
        #expect(config.phaseAgentChoices == [.design: .init(profile: claude.id, model: "claude-fable-5-1[1m]")])
    }

    /// Fable offers Effort but not Fast mode: each is kept or reset on its own.
    @Test func choosingAModelThatOffersTheEffortButNotFastModeResetsOnlyFastMode() {
        let effort = ConfigChoices(choices: [.init(value: "low", name: "Low"), .init(value: "high", name: "High")], defaultValue: "high")
        let fastMode = ConfigChoices(choices: [.init(value: "on", name: "On"), .init(value: "off", name: "Off")], defaultValue: "off")
        var claude = AgentProfile.claudeAgentACP
        claude.recordConnect(of: claude.launch, result: .passed(models: models, modelOptions: PerModelOptions(
            models: ["opus": ModelOptions(effort: effort, fastMode: fastMode), "claude-fable-5-1[1m]": ModelOptions(effort: effort)]
        )))
        var config = AppConfig(
            agentProfiles: [claude],
            usesAllPhasesAgentChoice: false,
            phaseAgentChoices: [.design: .init(profile: claude.id, model: "opus", effort: "high", fastMode: "on")]
        )

        config.chooseModel("claude-fable-5-1[1m]", for: .phase(.design))
        #expect(config.phaseAgentChoices == [.design: .init(profile: claude.id, model: "claude-fable-5-1[1m]", effort: "high")])
    }

    @Test func choosingAModelOfAProfileWithNoSavedOptionsResetsTheEffortAndFastMode() {
        var claude = AgentProfile.claudeAgentACP
        claude.recordConnect(of: claude.launch, result: .passed(models: models))
        var config = AppConfig(
            agentProfiles: [claude], usesAllPhasesAgentChoice: false, phaseAgentChoices: [.design: .init(profile: claude.id, effort: "high", fastMode: "on")]
        )

        config.chooseModel("opus", for: .phase(.design))
        #expect(config.phaseAgentChoices == [.design: .init(profile: claude.id, model: "opus")])
    }

    @Test func choosingAnEffortKeepsThePhasesProfileAndModel() {
        let claude = AgentProfile.claudeAgentACP
        var config = AppConfig(agentProfiles: [claude], usesAllPhasesAgentChoice: false, phaseAgentChoices: [.design: .init(profile: claude.id, model: "opus")])

        config.chooseEffort("low", for: .phase(.design))
        #expect(config.phaseAgentChoices == [.design: .init(profile: claude.id, model: "opus", effort: "low")])

        config.chooseEffort(nil, for: .phase(.design))
        #expect(config.phaseAgentChoices == [.design: .init(profile: claude.id, model: "opus")])
    }

    @Test func choosingAFastModeKeepsThePhasesProfileModelAndEffort() {
        let claude = AgentProfile.claudeAgentACP
        var config = AppConfig(
            agentProfiles: [claude], usesAllPhasesAgentChoice: false, phaseAgentChoices: [.design: .init(profile: claude.id, model: "opus", effort: "high")]
        )

        config.chooseFastMode("on", for: .phase(.design))
        #expect(config.phaseAgentChoices == [.design: .init(profile: claude.id, model: "opus", effort: "high", fastMode: "on")])

        config.chooseFastMode(nil, for: .phase(.design))
        #expect(config.phaseAgentChoices == [.design: .init(profile: claude.id, model: "opus", effort: "high")])
    }

    @Test func removingAProfileClearsThePhasesThatChoseIt() {
        let claude = AgentProfile.claudeAgentACP
        let codex = AgentProfile.codexACP
        var config = AppConfig(
            agentProfiles: [claude, codex],
            usesAllPhasesAgentChoice: false,
            phaseAgentChoices: [
                .design: .init(profile: claude.id, model: "opus", effort: "high", fastMode: "on"),
                .execute: .init(profile: codex.id, model: "gpt-5.5"),
                .validate: .init(profile: claude.id, model: "sonnet"),
            ]
        )

        config.removeAgentProfile(claude.id)

        #expect(config.agentProfiles == [codex])
        #expect(config.phaseAgentChoices == [.execute: .init(profile: codex.id, model: "gpt-5.5")])
    }

    @Test func aSessionGetsThePhasesModelEffortAndFastModeOnlyWhileThePhaseIsOnItsProfile() {
        let claude = AgentProfile.claudeAgentACP
        let codex = AgentProfile.codexACP
        let config = AppConfig(
            agentProfiles: [claude, codex],
            usesAllPhasesAgentChoice: false,
            phaseAgentChoices: [
                .design: .init(profile: claude.id, model: "opus", effort: "high", fastMode: "on"),
                .execute: .init(profile: codex.id, model: "gpt-5.5", effort: "xhigh"),
            ]
        )

        #expect(
            config.choice(for: .design, startedWith: claude.id)
                == .init(profile: claude.id, model: "opus", effort: "high", fastMode: "on")
        )
        #expect(config.choice(for: .execute, startedWith: claude.id) == .init())
        #expect(config.choice(for: .validate, startedWith: claude.id) == .init())
        #expect(config.choice(for: .design, startedWith: UUID()) == .init())
    }

    // MARK: The choice for all Phases

    @Test func aConfigWithoutTheFlagUsesTheChoiceForAllPhasesAndKeepsEachPhasesChoice() throws {
        let json = """
        {
          "agentProfiles" : [],
          "phaseAgentChoices" : { "design" : { "profile" : "A6E0C1A0-5C1D-4E0A-9C6B-000000000001", "model" : "opus" } }
        }
        """
        let decoded = try JSONDecoder().decode(AppConfig.self, from: Data(json.utf8))
        #expect(decoded.usesAllPhasesAgentChoice)
        #expect(decoded.allPhasesAgentChoice == .init())
        #expect(decoded.phaseAgentChoices == [.design: .init(profile: AgentProfile.claudeAgentACP.id, model: "opus")])
        #expect(decoded.model(for: .design) == nil)
    }

    @Test func theChoiceForAllPhasesSurvivesSavingAndLoading() throws {
        let url = tempFile()
        let config = AppConfig(
            agentProfiles: [],
            allPhasesAgentChoice: .init(profile: AgentProfile.claudeAgentACP.id, model: "opus", effort: "high", fastMode: "on"),
            phaseAgentChoices: [.execute: .init(model: "sonnet")]
        )
        try config.save(to: url)
        #expect(AppConfig.load(from: url) == config)
    }

    @Test func everyPhaseRunsWithTheChoiceForAllPhasesWhileItIsInUse() throws {
        var claude = AgentProfile.claudeAgentACP
        claude.recordConnect(of: claude.launch, result: .passed(models: models))
        var codex = AgentProfile.codexACP
        codex.recordConnect(of: codex.launch, result: .passed(models: .empty))
        let shared = PhaseAgentChoice(profile: claude.id, model: "opus", effort: "high", fastMode: "on")
        let own = PhaseAgentChoice(profile: codex.id, model: "gpt-5.5", effort: "xhigh")
        var config = AppConfig(
            agentProfiles: [claude, codex],
            allPhasesAgentChoice: shared,
            phaseAgentChoices: [.design: own, .allocate: own, .execute: own, .validate: own]
        )

        for phase in AppConfig.choosablePhases {
            #expect(try config.agentProfile(for: phase) == claude)
            #expect(config.model(for: phase) == "opus")
            #expect(config.effort(for: phase) == "high")
            #expect(config.fastMode(for: phase) == "on")
            #expect(config.choice(for: phase, startedWith: claude.id) == shared)
            #expect(config.choice(for: phase, startedWith: codex.id) == .init())
        }

        config.useAllPhasesAgentChoice(false)
        for phase in AppConfig.choosablePhases {
            #expect(try config.agentProfile(for: phase) == codex)
            #expect(config.model(for: phase) == "gpt-5.5")
            #expect(config.effort(for: phase) == "xhigh")
            #expect(config.fastMode(for: phase) == nil)
            #expect(config.choice(for: phase, startedWith: codex.id) == own)
            #expect(config.choice(for: phase, startedWith: claude.id) == .init())
        }
    }

    @Test func aPhaseWithoutAChoiceForAllPhasesIsNotConfigured() {
        let config = AppConfig(agentProfiles: [], phaseAgentChoices: [.design: .init(profile: AgentProfile.claudeAgentACP.id)])
        expectThrows(.agentNotConfigured(phase: .design)) { try config.agentProfile(for: .design) }
    }

    @Test func turningTheChoiceForAllPhasesOffGivesEachPhaseWithoutOneACopyOfIt() {
        let claude = AgentProfile.claudeAgentACP
        let codex = AgentProfile.codexACP
        let shared = PhaseAgentChoice(profile: claude.id, model: "opus", effort: "high")
        let remembered = PhaseAgentChoice(profile: codex.id, model: "gpt-5.5")
        var config = AppConfig(agentProfiles: [claude, codex], allPhasesAgentChoice: shared, phaseAgentChoices: [.execute: remembered])

        config.useAllPhasesAgentChoice(false)

        #expect(!config.usesAllPhasesAgentChoice)
        #expect(config.phaseAgentChoices == [.design: shared, .allocate: shared, .execute: remembered, .validate: shared])
        #expect(config.phaseAgentChoices[.prd] == nil)
    }

    @Test func turningTheChoiceForAllPhasesBackOnKeepsEachPhasesChoiceForNextTime() {
        let claude = AgentProfile.claudeAgentACP
        let codex = AgentProfile.codexACP
        var config = AppConfig(agentProfiles: [claude, codex], allPhasesAgentChoice: .init(profile: claude.id))

        config.useAllPhasesAgentChoice(false)
        config.chooseAgentProfile(codex.id, for: .phase(.validate))
        let edited = config.phaseAgentChoices

        config.useAllPhasesAgentChoice(true)
        #expect(config.usesAllPhasesAgentChoice)
        #expect(config.phaseAgentChoices == edited)

        config.chooseModel("opus", for: .allPhases)
        config.useAllPhasesAgentChoice(false)
        #expect(config.phaseAgentChoices == edited)
        #expect(config.phaseAgentChoices[.validate] == .init(profile: codex.id))
    }

    @Test func choosingAnotherProfileForAllPhasesPutsItBackOnTheAgentDefault() {
        let claude = AgentProfile.claudeAgentACP
        let codex = AgentProfile.codexACP
        var config = AppConfig(
            agentProfiles: [claude, codex],
            allPhasesAgentChoice: .init(profile: claude.id, model: "opus", effort: "high", fastMode: "on")
        )

        config.chooseAgentProfile(claude.id, for: .allPhases)
        #expect(config.allPhasesAgentChoice == .init(profile: claude.id, model: "opus", effort: "high", fastMode: "on"))

        config.chooseAgentProfile(codex.id, for: .allPhases)
        #expect(config.allPhasesAgentChoice == .init(profile: codex.id))
        #expect(config.phaseAgentChoices.isEmpty)
    }

    @Test func choosingAModelForAllPhasesKeepsTheEffortAndFastModeOnlyWhileTheNewModelOffersThem() {
        var claude = AgentProfile.claudeAgentACP
        claude.recordConnect(of: claude.launch, result: .passed(models: models, modelOptions: modelOptions))
        var config = AppConfig(
            agentProfiles: [claude],
            allPhasesAgentChoice: .init(profile: claude.id, model: "opus", effort: "high", fastMode: "on")
        )

        config.chooseModel(nil, for: .allPhases)
        #expect(config.allPhasesAgentChoice == .init(profile: claude.id, effort: "high", fastMode: "on"))

        config.chooseModel("claude-fable-5-1[1m]", for: .allPhases)
        #expect(config.allPhasesAgentChoice == .init(profile: claude.id, model: "claude-fable-5-1[1m]"))
    }

    @Test func choosingAnEffortAndFastModeForAllPhasesKeepsItsProfileAndModel() {
        let claude = AgentProfile.claudeAgentACP
        var config = AppConfig(agentProfiles: [claude], allPhasesAgentChoice: .init(profile: claude.id, model: "opus"))

        config.chooseEffort("low", for: .allPhases)
        config.chooseFastMode("on", for: .allPhases)
        #expect(config.allPhasesAgentChoice == .init(profile: claude.id, model: "opus", effort: "low", fastMode: "on"))
        #expect(config.phaseAgentChoices.isEmpty)
    }

    @Test func removingAProfileClearsTheChoiceForAllPhasesThatChoseIt() {
        let claude = AgentProfile.claudeAgentACP
        var config = AppConfig(agentProfiles: [claude], allPhasesAgentChoice: .init(profile: claude.id, model: "opus"))

        config.removeAgentProfile(claude.id)

        #expect(config.allPhasesAgentChoice == .init())
    }

    @Test func removingAProfileMovesItsChoicesToTheFirstConnectedProfileLeft() {
        let claude = AgentProfile.claudeAgentACP
        let codex = AgentProfile.codexACP
        var openCode = AgentProfile.openCode
        openCode.recordConnect(of: openCode.launch, result: .passed(models: .empty))
        var config = AppConfig(
            agentProfiles: [claude, codex, openCode],
            allPhasesAgentChoice: .init(profile: claude.id, model: "opus"),
            phaseAgentChoices: [.design: .init(profile: claude.id, effort: "high"), .execute: .init(profile: codex.id)]
        )

        config.removeAgentProfile(claude.id)

        #expect(config.allPhasesAgentChoice == .init(profile: openCode.id))
        #expect(config.phaseAgentChoices == [.design: .init(profile: openCode.id), .execute: .init(profile: codex.id)])
    }

    @Test func assigningAProfileFillsOnlyTheChoicesInUseWithoutOne() {
        let claude = AgentProfile.claudeAgentACP
        let codex = AgentProfile.codexACP
        var config = AppConfig(agentProfiles: [claude, codex])

        config.assignAgentProfile(codex.id)
        config.assignAgentProfile(claude.id)
        #expect(config.allPhasesAgentChoice == .init(profile: codex.id))
        #expect(config.phaseAgentChoices.isEmpty)

        var perPhase = AppConfig(
            agentProfiles: [claude, codex],
            usesAllPhasesAgentChoice: false,
            phaseAgentChoices: [.design: .init(profile: claude.id, model: "opus")]
        )
        perPhase.assignAgentProfile(codex.id)
        #expect(perPhase.allPhasesAgentChoice == .init(profile: codex.id))
        #expect(perPhase.phaseAgentChoices == [
            .design: .init(profile: claude.id, model: "opus"),
            .allocate: .init(profile: codex.id), .execute: .init(profile: codex.id), .validate: .init(profile: codex.id),
        ])
    }

    @Test func changingHowAProfileStartsClearsItsModelsAndTheirOptions() {
        var profile = AgentProfile.claudeAgentACP
        profile.recordConnect(of: profile.launch, result: .passed(models: models, modelOptions: modelOptions))

        profile.name = "Claude (work)"
        #expect(profile.models == models)
        #expect(profile.modelOptions == modelOptions)

        for edit: (inout AgentProfile) -> Void in [
            { $0.command = "/opt/homebrew/bin/claude-agent-acp" },
            { $0.arguments = ["--verbose"] },
            { $0.environment = ["ANTHROPIC_LOG": "debug"] },
        ] {
            var edited = profile
            edit(&edited)
            #expect(edited.models == nil)
            #expect(edited.modelOptions == nil)
        }
    }

    @Test func aFailedReconnectClearsTheProfilesModelsAndTheirOptions() {
        var profile = AgentProfile.claudeAgentACP
        profile.recordConnect(of: profile.launch, result: .passed(models: models, modelOptions: modelOptions))
        profile.recordConnect(of: profile.launch, result: .sessionNotCreated(reason: "Authentication required", stderrTail: ""))
        #expect(profile.models == nil)
        #expect(profile.modelOptions == nil)
    }

    @Test func aConnectOfAnEarlierLaunchDoesntConnectTheProfile() {
        var profile = AgentProfile.codexACP
        let connected = profile.launch
        profile.command = "/usr/local/bin/codex-acp"
        profile.recordConnect(of: connected, result: .passed(models: .empty))
        #expect(!profile.isConnected)
    }

    @Test func aProfileStoresNoCredentials() throws {
        let json = try JSONValue(parsing: JSONEncoder().encode(AgentProfile.claudeAgentACP))
        guard case .object(let fields) = json else {
            Issue.record("Expected an object, got \(json)")
            return
        }
        // How to start the agent and where to log in; the login itself stays with the agent's own CLI.
        #expect(Set(fields.keys) == ["id", "name", "command", "arguments", "environment", "loginHint", "isConnected"])
    }

    @Test func aFailedReconnectDisconnectsTheProfile() {
        var profile = AgentProfile.codexACP
        profile.recordConnect(of: profile.launch, result: .passed(models: .empty))
        profile.recordConnect(of: profile.launch, result: .commandNotFound(command: "codex-acp"))
        #expect(profile.connection == .disconnected(.connectFailed))
    }

    // MARK: The Agents tab's fields

    @Test func replacingTheAgentSettingsTakesTheAgentsTabsFieldsAndKeepsTheRest() {
        let agentSettings = AppConfig(
            agentProfiles: [.openCode],
            allPhasesAgentChoice: .init(profile: AgentProfile.openCode.id, model: "opus"),
            usesAllPhasesAgentChoice: false,
            phaseAgentChoices: [.execute: .init(profile: AgentProfile.openCode.id, model: "sonnet")],
            gitHubCLIPath: "/opt/homebrew/bin/gh"
        )
        var config = AppConfig(agentProfiles: [.codexACP], gitHubCLIPath: "~/bin/gh")
        config.replaceAgentSettings(with: agentSettings)
        #expect(config == AppConfig(
            agentProfiles: [.openCode],
            allPhasesAgentChoice: .init(profile: AgentProfile.openCode.id, model: "opus"),
            usesAllPhasesAgentChoice: false,
            phaseAgentChoices: [.execute: .init(profile: AgentProfile.openCode.id, model: "sonnet")],
            gitHubCLIPath: "~/bin/gh"
        ))
    }

    /// Expects `body` to throw `expected`. `AgentError` isn't `Equatable` — some cases carry an `any
    /// Error` — so they are compared by their description.
    private func expectThrows(
        _ expected: AgentError,
        sourceLocation: SourceLocation = #_sourceLocation,
        _ body: () throws -> some Any
    ) {
        let error = #expect(throws: AgentError.self, sourceLocation: sourceLocation) { _ = try body() }
        #expect(error.map { String(describing: $0) } == String(describing: expected), sourceLocation: sourceLocation)
    }
}

@Suite("AppConfigClient")
struct AppConfigClientTests {
    @Test func testValueRoundTripsInMemory() throws {
        try withDependencies {
            $0.appConfigClient = .testValue
        } operation: {
            @Dependency(\.appConfigClient) var client
            #expect(client.load() == AppConfig())

            let config = AppConfig(agentProfiles: [.openCode])
            try client.save(config)
            #expect(client.load() == config)
        }
    }

    @Test func updatesChangingDifferentFieldsBothSurvive() throws {
        try withDependencies {
            $0.appConfigClient = .testValue
        } operation: {
            @Dependency(\.appConfigClient) var client
            try client.update { $0.agentProfiles = [.openCode] }
            try client.update { $0.gitHubCLIPath = "~/bin/gh" }
            #expect(client.load() == AppConfig(agentProfiles: [.openCode], gitHubCLIPath: "~/bin/gh"))
        }
    }

    @Test func overrideDrivesLoad() {
        let stub = AppConfig(agentProfiles: [.codexACP])
        withDependencies {
            $0.appConfigClient.load = { stub }
        } operation: {
            @Dependency(\.appConfigClient) var client
            #expect(client.load() == stub)
        }
    }
}
