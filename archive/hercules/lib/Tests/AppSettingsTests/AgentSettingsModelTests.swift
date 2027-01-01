import Agent
import Dependencies
import Foundation
import Store
import Testing

@testable import AppSettings

@MainActor
@Suite("AgentSettingsModel")
struct AgentSettingsModelTests {

    // MARK: - Loading

    @Test func loadPopulatesTheProfilesAndPhaseChoicesFromConfig() {
        var codex = AgentProfile.codexACP
        codex.recordConnect(of: codex.launch, result: .passed(models: .empty))
        let config = AppConfig(agentProfiles: [codex, .openCode], usesAllPhasesAgentChoice: false, phaseAgentChoices: [.execute: .init(profile: codex.id)])

        let model = withDependencies {
            $0.appConfigClient.load = { config }
        } operation: {
            AgentSettingsModel()
        }

        model.load()

        #expect(model.profiles == [codex, .openCode])
        #expect(model.agentProfileID(for: .phase(.execute)) == codex.id)
    }

    // MARK: - Agent profiles

    private func model(
        _ config: AppConfig,
        saved: LockIsolated<AppConfig?> = LockIsolated(nil),
        tester: @escaping @Sendable (AgentLaunch) async -> AgentProfileConnectResult = { _ in .passed(models: .empty) }
    ) -> AgentSettingsModel {
        let model = withDependencies {
            $0.appConfigClient = .inMemory(config, saved: saved)
            $0.agentProfileConnector.run = tester
        } operation: {
            AgentSettingsModel()
        }
        model.load()
        return model
    }

    @Test func firstOpenShowsTheReadyMadeProfilesDisconnected() {
        let model = withDependencies {
            $0.appConfigClient = .testValue
        } operation: {
            AgentSettingsModel()
        }

        model.load()

        #expect(model.profiles.map(\.name) == ["Claude", "Codex", "OpenCode", "Grok"])
        #expect(model.profiles.allSatisfy { $0.connection == .disconnected(nil) && $0.loginHint != nil })
        #expect(model.selectableProfiles.isEmpty)
    }

