import ACP
import Foundation
import Testing

@testable import Agent

/// The Agent profile Test against the fake ACP agent over real stdio. Each test replays a script from
/// `Fixtures/ACP/`; the script format is documented in `Sources/FakeACPAgent/README.md`.
@Suite("Agent profile Test — fake agent over stdio", .timeLimit(.minutes(1)))
struct AgentProfileConnectTests {
    /// The fake agent is built with the test bundle, since the test target depends on it.
    private var fakeAgent: URL { FakeAgent.executable }

    private func script(_ name: String) throws -> URL {
        try #require(Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures/ACP"))
    }

    private func launch(_ scriptName: String) throws -> AgentLaunch {
        try #require(FileManager.default.isExecutableFile(atPath: fakeAgent.path), "FakeACPAgent not built at \(fakeAgent.path)")
        return AgentLaunch(command: fakeAgent.path, arguments: ["--script", try script(scriptName).path])
    }

    /// The models `profile-connect-passes` offers.
    private let claudeModels = ConfigChoices(
        choices: [
            .init(value: "default", name: "Default (recommended)", description: "Opus"),
            .init(value: "opus", name: "Opus 5.5"),
            .init(value: "claude-fable-5-1[1m]", name: "Fable 5.1", description: "Requires usage credits"),
            .init(value: "sonnet", name: "Sonnet 5"),
            .init(value: "haiku", name: "Haiku 4.5"),
        ],
        defaultValue: "opus"
    )

    /// The options `profile-connect-passes` offers: Effort on its default model, and nothing once the Session
    /// is put on any of its models.
    private var claudeModelOptions: PerModelOptions {
        PerModelOptions(
            agentDefault: ModelOptions(effort: ConfigChoices(
                choices: [.init(value: "low", name: "Low"), .init(value: "high", name: "High")],
                defaultValue: "high"
            )),
            models: Dictionary(uniqueKeysWithValues: claudeModels.choices.map { ($0.value, ModelOptions()) })
        )
    }

    // MARK: Passing

    @Test func anAgentWithEveryCapabilityPassesWithTheModelsItOffers() async throws {
        #expect(
            await AgentProfileConnect.run(try launch("profile-connect-passes"))
                == .passed(models: claudeModels, modelOptions: claudeModelOptions)
        )
    }

    @Test func anAgentThatCanOnlyLoadPassesWithItsGroupedModelsFlattened() async throws {
        #expect(
            await AgentProfileConnect.run(try launch("profile-connect-load-only")) == .passed(
                models: ConfigChoices(
                    choices: [
                        .init(value: "gpt-6-luna", name: "GPT-6 Luna", description: "Most capable"),
                        .init(value: "gpt-5.6-terra", name: "GPT-5.6 Terra"),
                        .init(value: "gpt-5.5", name: "GPT-5.5"),
                    ],
                    defaultValue: "gpt-6-luna"
                ),
                modelOptions: PerModelOptions(models: ["gpt-6-luna": ModelOptions(), "gpt-5.6-terra": ModelOptions(), "gpt-5.5": ModelOptions()])
            )
        )
    }

    @Test(arguments: ["profile-connect-no-models", "profile-connect-no-config-options"])
    func anAgentWithoutAModelOptionPassesWithNoModels(script: String) async throws {
        #expect(await AgentProfileConnect.run(try launch(script)) == .passed(models: .empty))
    }

    @Test func aBareCommandIsFoundOnTheProfilesPath() async throws {
        var launch = try launch("profile-connect-passes")
        launch.command = "FakeACPAgent"
        launch.environment["PATH"] = "/nonexistent:" + fakeAgent.deletingLastPathComponent().path
        #expect(await AgentProfileConnect.run(launch) == .passed(models: claudeModels, modelOptions: claudeModelOptions))
    }

    @Test(arguments: ["profile-connect-passes", "profile-connect-session-refused"])
    func theSessionsDirectoryIsDeletedAfterwards(script: String) async throws {
        let parent = FileManager.default.temporaryDirectory.appending(path: "profile-connect-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: parent) }

        _ = await AgentProfileConnect.run(try launch(script), temporaryDirectory: parent)

        #expect(try FileManager.default.contentsOfDirectory(atPath: parent.path).isEmpty)
    }

    // MARK: The prompt

    /// The connect's prompt, then the agent's answer to it.
    private func prompt(answering answer: JSONValue = FakeAgent.endTurn()) -> [JSONValue] {
        [FakeAgent.expectPrompt(AgentProfileConnect.prompt), answer]
    }

    /// The handshake and a Session offering opus and sonnet, which connecting puts the Session on in turn
    /// and then back on opus, its default, before the prompt.
    private let probedModels = FakeAgent.opening(models: ["opus", "sonnet"])
        + FakeAgent.setModel("opus")
        + FakeAgent.setModel("sonnet")
        + FakeAgent.setModel("opus")

    @Test func aPassingTestSendsThePromptOnTheDefaultModelAndSavesWhatItFound() async throws {
        let profile = try FakeAgent.profile(probedModels + prompt(), connected: false)
        let result = await AgentProfileConnect.run(profile.launch)

        #expect(result == .passed(
            models: choices(["opus", "sonnet"], current: "opus"),
            modelOptions: PerModelOptions(models: ["opus": ModelOptions(), "sonnet": ModelOptions()])
        ))
        var connected = profile
        connected.recordConnect(of: connected.launch, result: result)
        #expect(connected.isConnected)
        #expect(connected.models == choices(["opus", "sonnet"], current: "opus"))
    }

    @Test(arguments: ["max_tokens", "refusal", "cancelled"])
    func anyStopReasonPasses(stopReason: String) async throws {
        let steps = FakeAgent.opening() + prompt(answering: FakeAgent.endTurn(stopReason))
        #expect(await AgentProfileConnect.run(try FakeAgent.profile(steps).launch) == .passed(models: .empty))
    }

    @Test func aPromptTheAgentRefusesFailsTheTestAndLeavesTheProfileDisconnected() async throws {
        let steps = probedModels + prompt(answering: [
            "respond": ["to": "session/prompt", "error": ["code": -32603, "message": "Out of usage credits"]],
        ])
        let profile = try FakeAgent.profile(steps)
        let result = await AgentProfileConnect.run(profile.launch)

        #expect(result == .promptFailed(reason: "The agent refused the prompt: Out of usage credits", stderrTail: ""))
        var connected = profile
        connected.recordConnect(of: connected.launch, result: result)
        #expect(connected.connection == .disconnected(.connectFailed))
        #expect(connected.models == nil)
    }

    @Test func anAgentThatDiesOnThePromptFailsWithItsStderrTail() async throws {
        let steps = FakeAgent.opening() + prompt(answering: [
            "exit": ["status": 1, "stderr": "Error: Invalid API key · Please run /login"],
        ])
        #expect(
            await AgentProfileConnect.run(try FakeAgent.profile(steps).launch) == .promptFailed(
                reason: "The agent exited before answering the prompt.",
                stderrTail: "Error: Invalid API key · Please run /login"
            )
        )
    }

    @Test func aPromptThatIsntAnsweredInTimeFails() async throws {
        let steps = FakeAgent.opening() + [FakeAgent.expectPrompt(AgentProfileConnect.prompt), FakeAgent.hang]
        // Long enough for the handshake, which shares the limit, to be answered under load.
        let result = await AgentProfileConnect.run(try FakeAgent.profile(steps).launch, timeout: .seconds(3))
        guard case .promptFailed(let reason, _) = result else {
            Issue.record("Expected a prompt failure, got \(result)")
            return
        }
        #expect(reason.hasPrefix("The agent didn't answer the prompt within"))
    }

    // MARK: Each model's Effort and Fast mode

    private static let claudeEfforts = ["default", "low", "medium", "high", "xhigh", "max"]

    /// The config options of a Claude-shaped agent, as `claude-agent-acp` reports them, on `model` of
    /// `models`, offering `efforts`.
    private func claudeOptions(on model: String, of models: [String], efforts: [String] = claudeEfforts) -> JSONValue {
        [
            FakeAgent.selectOption(id: "mode", category: "mode", values: ["default", "acceptEdits", "plan"]),
            FakeAgent.selectOption(id: "model", category: "model", values: models, current: model),
            FakeAgent.selectOption(id: "effort", category: "thought_level", values: efforts, current: "high"),
            FakeAgent.selectOption(id: "fast", category: "model_config", values: ["on", "off"], current: "off"),
        ]
    }

    /// The choices ``FakeAgent/selectOption(id:category:values:current:)`` offers.
    private func choices(_ values: [String], current: String) -> ConfigChoices {
        ConfigChoices(choices: values.map { .init(value: $0, name: $0.capitalized) }, defaultValue: current)
    }

    @Test func aClaudeShapedAgentSavesEffortAndFastModeForEachModel() async throws {
        let models = ["default", "opus", "sonnet", "haiku"]
        let efforts = ["default": Self.claudeEfforts, "opus": Self.claudeEfforts, "sonnet": Self.claudeEfforts, "haiku": ["default", "low", "medium", "high"]]
        let steps = FakeAgent.initialize()
            + FakeAgent.newSession(configOptions: claudeOptions(on: "opus", of: models))
            + models.flatMap { FakeAgent.setModel($0, configOptions: claudeOptions(on: $0, of: models, efforts: efforts[$0]!)) }
            + FakeAgent.setModel("opus")
            + prompt()

        let fastMode = choices(["on", "off"], current: "off")
        #expect(
            await AgentProfileConnect.run(try FakeAgent.profile(steps).launch) == .passed(
                models: choices(models, current: "opus"),
                modelOptions: PerModelOptions(
                    agentDefault: ModelOptions(effort: choices(Self.claudeEfforts, current: "high"), fastMode: fastMode),
                    models: efforts.mapValues { ModelOptions(effort: choices($0, current: "high"), fastMode: fastMode) }
                )
            )
        )
    }

    @Test func aCodexShapedAgentSavesEffortAndNoFastModeForEachModel() async throws {
        let models = ["gpt-6-luna", "gpt-5.6-terra", "gpt-5.5"]
        let efforts = ["gpt-6-luna": ["low", "medium", "high", "xhigh", "max"], "gpt-5.6-terra": ["low", "medium", "high", "xhigh", "max"], "gpt-5.5": ["low", "medium", "high"]]
        // As `codex-acp` reports them, on `model`.
        func codexOptions(on model: String) -> JSONValue {
            [
                FakeAgent.selectOption(id: "mode", category: "mode", values: ["read-only", "agent", "agent-full-access"], current: "agent"),
                FakeAgent.selectOption(id: "collaboration_mode", category: "collaboration_mode", values: ["default", "plan"]),
                FakeAgent.selectOption(id: "model", category: "model", values: models, current: model),
                FakeAgent.selectOption(id: "reasoning_effort", category: "thought_level", values: efforts[model]!, current: "medium"),
            ]
        }
        let steps = FakeAgent.initialize()
            + FakeAgent.newSession(configOptions: codexOptions(on: "gpt-6-luna"))
            + models.flatMap { FakeAgent.setModel($0, configOptions: codexOptions(on: $0)) }
            + FakeAgent.setModel("gpt-6-luna")
            + prompt()

        #expect(
            await AgentProfileConnect.run(try FakeAgent.profile(steps).launch) == .passed(
                models: choices(models, current: "gpt-6-luna"),
                modelOptions: PerModelOptions(
                    agentDefault: ModelOptions(effort: choices(efforts["gpt-6-luna"]!, current: "medium")),
                    models: efforts.mapValues { ModelOptions(effort: choices($0, current: "medium")) }
                )
            )
        )
    }

    @Test func aModelTheAgentWontSwitchToOrAnswersWithNoOptionsForStillPassesWithNoOptionsForIt() async throws {
        let models = ["opus", "claude-fable-5-1[1m]", "haiku"]
        let steps = FakeAgent.initialize()
            + FakeAgent.newSession(configOptions: claudeOptions(on: "opus", of: models))
            + FakeAgent.setModel("opus", configOptions: claudeOptions(on: "opus", of: models))
            + FakeAgent.setModel("claude-fable-5-1[1m]", refusing: true)
            + FakeAgent.setModel("haiku")
            + FakeAgent.setModel("opus")
            + prompt()

        let options = ModelOptions(effort: choices(Self.claudeEfforts, current: "high"), fastMode: choices(["on", "off"], current: "off"))
        #expect(
            await AgentProfileConnect.run(try FakeAgent.profile(steps).launch) == .passed(
                models: choices(models, current: "opus"),
                modelOptions: PerModelOptions(
                    agentDefault: options,
                    models: ["opus": options, "claude-fable-5-1[1m]": ModelOptions(), "haiku": ModelOptions()]
                )
            )
        )
    }

    // MARK: Session failures

    @Test func anAgentThatRefusesToOpenASessionFails() async throws {
        #expect(
            await AgentProfileConnect.run(try launch("profile-connect-session-refused")) == .sessionNotCreated(
                reason: "The agent refused to open the Session: Too many open sessions",
                stderrTail: ""
            )
        )
    }

    @Test func anAgentThatDiesOpeningASessionFailsWithItsStderrTail() async throws {
        #expect(
            await AgentProfileConnect.run(try launch("profile-connect-session-crash")) == .sessionNotCreated(
                reason: "The agent exited before opening the Session.",
                stderrTail: "Opening session\nError: spawn claude ENOENT"
            )
        )
    }

    // MARK: Not logged in

    @Test(arguments: ["profile-connect-session-not-logged-in", "profile-connect-prompt-not-logged-in"])
    func anAgentThatAnswersAuthRequiredIsNotLoggedIn(script: String) async throws {
        let launch = try launch(script)
        let result = await AgentProfileConnect.run(launch)

        #expect(result == .notLoggedIn)
        var profile = AgentProfile(name: "Fake", command: launch.command, arguments: launch.arguments)
        profile.recordConnect(of: launch, result: result)
        #expect(profile.connection == .disconnected(.notLoggedIn))
    }

    // MARK: Missing capabilities

    @Test func anAgentThatCantResumeOrLoadIsMissingThatCapability() async throws {
        #expect(await AgentProfileConnect.run(try launch("profile-connect-no-resume")) == .missingCapabilities([.sessionResumeOrLoad]))
    }

    /// Extra directories aren't required: an agent without them connects, its Session opened without them.
    @Test func anAgentWithoutExtraDirectoriesPasses() async throws {
        #expect(await AgentProfileConnect.run(try launch("profile-connect-no-extra-directories")) == .passed(models: .empty))
    }

    @Test func anAgentWithNoCapabilitiesIsMissingResumeOrLoad() async throws {
        #expect(
            await AgentProfileConnect.run(try launch("profile-connect-no-capabilities"))
                == .missingCapabilities([.sessionResumeOrLoad])
        )
    }

    // MARK: Handshake failures

    @Test func anAgentThatDiesDuringTheHandshakeFailsWithItsStderrTail() async throws {
        #expect(
            await AgentProfileConnect.run(try launch("profile-connect-crash")) == .handshakeFailed(
                reason: "The agent exited before completing the handshake.",
                stderrTail: "Starting adapter\nError: Cannot find module '@anthropic-ai/claude-agent-sdk'"
            )
        )
    }

    @Test func anAgentThatRefusesTheHandshakeFailsWithItsMessage() async throws {
        #expect(
            await AgentProfileConnect.run(try launch("profile-connect-refused")) == .handshakeFailed(
                reason: "The agent refused the handshake: Config file is invalid",
                stderrTail: ""
            )
        )
    }

    @Test func anAgentOnAnotherProtocolVersionFails() async throws {
        #expect(
            await AgentProfileConnect.run(try launch("profile-connect-wrong-version")) == .handshakeFailed(
                reason: "The agent speaks ACP version 2; Hercules speaks version 1.",
                stderrTail: ""
            )
        )
    }

    @Test func anAgentThatNeverAnswersTimesOut() async throws {
        let result = await AgentProfileConnect.run(try launch("profile-connect-hang"), timeout: .milliseconds(200))
        guard case .handshakeFailed(let reason, _) = result else {
            Issue.record("Expected a handshake failure, got \(result)")
            return
        }
        #expect(reason.hasPrefix("The agent didn't answer the handshake within"))
    }

    // MARK: Missing or non-executable commands

    @Test func aMissingPathIsNotFound() async {
        let launch = AgentLaunch(command: "/nonexistent/claude-agent-acp")
        #expect(await AgentProfileConnect.run(launch) == .commandNotFound(command: "/nonexistent/claude-agent-acp"))
    }

    @Test func aBareCommandNotOnPathIsNotFound() async {
        let launch = AgentLaunch(command: "no-such-acp-agent", environment: ["PATH": "/nonexistent"])
        #expect(await AgentProfileConnect.run(launch) == .commandNotFound(command: "no-such-acp-agent"))
    }

    @Test func anEmptyCommandIsNotFound() async {
        #expect(await AgentProfileConnect.run(AgentLaunch(command: "  ")) == .commandNotFound(command: "  "))
    }

    @Test func aFileWithoutTheExecuteBitIsNotExecutable() async throws {
        let file = try script("profile-connect-passes")
        #expect(await AgentProfileConnect.run(AgentLaunch(command: file.path)) == .commandNotExecutable(path: file.path))
    }

    @Test func aDirectoryIsNotExecutable() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "agent-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        #expect(await AgentProfileConnect.run(AgentLaunch(command: directory.path)) == .commandNotExecutable(path: directory.path))
    }
}