    @Test func addingAProfileCommitsTheDraftAndPersists() throws {
        let saved = LockIsolated<AppConfig?>(nil)
        let model = model(AppConfig(agentProfiles: []), saved: saved)

        model.addProfile()
        var draft = try #require(model.draft)
        draft.name = "  Local agent "
        draft.command = "~/bin/my-agent"
        draft.arguments = [.init(value: "--acp"), .init(value: "")]
        draft.environment = [.init(name: "MY_AGENT_HOME", value: "/tmp/agent"), .init(name: " ", value: "stray")]
        model.commitDraft(draft)

        #expect(model.draft == nil)
        let profile = try #require(saved.value?.agentProfiles.first)
        #expect(saved.value?.agentProfiles.count == 1)
        #expect(profile.name == "Local agent")
        #expect(profile.launch == AgentLaunch(
            command: "~/bin/my-agent",
            arguments: ["--acp"],
            environment: ["MY_AGENT_HOME": "/tmp/agent"]
        ))
        #expect(profile.loginHint == nil)
        #expect(profile.connection == .disconnected(nil))
    }

    @Test func aDraftWithoutANameOrCommandCantBeCommitted() throws {
        let model = model(AppConfig(agentProfiles: []))

        model.addProfile()
        var draft = try #require(model.draft)
        draft.name = "Nameless"
        model.commitDraft(draft)

        #expect(model.draft != nil)
        #expect(model.profiles.isEmpty)
    }

    @Test func editingTheNameOrHintKeepsTheProfileConnected() throws {
        let saved = LockIsolated<AppConfig?>(nil)
        let model = model(AppConfig(agentProfiles: [connected(.codexACP)]), saved: saved)

        model.editProfile(model.profiles[0])
        var draft = try #require(model.draft)
        draft.name = "Codex (work)"
        draft.loginHint = "Run `codex login` with the work account."
        model.commitDraft(draft)

        let profile = try #require(saved.value?.agentProfiles.first)
        #expect(profile.name == "Codex (work)")
        #expect(profile.loginHint == "Run `codex login` with the work account.")
        #expect(profile.connection == .connected(models: .empty, modelOptions: .empty))
    }

    @Test(arguments: [
        { (draft: inout AgentProfileDraft) in draft.command = "/usr/local/bin/codex-acp" },
        { (draft: inout AgentProfileDraft) in draft.arguments.append(.init(value: "--verbose")) },
        { (draft: inout AgentProfileDraft) in draft.environment.append(.init(name: "RUST_LOG", value: "debug")) },
    ] as [@Sendable (inout AgentProfileDraft) -> Void])
    func editingHowAProfileStartsDisconnectsIt(edit: @Sendable (inout AgentProfileDraft) -> Void) async throws {
        let saved = LockIsolated<AppConfig?>(nil)
        let model = model(AppConfig(agentProfiles: [.codexACP]), saved: saved)
        await model.connectProfile(model.profiles[0])
        #expect(model.profiles[0].isConnected)

        model.editProfile(model.profiles[0])
        var draft = try #require(model.draft)
        edit(&draft)
        model.commitDraft(draft)

        #expect(model.connects[AgentProfile.codexACP.id] == nil)
        #expect(saved.value?.agentProfiles.first?.connection == .disconnected(nil))
    }

    @Test func deletingAProfileMovesTheChoicesOfItToAnotherConnectedProfile() throws {
        let saved = LockIsolated<AppConfig?>(nil)
        let model = model(
            AppConfig(
                agentProfiles: [connected(.claudeAgentACP), .codexACP, connected(.openCode)],
                allPhasesAgentChoice: .init(profile: AgentProfile.claudeAgentACP.id, model: "opus", effort: "high"),
                usesAllPhasesAgentChoice: false,
                phaseAgentChoices: [
                    .design: .init(profile: AgentProfile.claudeAgentACP.id, model: "opus"),
                    .execute: .init(profile: AgentProfile.openCode.id, model: "gpt-6"),
                ]
            ),
            saved: saved
        )

        model.deleteProfile(model.profiles[0])

        // Codex is disconnected, so OpenCode takes over, on "Agent default".
        #expect(model.profiles.map(\.id) == [AgentProfile.codexACP.id, AgentProfile.openCode.id])
        #expect(saved.value?.agentProfiles.map(\.id) == [AgentProfile.codexACP.id, AgentProfile.openCode.id])
        #expect(saved.value?.allPhasesAgentChoice == .init(profile: AgentProfile.openCode.id))
        #expect(saved.value?.phaseAgentChoices == [
            .design: .init(profile: AgentProfile.openCode.id),
            .execute: .init(profile: AgentProfile.openCode.id, model: "gpt-6"),
        ])
        #expect(model.agentProfileID(for: .allPhases) == AgentProfile.openCode.id)
        #expect(model.agentProfileID(for: .phase(.design)) == AgentProfile.openCode.id)
        #expect(model.canSetUpPhases)
    }

    @Test func deletingTheLastConnectedProfileLeavesTheChoicesOfItWithoutOne() throws {
        let saved = LockIsolated<AppConfig?>(nil)
        let model = model(
            AppConfig(
                agentProfiles: [connected(.claudeAgentACP), .codexACP],
                allPhasesAgentChoice: .init(profile: AgentProfile.claudeAgentACP.id, model: "opus"),
                phaseAgentChoices: [.validate: .init(profile: AgentProfile.claudeAgentACP.id)]
            ),
            saved: saved
        )
        #expect(model.canSetUpPhases)

        model.deleteProfile(model.profiles[0])

        #expect(saved.value?.allPhasesAgentChoice == .init())
        #expect(saved.value?.phaseAgentChoices.isEmpty == true)
        #expect(model.agentProfileID(for: .allPhases) == nil)
        #expect(model.agentProfileID(for: .phase(.validate)) == nil)
        #expect(!model.canSetUpPhases)
    }

    // MARK: - Navigation

    @Test func addingAProfileShowsItsDetail() throws {
        let model = model(AppConfig(agentProfiles: [.codexACP]))

        model.addProfile()
        var draft = try #require(model.draft)
        draft.name = "Local agent"
        draft.command = "my-agent"
        model.commitDraft(draft)

        #expect(model.screens == [.profile(draft.id)])
    }

    @Test func editingAProfileStaysOnItsDetail() throws {
        let model = model(AppConfig(agentProfiles: [.codexACP]))
        model.screens = [.profile(AgentProfile.codexACP.id)]

        model.editProfile(model.profiles[0])
        var draft = try #require(model.draft)
        draft.name = "Codex (work)"
        model.commitDraft(draft)

        #expect(model.screens == [.profile(AgentProfile.codexACP.id)])
    }

    @Test func deletingAProfileFromItsDetailGoesBackToTheList() {
        let model = model(AppConfig(agentProfiles: [.codexACP, .openCode]))
        model.screens = [.profile(AgentProfile.codexACP.id)]

        model.deleteProfile(model.profiles[0])

        #expect(model.screens.isEmpty)
        #expect(model.profiles.map(\.id) == [AgentProfile.openCode.id])
    }

    // MARK: - Connecting a profile

    @Test func connectingAProfileConnectsItAndPersists() async throws {
        let saved = LockIsolated<AppConfig?>(nil)
        let launches = LockIsolated<[AgentLaunch]>([])
        let model = model(AppConfig(), saved: saved) { launch in
            launches.withValue { $0.append(launch) }
            return .passed(models: .empty)
        }

        await model.connectProfile(model.profiles[2])

        #expect(launches.value == [AgentProfile.openCode.launch])
        #expect(model.connects[AgentProfile.openCode.id] == .finished(.passed(models: .empty)))
        #expect(model.selectableProfiles.map(\.id) == [AgentProfile.openCode.id])
        #expect(saved.value?.agentProfiles.map(\.connection) == [
            .disconnected(nil), .disconnected(nil), .connected(models: .empty, modelOptions: .empty), .disconnected(nil),
        ])
    }

    @Test func aFailedConnectIsShownAndLeavesTheProfileDisconnected() async throws {
        let failure = AgentProfileConnectResult.handshakeFailed(
            reason: "The agent exited before completing the handshake.",
            stderrTail: "Error: Cannot find module"
        )
        let saved = LockIsolated<AppConfig?>(nil)
        let model = model(AppConfig(agentProfiles: [connected(.claudeAgentACP)]), saved: saved) { _ in failure }

        await model.connectProfile(model.profiles[0])

        #expect(model.connects[AgentProfile.claudeAgentACP.id] == .finished(failure))
        #expect(model.profiles[0].connection == .disconnected(.connectFailed))
        #expect(saved.value?.agentProfiles.first?.connection == .disconnected(.connectFailed))
        #expect(model.selectableProfiles.isEmpty)
    }

    @Test func connectingSavesTheModelsAndOptionsItFound() async throws {
        let models = ConfigChoices(
            choices: [.init(value: "opus", name: "Opus 5.5"), .init(value: "sonnet", name: "Sonnet 5")],
            defaultValue: "opus"
        )
        let modelOptions = PerModelOptions(agentDefault: ModelOptions(effort: Self.lowHigh), models: ["opus": ModelOptions(effort: Self.lowHigh)])
        let saved = LockIsolated<AppConfig?>(nil)
        let model = model(AppConfig(agentProfiles: [.claudeAgentACP]), saved: saved) { _ in
            .passed(models: models, modelOptions: modelOptions)
        }

        await model.connectProfile(model.profiles[0])

        #expect(model.profiles[0].connection == .connected(models: models, modelOptions: modelOptions))
        #expect(saved.value?.agentProfiles.first?.connection == .connected(models: models, modelOptions: modelOptions))
    }

    @Test func updatingAConnectionReplacesTheModelsAndOptions() async throws {
        let models = ConfigChoices(choices: [.init(value: "sonnet", name: "Sonnet 5")], defaultValue: "sonnet")
        let modelOptions = PerModelOptions(agentDefault: ModelOptions(effort: Self.lowHigh), models: [:])
        let saved = LockIsolated<AppConfig?>(nil)
        let model = model(
            AppConfig(agentProfiles: [connected(.claudeAgentACP, models: claudeModels, modelOptions: claudeOptions)]),
            saved: saved
        ) { _ in .passed(models: models, modelOptions: modelOptions) }

        await model.connectProfile(model.profiles[0])

        #expect(model.profiles[0].connection == .connected(models: models, modelOptions: modelOptions))
        #expect(saved.value?.agentProfiles.first?.connection == .connected(models: models, modelOptions: modelOptions))
    }

    @Test func aProfileConnectedBeforeHerculesLookedForModelsCountsAsDisconnected() throws {
        let json = """
        { "agentProfiles" : [
            { "id" : "A6E0C1A0-5C1D-4E0A-9C6B-000000000001", "name" : "Claude", "command" : "claude-agent-acp", "isTested" : true },
            { "id" : "A6E0C1A0-5C1D-4E0A-9C6B-000000000002", "name" : "Codex", "command" : "codex-acp", "isTested" : true,
              "models" : { "choices" : [ { "value" : "gpt-6", "name" : "GPT-6" } ] } }
          ],
          "phaseAgentChoices" : { "design" : { "profile" : "A6E0C1A0-5C1D-4E0A-9C6B-000000000001" } } }
        """
        let config = try JSONDecoder().decode(AppConfig.self, from: Data(json.utf8))
        let model = model(config)

        #expect(model.profiles.map(\.connection) == [.disconnected(nil), .disconnected(nil)])
        #expect(model.selectableProfiles.isEmpty)
        #expect(model.disconnectedProfile(for: .phase(.design))?.name == "Claude")
        #expect(model.models(for: .phase(.design)) == nil)
    }

    @Test func aSessionThatIsntCreatedFailsTheConnectAndClearsTheModels() async throws {
        let failure = AgentProfileConnectResult.sessionNotCreated(
            reason: "The agent refused to open the Session: Too many open sessions",
            stderrTail: "Session limit reached"
        )
        let saved = LockIsolated<AppConfig?>(nil)
        var claude = AgentProfile.claudeAgentACP
        claude.recordConnect(of: claude.launch, result: .passed(models: ConfigChoices(choices: [.init(value: "opus", name: "Opus")], defaultValue: "opus")))
        let model = model(AppConfig(agentProfiles: [claude]), saved: saved) { _ in failure }

        await model.connectProfile(model.profiles[0])

        #expect(model.connects[AgentProfile.claudeAgentACP.id] == .finished(failure))
        #expect(model.profiles[0].connection == .disconnected(.connectFailed))
        #expect(saved.value?.agentProfiles.first?.models == nil)
    }

    @Test func aConnectThatFinishesAfterALaunchEditIsDropped() async throws {
        let (gate, open) = AsyncStream<Void>.makeStream()
        let model = model(AppConfig(agentProfiles: [.codexACP])) { _ in
            for await _ in gate { break }
            return .passed(models: .empty)
        }

        let connect = Task { await model.connectProfile(model.profiles[0]) }
        while model.connects[AgentProfile.codexACP.id] != .running { await Task.yield() }
        model.editProfile(model.profiles[0])
        var draft = try #require(model.draft)
        draft.command = "/usr/local/bin/codex-acp"
        model.commitDraft(draft)
        open.yield()
        await connect.value

        #expect(model.profiles[0].connection == .disconnected(nil))
        #expect(model.connects[AgentProfile.codexACP.id] == nil)
    }

    // MARK: - Login hint

    @Test func theLoginHintIsQuietHelpBeforeAnyConnect() {
        let model = model(AppConfig(agentProfiles: [.codexACP]))

        #expect(model.loginHint(for: model.profiles[0]) == .beforeConnecting("Log in with the Codex CLI: run `codex login`."))
    }

    @Test func theLoginHintFallsBackToTheGenericOne() {
        let model = model(AppConfig(agentProfiles: [AgentProfile(name: "Local", command: "my-agent")]))

        #expect(model.loginHint(for: model.profiles[0]) == .beforeConnecting(AgentProfile.genericLoginHint))
    }

    @Test func theLoginHintIsHiddenWhileConnected() async {
        let model = model(AppConfig(agentProfiles: [.codexACP]))

        await model.connectProfile(model.profiles[0])

        #expect(model.loginHint(for: model.profiles[0]) == nil)
    }

    @Test func theLoginHintShowsBesideAFailedConnect() async {
        let model = model(AppConfig(agentProfiles: [.codexACP, AgentProfile(name: "Local", command: "my-agent")])) { _ in
            .promptFailed(reason: "The agent refused the prompt: Out of usage credits", stderrTail: "")
        }

        await model.connectProfile(model.profiles[0])
        await model.connectProfile(model.profiles[1])

        #expect(model.profiles.map(\.connection) == [.disconnected(.connectFailed), .disconnected(.connectFailed)])
        #expect(model.loginHint(for: model.profiles[0]) == .withFailure("Log in with the Codex CLI: run `codex login`."))
        #expect(model.loginHint(for: model.profiles[1]) == .withFailure(AgentProfile.genericLoginHint))
    }

    @Test func aConnectThatIsntLoggedInShowsTheLoginHintAsTheFix() async {
        let saved = LockIsolated<AppConfig?>(nil)
        let model = model(
            AppConfig(agentProfiles: [.codexACP, AgentProfile(name: "Local", command: "my-agent")]), saved: saved
        ) { _ in .notLoggedIn }

        await model.connectProfile(model.profiles[0])
        await model.connectProfile(model.profiles[1])

        #expect(model.connects[AgentProfile.codexACP.id] == .finished(.notLoggedIn))
        #expect(model.profiles.map(\.connection) == [.disconnected(.notLoggedIn), .disconnected(.notLoggedIn)])
        #expect(saved.value?.agentProfiles.map(\.connection) == [.disconnected(.notLoggedIn), .disconnected(.notLoggedIn)])
        #expect(model.loginHint(for: model.profiles[0]) == .notLoggedIn("Log in with the Codex CLI: run `codex login`."))
        #expect(model.loginHint(for: model.profiles[1]) == .notLoggedIn(AgentProfile.genericLoginHint))
    }

    // MARK: - Phase choices

    @Test func aDisconnectedProfileCantBeChosenForAPhase() throws {
        let saved = LockIsolated<AppConfig?>(nil)
        let model = model(
            AppConfig(agentProfiles: [.claudeAgentACP, connected(.codexACP)], usesAllPhasesAgentChoice: false),
            saved: saved
        )

        model.chooseAgentProfile(AgentProfile.claudeAgentACP.id, for: .phase(.execute))
        #expect(model.agentProfileID(for: .phase(.execute)) == nil)
        #expect(saved.value == nil)

        model.chooseAgentProfile(AgentProfile.codexACP.id, for: .phase(.execute))
        #expect(model.agentProfileID(for: .phase(.execute)) == AgentProfile.codexACP.id)
        #expect(saved.value?.phaseAgentChoices == [.execute: .init(profile: AgentProfile.codexACP.id)])
        #expect(try saved.value?.agentProfile(for: .execute).id == AgentProfile.codexACP.id)
    }

    @Test func theAgentPickersOfferOnlyConnectedProfiles() {
        let model = model(AppConfig(
            agentProfiles: [connected(.claudeAgentACP), .codexACP, connected(.openCode)],
            allPhasesAgentChoice: .init(profile: AgentProfile.claudeAgentACP.id),
            usesAllPhasesAgentChoice: false,
            phaseAgentChoices: [.execute: .init(profile: AgentProfile.claudeAgentACP.id)]
        ))

        #expect(model.selectableProfiles.map(\.id) == [AgentProfile.claudeAgentACP.id, AgentProfile.openCode.id])
        for target in [PhaseAgentTarget.allPhases, .phase(.execute)] {
            model.chooseAgentProfile(AgentProfile.codexACP.id, for: target)
            #expect(model.agentProfileID(for: target) == AgentProfile.claudeAgentACP.id)
            model.chooseAgentProfile(AgentProfile.openCode.id, for: target)
            #expect(model.agentProfileID(for: target) == AgentProfile.openCode.id)
        }
    }

    @Test func aChosenProfileThatDisconnectsIsKeptWithAWarning() async {
        let saved = LockIsolated<AppConfig?>(nil)
        let connects = LockIsolated<[AgentProfileConnectResult]>([.commandNotFound(command: "opencode"), .passed(models: .empty)])
        let model = model(
            AppConfig(
                agentProfiles: [connected(.openCode)],
                allPhasesAgentChoice: .init(profile: AgentProfile.openCode.id, model: "big-pickle"),
                usesAllPhasesAgentChoice: false,
                phaseAgentChoices: [.validate: .init(profile: AgentProfile.openCode.id, model: "big-pickle")]
            ),
            saved: saved
        ) { _ in connects.withValue { $0.removeFirst() } }
        #expect(model.disconnectedProfile(for: .allPhases) == nil)

        await model.connectProfile(model.profiles[0])

        for target in [PhaseAgentTarget.allPhases, .phase(.validate)] {
            #expect(model.agentProfileID(for: target) == AgentProfile.openCode.id)
            #expect(model.disconnectedProfile(for: target)?.id == AgentProfile.openCode.id)
            #expect(model.model(for: target) == "big-pickle")
        }
        #expect(saved.value?.phaseAgentChoices[.validate] == .init(profile: AgentProfile.openCode.id, model: "big-pickle"))
        #expect(!model.canSetUpPhases)

        await model.connectProfile(model.profiles[0])

        #expect(model.disconnectedProfile(for: .allPhases) == nil)
        #expect(model.disconnectedProfile(for: .phase(.validate)) == nil)
        #expect(model.agentProfileID(for: .phase(.validate)) == AgentProfile.openCode.id)
    }

    // MARK: - Phase Setup gate and auto-assign

    @Test func phaseSetupOpensOnlyOnceAProfileIsConnected() async {
        let model = model(AppConfig(agentProfiles: [.claudeAgentACP, .codexACP]))
        #expect(!model.canSetUpPhases)

        await model.connectProfile(model.profiles[1])

        #expect(model.canSetUpPhases)
    }

    @Test func theFirstProfileToConnectRunsAllPhasesOnTheAgentDefault() async {
        let saved = LockIsolated<AppConfig?>(nil)
        let model = model(AppConfig(agentProfiles: [.claudeAgentACP, .codexACP]), saved: saved) { _ in
            .passed(models: ConfigChoices(choices: [.init(value: "opus", name: "Opus 5.5")], defaultValue: "opus"))
        }

        await model.connectProfile(model.profiles[1])
        await model.connectProfile(model.profiles[0])

        #expect(saved.value?.allPhasesAgentChoice == .init(profile: AgentProfile.codexACP.id))
        #expect(model.agentProfileID(for: .allPhases) == AgentProfile.codexACP.id)
        #expect(model.model(for: .allPhases) == nil)
        #expect(model.effort(for: .allPhases) == nil)
        #expect(model.fastMode(for: .allPhases) == nil)
        // The Phases' own choices are left for "Use for all Phases" to seed.
        #expect(saved.value?.phaseAgentChoices.isEmpty == true)
    }

    @Test func connectingDoesntReplaceTheProfileForAllPhases() async {
        let saved = LockIsolated<AppConfig?>(nil)
        let model = model(
            AppConfig(agentProfiles: [.claudeAgentACP, .codexACP], allPhasesAgentChoice: .init(profile: AgentProfile.claudeAgentACP.id, model: "opus")),
            saved: saved
        ) { launch in
            launch == AgentProfile.claudeAgentACP.launch ? .notLoggedIn : .passed(models: .empty)
        }

        await model.connectProfile(model.profiles[0])
        await model.connectProfile(model.profiles[1])

        #expect(saved.value?.allPhasesAgentChoice == .init(profile: AgentProfile.claudeAgentACP.id, model: "opus"))
        #expect(model.disconnectedProfile(for: .allPhases)?.id == AgentProfile.claudeAgentACP.id)
    }

    @Test func aFailedConnectAssignsNothing() async {
        let saved = LockIsolated<AppConfig?>(nil)
        let model = model(AppConfig(agentProfiles: [.codexACP]), saved: saved) { _ in .notLoggedIn }

        await model.connectProfile(model.profiles[0])

        #expect(saved.value?.allPhasesAgentChoice == .init())
        #expect(!model.canSetUpPhases)
    }

    @Test func whilePhasesHaveTheirOwnChoicesConnectingFillsOnlyThoseWithoutAProfile() async {
        let saved = LockIsolated<AppConfig?>(nil)
        let model = model(
            AppConfig(
                agentProfiles: [connected(.claudeAgentACP), .codexACP],
                allPhasesAgentChoice: .init(profile: AgentProfile.claudeAgentACP.id),
                usesAllPhasesAgentChoice: false,
                phaseAgentChoices: [.design: .init(profile: AgentProfile.claudeAgentACP.id, model: "opus")]
            ),
            saved: saved
        )

        await model.connectProfile(model.profiles[1])

        let codex = PhaseAgentChoice(profile: AgentProfile.codexACP.id)
        #expect(saved.value?.allPhasesAgentChoice == .init(profile: AgentProfile.claudeAgentACP.id))
        #expect(saved.value?.phaseAgentChoices == [
            .design: .init(profile: AgentProfile.claudeAgentACP.id, model: "opus"),
            .allocate: codex, .execute: codex, .validate: codex,
        ])
    }

    // MARK: - Phase models

    private let claudeModels = ConfigChoices(
        choices: [
            .init(value: "opus", name: "Opus 5.5"),
            .init(value: "claude-fable-5-1[1m]", name: "Fable 5.1", description: "Requires usage credits"),
        ],
        defaultValue: "opus"
    )

    @Test func aPhaseStartsOnTheAgentDefaultAndItsChosenModelPersists() {
        let saved = LockIsolated<AppConfig?>(nil)
        let model = model(
            AppConfig(
                agentProfiles: [connected(.claudeAgentACP, models: claudeModels)],
                usesAllPhasesAgentChoice: false,
                phaseAgentChoices: [.design: .init(profile: AgentProfile.claudeAgentACP.id)]
            ),
            saved: saved
        )
        #expect(model.model(for: .phase(.design)) == nil)
        #expect(model.models(for: .phase(.design)) == claudeModels)

        model.chooseModel("claude-fable-5-1[1m]", for: .phase(.design))
        #expect(model.model(for: .phase(.design)) == "claude-fable-5-1[1m]")
        #expect(saved.value?.model(for: .design) == "claude-fable-5-1[1m]")

        model.chooseModel(nil, for: .phase(.design))
        #expect(saved.value?.phaseAgentChoices == [.design: .init(profile: AgentProfile.claudeAgentACP.id)])
    }

    @Test func loadPopulatesEachPhasesModel() {
        let model = model(AppConfig(
            agentProfiles: [connected(.claudeAgentACP, models: claudeModels)],
            usesAllPhasesAgentChoice: false,
            phaseAgentChoices: [.design: .init(profile: AgentProfile.claudeAgentACP.id, model: "opus")]
        ))
        #expect(model.model(for: .phase(.design)) == "opus")
        #expect(model.model(for: .phase(.execute)) == nil)
    }

    @Test func onlyAModelConnectingTheProfileFoundCanBeChosen() {
        let saved = LockIsolated<AppConfig?>(nil)
        let model = model(
            AppConfig(
                agentProfiles: [connected(.claudeAgentACP, models: claudeModels)],
                usesAllPhasesAgentChoice: false,
                phaseAgentChoices: [.design: .init(profile: AgentProfile.claudeAgentACP.id)]
            ),
            saved: saved
        )

        model.chooseModel("gpt-6-luna", for: .phase(.design))
        // No profile for Execute, so no models to choose from.
        model.chooseModel("opus", for: .phase(.execute))

        #expect(model.model(for: .phase(.design)) == nil)
        #expect(model.model(for: .phase(.execute)) == nil)
        #expect(saved.value == nil)
    }

    @Test func aPhaseWithoutAConnectedProfileHasNoModels() {
        let model = model(AppConfig(
            agentProfiles: [.openCode],
            usesAllPhasesAgentChoice: false,
            phaseAgentChoices: [.validate: .init(profile: AgentProfile.openCode.id)]
        ))
        #expect(model.models(for: .phase(.validate)) == nil)
        #expect(model.models(for: .phase(.design)) == nil)
    }

    @Test func switchingAPhasesProfilePutsItBackOnTheAgentDefault() {
        let saved = LockIsolated<AppConfig?>(nil)
        let model = model(
            AppConfig(
                agentProfiles: [connected(.claudeAgentACP, models: claudeModels), connected(.codexACP)],
                usesAllPhasesAgentChoice: false,
                phaseAgentChoices: [
                    .design: .init(profile: AgentProfile.claudeAgentACP.id, model: "opus"),
                    .execute: .init(profile: AgentProfile.claudeAgentACP.id, model: "opus"),
                ]
            ),
            saved: saved
        )

        // Choosing the same profile again keeps the model.
        model.chooseAgentProfile(AgentProfile.claudeAgentACP.id, for: .phase(.execute))
        #expect(model.model(for: .phase(.execute)) == "opus")

        model.chooseAgentProfile(AgentProfile.codexACP.id, for: .phase(.design))
        #expect(model.model(for: .phase(.design)) == nil)
        #expect(saved.value?.phaseAgentChoices == [
            .design: .init(profile: AgentProfile.codexACP.id),
            .execute: .init(profile: AgentProfile.claudeAgentACP.id, model: "opus"),
        ])
    }

    @Test func deletingAProfileClearsTheModelsOfThePhasesThatUsedIt() {
        let saved = LockIsolated<AppConfig?>(nil)
        let model = model(
            AppConfig(
                agentProfiles: [connected(.claudeAgentACP, models: claudeModels), connected(.codexACP, models: claudeModels)],
                usesAllPhasesAgentChoice: false,
                phaseAgentChoices: [
                    .design: .init(profile: AgentProfile.claudeAgentACP.id, model: "opus"),
                    .execute: .init(profile: AgentProfile.codexACP.id, model: "opus"),
                ]
            ),
            saved: saved
        )

        model.deleteProfile(model.profiles[0])

        #expect(model.model(for: .phase(.design)) == nil)
        #expect(saved.value?.phaseAgentChoices == [
            .design: .init(profile: AgentProfile.codexACP.id),
            .execute: .init(profile: AgentProfile.codexACP.id, model: "opus"),
        ])
    }

    @Test func updatingAConnectionPutsAModelTheAgentNoLongerOffersBackOnTheAgentDefault() async {
        let saved = LockIsolated<AppConfig?>(nil)
        let model = model(
            AppConfig(
                agentProfiles: [connected(.claudeAgentACP, models: claudeModels), connected(.codexACP, models: claudeModels)],
                allPhasesAgentChoice: .init(profile: AgentProfile.claudeAgentACP.id, model: "claude-fable-5-1[1m]"),
                usesAllPhasesAgentChoice: false,
                phaseAgentChoices: [
                    .design: .init(profile: AgentProfile.claudeAgentACP.id, model: "claude-fable-5-1[1m]"),
                    .execute: .init(profile: AgentProfile.claudeAgentACP.id, model: "opus"),
                    .validate: .init(profile: AgentProfile.codexACP.id, model: "claude-fable-5-1[1m]"),
                ]
            ),
            saved: saved
        ) { _ in .passed(models: ConfigChoices(choices: [.init(value: "opus", name: "Opus 5.5")], defaultValue: "opus")) }

        await model.connectProfile(model.profiles[0])

        #expect(model.model(for: .allPhases) == nil)
        #expect(model.model(for: .phase(.design)) == nil)
        #expect(saved.value?.allPhasesAgentChoice == .init(profile: AgentProfile.claudeAgentACP.id))
        // Connecting also gives the profile to each Phase that had none.
        #expect(saved.value?.phaseAgentChoices == [
            .allocate: .init(profile: AgentProfile.claudeAgentACP.id),
            .design: .init(profile: AgentProfile.claudeAgentACP.id),
            .execute: .init(profile: AgentProfile.claudeAgentACP.id, model: "opus"),
            // Codex didn't reconnect, so its choice is left alone.
            .validate: .init(profile: AgentProfile.codexACP.id, model: "claude-fable-5-1[1m]"),
        ])
    }

    @Test func aFailedConnectLeavesTheChoicesAsTheyWere() async {
        let saved = LockIsolated<AppConfig?>(nil)
        let allPhases = PhaseAgentChoice(profile: AgentProfile.claudeAgentACP.id, model: "claude-fable-5-1[1m]", effort: "max", fastMode: "on")
        let design = PhaseAgentChoice(profile: AgentProfile.claudeAgentACP.id, model: "opus", effort: "max", fastMode: "on")
        let model = model(
            AppConfig(
                agentProfiles: [connected(.claudeAgentACP, models: claudeModels)],
                allPhasesAgentChoice: allPhases,
                usesAllPhasesAgentChoice: false,
                phaseAgentChoices: [.design: design]
            ),
            saved: saved
        ) { _ in .notLoggedIn }

        await model.connectProfile(model.profiles[0])

        #expect(saved.value?.allPhasesAgentChoice == allPhases)
        #expect(saved.value?.phaseAgentChoices == [.design: design])
    }

    // MARK: - Phase Effort

    nonisolated private static let lowHigh = ConfigChoices(choices: [.init(value: "low", name: "Low"), .init(value: "high", name: "High")], defaultValue: "high")
    nonisolated private static let lowHighMax = ConfigChoices(
        choices: [.init(value: "low", name: "Low"), .init(value: "high", name: "High"), .init(value: "max", name: "Max")],
        defaultValue: "high"
    )

    /// Low and High on the agent's default model, Low, High and Max on Opus, and no Effort on Fable.
    private let claudeOptions = PerModelOptions(
        agentDefault: ModelOptions(effort: Self.lowHigh),
        models: ["opus": ModelOptions(effort: Self.lowHighMax), "claude-fable-5-1[1m]": ModelOptions()]
    )

    /// A Settings model whose Design Phase runs Claude, connected with ``claudeOptions``, on `model` and
    /// `effort`.
    private func effortModel(model: String? = "opus", effort: String? = nil, saved: LockIsolated<AppConfig?> = LockIsolated(nil)) -> AgentSettingsModel {
        self.model(
            AppConfig(
                agentProfiles: [connected(.claudeAgentACP, models: claudeModels, modelOptions: claudeOptions), connected(.codexACP)],
                usesAllPhasesAgentChoice: false,
                phaseAgentChoices: [.design: .init(profile: AgentProfile.claudeAgentACP.id, model: model, effort: effort)]
            ),
            saved: saved
        )
    }

    @Test func theEffortOptionsAreTheChosenModels() {
        #expect(effortModel(model: "opus").modelOptions(for: .phase(.design)) == ModelOptions(effort: Self.lowHighMax))
        #expect(effortModel(model: nil).modelOptions(for: .phase(.design)) == ModelOptions(effort: Self.lowHigh))
        #expect(effortModel(model: "claude-fable-5-1[1m]").modelOptions(for: .phase(.design)) == ModelOptions())
        #expect(effortModel().modelOptions(for: .phase(.execute)) == nil)
    }


    @Test func aPhasesChosenEffortPersists() {
        let saved = LockIsolated<AppConfig?>(nil)
        let model = effortModel(saved: saved)
        #expect(model.effort(for: .phase(.design)) == nil)

        model.chooseEffort("max", for: .phase(.design))
        #expect(model.effort(for: .phase(.design)) == "max")
        #expect(saved.value?.phaseAgentChoices[.design] == .init(profile: AgentProfile.claudeAgentACP.id, model: "opus", effort: "max"))

        model.chooseEffort(nil, for: .phase(.design))
        #expect(saved.value?.phaseAgentChoices[.design] == .init(profile: AgentProfile.claudeAgentACP.id, model: "opus"))
    }

    @Test func onlyAnEffortTheModelOffersCanBeChosen() {
        let saved = LockIsolated<AppConfig?>(nil)
        let model = effortModel(model: nil, saved: saved)

        // The agent's default model offers only Low and High.
        model.chooseEffort("max", for: .phase(.design))
        // No profile for Execute, so no Effort to choose from.
        model.chooseEffort("low", for: .phase(.execute))

        #expect(model.effort(for: .phase(.design)) == nil)
        #expect(model.effort(for: .phase(.execute)) == nil)
        #expect(saved.value == nil)
    }

    @Test func switchingModelsKeepsTheEffortOnlyWhileTheNewModelOffersIt() {
        let model = effortModel(model: "opus", effort: "high")

        model.chooseModel(nil, for: .phase(.design))
        #expect(model.effort(for: .phase(.design)) == "high")

        model.chooseModel("opus", for: .phase(.design))
        model.chooseEffort("max", for: .phase(.design))
        model.chooseModel(nil, for: .phase(.design))
        #expect(model.effort(for: .phase(.design)) == nil)

        model.chooseModel("opus", for: .phase(.design))
        model.chooseEffort("low", for: .phase(.design))
        model.chooseModel("claude-fable-5-1[1m]", for: .phase(.design))
        #expect(model.effort(for: .phase(.design)) == nil)
    }

    @Test func changingOrDeletingThePhasesProfileClearsItsEffort() {
        let model = effortModel(effort: "max")
        model.chooseAgentProfile(AgentProfile.codexACP.id, for: .phase(.design))
        #expect(model.effort(for: .phase(.design)) == nil)

        let deleting = effortModel(effort: "max")
        deleting.deleteProfile(deleting.profiles[0])
        #expect(deleting.effort(for: .phase(.design)) == nil)
    }

    @Test func updatingAConnectionPutsAnEffortTheModelNoLongerOffersBackOnTheAgentDefault() async {
        let models = claudeModels
        let saved = LockIsolated<AppConfig?>(nil)
        let model = model(
            AppConfig(
                agentProfiles: [connected(.claudeAgentACP, models: claudeModels, modelOptions: claudeOptions)],
                allPhasesAgentChoice: .init(profile: AgentProfile.claudeAgentACP.id, model: "opus", effort: "max"),
                usesAllPhasesAgentChoice: false,
                phaseAgentChoices: [
                    .design: .init(profile: AgentProfile.claudeAgentACP.id, model: "opus", effort: "max"),
                    .execute: .init(profile: AgentProfile.claudeAgentACP.id, model: "opus", effort: "high"),
                    // The agent's default model drops Low.
                    .validate: .init(profile: AgentProfile.claudeAgentACP.id, effort: "low"),
                ]
            ),
            saved: saved
        ) { _ in
            .passed(models: models, modelOptions: PerModelOptions(
                agentDefault: ModelOptions(effort: ConfigChoices(choices: [.init(value: "high", name: "High")], defaultValue: "high")),
                models: ["opus": ModelOptions(effort: Self.lowHigh)]
            ))
        }

        await model.connectProfile(model.profiles[0])

        #expect(model.effort(for: .allPhases) == nil)
        #expect(model.effort(for: .phase(.design)) == nil)
        #expect(saved.value?.allPhasesAgentChoice == .init(profile: AgentProfile.claudeAgentACP.id, model: "opus"))
        // Connecting also gives the profile to each Phase that had none.
        #expect(saved.value?.phaseAgentChoices == [
            .allocate: .init(profile: AgentProfile.claudeAgentACP.id),
            .design: .init(profile: AgentProfile.claudeAgentACP.id, model: "opus"),
            .execute: .init(profile: AgentProfile.claudeAgentACP.id, model: "opus", effort: "high"),
            .validate: .init(profile: AgentProfile.claudeAgentACP.id),
        ])
    }

    // MARK: - Phase Fast mode

    nonisolated private static let onOff = ConfigChoices(choices: [.init(value: "on", name: "On"), .init(value: "off", name: "Off")], defaultValue: "off")

    /// Claude-shaped: Effort and Fast mode on the agent's default model and on Opus, and neither on Fable.
    private let claudeFastOptions = PerModelOptions(
        agentDefault: ModelOptions(effort: Self.lowHigh, fastMode: Self.onOff),
        models: ["opus": ModelOptions(effort: Self.lowHighMax, fastMode: Self.onOff), "claude-fable-5-1[1m]": ModelOptions()]
    )

    /// A Settings model whose Design Phase runs Claude, connected with ``claudeFastOptions``, on `model`,
    /// `effort` and `fastMode`, and whose Execute Phase runs Codex, which offers Effort alone.
    private func fastModeModel(
        model: String? = "opus",
        effort: String? = nil,
        fastMode: String? = nil,
        saved: LockIsolated<AppConfig?> = LockIsolated(nil)
    ) -> AgentSettingsModel {
        let codexOptions = PerModelOptions(agentDefault: ModelOptions(effort: Self.lowHigh))
        return self.model(
            AppConfig(
                agentProfiles: [
                    connected(.claudeAgentACP, models: claudeModels, modelOptions: claudeFastOptions),
                    connected(.codexACP, models: .empty, modelOptions: codexOptions),
                ],
                usesAllPhasesAgentChoice: false,
                phaseAgentChoices: [
                    .design: .init(profile: AgentProfile.claudeAgentACP.id, model: model, effort: effort, fastMode: fastMode),
                    .execute: .init(profile: AgentProfile.codexACP.id),
                ]
            ),
            saved: saved
        )
    }

    @Test func aClaudeShapedProfileOffersFastModeAndACodexShapedOneDoesnt() {
        let model = fastModeModel()
        #expect(model.modelOptions(for: .phase(.design))?.fastMode == Self.onOff)
        #expect(model.modelOptions(for: .phase(.execute))?.effort == Self.lowHigh)
        #expect(model.modelOptions(for: .phase(.execute))?.fastMode == nil)
    }

    @Test func aPhasesChosenFastModePersists() {
        let saved = LockIsolated<AppConfig?>(nil)
        let model = fastModeModel(effort: "max", saved: saved)
        #expect(model.fastMode(for: .phase(.design)) == nil)

        model.chooseFastMode("on", for: .phase(.design))
        #expect(model.fastMode(for: .phase(.design)) == "on")
        #expect(
            saved.value?.phaseAgentChoices[.design]
                == .init(profile: AgentProfile.claudeAgentACP.id, model: "opus", effort: "max", fastMode: "on")
        )

        model.chooseFastMode(nil, for: .phase(.design))
        #expect(saved.value?.phaseAgentChoices[.design] == .init(profile: AgentProfile.claudeAgentACP.id, model: "opus", effort: "max"))
    }

    @Test func onlyAFastModeTheModelOffersCanBeChosen() {
        let saved = LockIsolated<AppConfig?>(nil)
        let model = fastModeModel(model: "claude-fable-5-1[1m]", saved: saved)

        // Fable offers no Fast mode, and neither does Codex.
        model.chooseFastMode("on", for: .phase(.design))
        model.chooseFastMode("on", for: .phase(.execute))

        #expect(model.fastMode(for: .phase(.design)) == nil)
        #expect(model.fastMode(for: .phase(.execute)) == nil)
        #expect(saved.value == nil)
    }

    @Test func switchingModelsKeepsFastModeOnlyWhileTheNewModelOffersIt() {
        let model = fastModeModel(model: "opus", fastMode: "on")

        model.chooseModel(nil, for: .phase(.design))
        #expect(model.fastMode(for: .phase(.design)) == "on")

        model.chooseModel("claude-fable-5-1[1m]", for: .phase(.design))
        #expect(model.fastMode(for: .phase(.design)) == nil)
    }

    @Test func changingOrDeletingThePhasesProfileClearsItsFastMode() {
        let model = fastModeModel(fastMode: "on")
        model.chooseAgentProfile(AgentProfile.codexACP.id, for: .phase(.design))
        #expect(model.fastMode(for: .phase(.design)) == nil)

        let deleting = fastModeModel(fastMode: "on")
        deleting.deleteProfile(deleting.profiles[0])
        #expect(deleting.fastMode(for: .phase(.design)) == nil)
    }

    @Test func updatingAConnectionPutsAFastModeTheModelNoLongerOffersBackOnTheAgentDefault() async {
        let models = claudeModels
        let saved = LockIsolated<AppConfig?>(nil)
        let model = model(
            AppConfig(
                agentProfiles: [connected(.claudeAgentACP, models: claudeModels, modelOptions: claudeFastOptions)],
                allPhasesAgentChoice: .init(profile: AgentProfile.claudeAgentACP.id, model: "opus", fastMode: "on"),
                usesAllPhasesAgentChoice: false,
                phaseAgentChoices: [
                    .design: .init(profile: AgentProfile.claudeAgentACP.id, model: "opus", fastMode: "on"),
                    .execute: .init(profile: AgentProfile.claudeAgentACP.id, model: "opus", fastMode: "off"),
                ]
            ),
            saved: saved
        ) { _ in
            .passed(models: models, modelOptions: PerModelOptions(models: [
                "opus": ModelOptions(fastMode: ConfigChoices(choices: [.init(value: "off", name: "Off")], defaultValue: "off")),
            ]))
        }

        await model.connectProfile(model.profiles[0])

        #expect(model.fastMode(for: .allPhases) == nil)
        #expect(model.fastMode(for: .phase(.design)) == nil)
        #expect(saved.value?.allPhasesAgentChoice == .init(profile: AgentProfile.claudeAgentACP.id, model: "opus"))
        // Connecting also gives the profile to each Phase that had none.
        #expect(saved.value?.phaseAgentChoices == [
            .allocate: .init(profile: AgentProfile.claudeAgentACP.id),
            .design: .init(profile: AgentProfile.claudeAgentACP.id, model: "opus"),
            .execute: .init(profile: AgentProfile.claudeAgentACP.id, model: "opus", fastMode: "off"),
            .validate: .init(profile: AgentProfile.claudeAgentACP.id),
        ])
    }

    // MARK: - Use for all Phases

    /// A Settings model whose choice for all Phases is Claude, connected with ``claudeFastOptions``, on
    /// `model`, `effort` and `fastMode`; Codex is connected too, and offers Effort alone.
    private func allPhasesModel(
        model: String? = "opus",
        effort: String? = nil,
        fastMode: String? = nil,
        phaseAgentChoices: [PhaseKind: PhaseAgentChoice] = [:],
        saved: LockIsolated<AppConfig?> = LockIsolated(nil)
    ) -> AgentSettingsModel {
        self.model(
            AppConfig(
                agentProfiles: [
                    connected(.claudeAgentACP, models: claudeModels, modelOptions: claudeFastOptions),
                    connected(.codexACP, models: .empty, modelOptions: PerModelOptions(agentDefault: ModelOptions(effort: Self.lowHigh))),
                    .openCode,
                ],
                allPhasesAgentChoice: .init(profile: AgentProfile.claudeAgentACP.id, model: model, effort: effort, fastMode: fastMode),
                phaseAgentChoices: phaseAgentChoices
            ),
            saved: saved
        )
    }

    @Test func useForAllPhasesIsOnByDefault() {
        let model = model(AppConfig(agentProfiles: []))
        #expect(model.usesAllPhasesChoice)
    }

    @Test func turningUseForAllPhasesOffStartsEachPhaseOnACopyOfTheChoiceForAllPhases() {
        let saved = LockIsolated<AppConfig?>(nil)
        let model = allPhasesModel(effort: "max", saved: saved)

        model.useAllPhasesChoice(false)

        #expect(!model.usesAllPhasesChoice)
        #expect(saved.value?.usesAllPhasesAgentChoice == false)
        let shared = PhaseAgentChoice(profile: AgentProfile.claudeAgentACP.id, model: "opus", effort: "max")
        #expect(saved.value?.phaseAgentChoices == [.design: shared, .allocate: shared, .execute: shared, .validate: shared])
        for phase in AppConfig.choosablePhases {
            #expect(model.agentProfileID(for: .phase(phase)) == AgentProfile.claudeAgentACP.id)
            #expect(model.model(for: .phase(phase)) == "opus")
            #expect(model.effort(for: .phase(phase)) == "max")
        }
    }

    @Test func turningUseForAllPhasesBackOnKeepsEachPhasesChoiceForTheNextTimeItIsOff() {
        let saved = LockIsolated<AppConfig?>(nil)
        let remembered = PhaseAgentChoice(profile: AgentProfile.codexACP.id)
        let model = allPhasesModel(phaseAgentChoices: [.execute: remembered], saved: saved)

        model.useAllPhasesChoice(false)
        #expect(model.agentProfileID(for: .phase(.execute)) == AgentProfile.codexACP.id)
        model.chooseModel(nil, for: .phase(.design))
        let edited = saved.value?.phaseAgentChoices

        model.useAllPhasesChoice(true)
        #expect(model.usesAllPhasesChoice)
        #expect(saved.value?.usesAllPhasesAgentChoice == true)
        #expect(saved.value?.phaseAgentChoices == edited)

        model.chooseModel("claude-fable-5-1[1m]", for: .allPhases)
        model.useAllPhasesChoice(false)
        #expect(saved.value?.phaseAgentChoices == edited)
        #expect(model.model(for: .phase(.design)) == nil)
        #expect(model.model(for: .phase(.allocate)) == "opus")
        #expect(model.agentProfileID(for: .phase(.execute)) == AgentProfile.codexACP.id)
    }

    @Test func aDisconnectedProfileCantBeChosenForAllPhases() {
        let saved = LockIsolated<AppConfig?>(nil)
        let model = allPhasesModel(saved: saved)

        model.chooseAgentProfile(AgentProfile.openCode.id, for: .allPhases)

        #expect(model.agentProfileID(for: .allPhases) == AgentProfile.claudeAgentACP.id)
        #expect(saved.value == nil)
    }

    @Test func switchingTheProfileForAllPhasesPutsItBackOnTheAgentDefault() {
        let saved = LockIsolated<AppConfig?>(nil)
        let model = allPhasesModel(effort: "max", fastMode: "on", saved: saved)

        model.chooseAgentProfile(AgentProfile.claudeAgentACP.id, for: .allPhases)
        #expect(model.model(for: .allPhases) == "opus")

        model.chooseAgentProfile(AgentProfile.codexACP.id, for: .allPhases)
        #expect(model.model(for: .allPhases) == nil)
        #expect(model.effort(for: .allPhases) == nil)
        #expect(model.fastMode(for: .allPhases) == nil)
        #expect(saved.value?.allPhasesAgentChoice == .init(profile: AgentProfile.codexACP.id))
    }

    @Test func switchingTheModelForAllPhasesKeepsTheEffortAndFastModeOnlyWhileTheNewModelOffersThem() {
        let saved = LockIsolated<AppConfig?>(nil)
        let model = allPhasesModel(effort: "high", fastMode: "on", saved: saved)

        model.chooseModel(nil, for: .allPhases)
        #expect(model.effort(for: .allPhases) == "high")
        #expect(model.fastMode(for: .allPhases) == "on")

        model.chooseModel("claude-fable-5-1[1m]", for: .allPhases)
        #expect(model.effort(for: .allPhases) == nil)
        #expect(model.fastMode(for: .allPhases) == nil)
        #expect(saved.value?.allPhasesAgentChoice == .init(profile: AgentProfile.claudeAgentACP.id, model: "claude-fable-5-1[1m]"))
    }

    @Test func onlyAnEffortAndFastModeTheModelOffersCanBeChosenForAllPhases() {
        let saved = LockIsolated<AppConfig?>(nil)
        let model = allPhasesModel(model: "claude-fable-5-1[1m]", saved: saved)

        model.chooseEffort("high", for: .allPhases)
        model.chooseFastMode("on", for: .allPhases)
        #expect(saved.value == nil)

        model.chooseModel("opus", for: .allPhases)
        model.chooseEffort("max", for: .allPhases)
        model.chooseFastMode("on", for: .allPhases)
        #expect(
            saved.value?.allPhasesAgentChoice
                == .init(profile: AgentProfile.claudeAgentACP.id, model: "opus", effort: "max", fastMode: "on")
        )
    }

    @Test func thePhaseSetupSummaryNamesTheProfileAndModelForAllPhases() {
        #expect(allPhasesModel().phaseSetupSummary == "All Phases · Claude · Opus 5.5")
        #expect(allPhasesModel(model: nil).phaseSetupSummary == "All Phases · Claude · Agent default")
        #expect(model(AppConfig(agentProfiles: [])).phaseSetupSummary == "All Phases")

        let perPhase = allPhasesModel()
        perPhase.useAllPhasesChoice(false)
        #expect(perPhase.phaseSetupSummary == "Per Phase")
    }
}
