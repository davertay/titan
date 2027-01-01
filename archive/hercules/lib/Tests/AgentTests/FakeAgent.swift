import ACP
import Foundation
import Store
import Testing

@testable import Agent

/// Builds Agent profiles that start the fake ACP agent on a script, and the scripts themselves. The
/// script format is documented in `Sources/FakeACPAgent/README.md`; scripts are built here rather than
/// kept as files so a step can match on a path only known at run time.
enum FakeAgent {
    /// The fake agent is built with the test bundle, since the test target depends on it.
    static let executable: URL = {
        // Beside the test bundle's resources under the native build system; Swift Build nests the
        // resources inside the `.xctest` bundle, a few levels below the products directory.
        let beside = Bundle.module.bundleURL.deletingLastPathComponent()
        var directory = beside
        for _ in 0..<5 {
            let candidate = directory.appending(path: "FakeACPAgent")
            if FileManager.default.isExecutableFile(atPath: candidate.path) { return candidate }
            directory.deleteLastPathComponent()
        }
        return beside.appending(path: "FakeACPAgent")
    }()

    /// A connected profile that starts the fake agent on `steps`.
    static func profile(_ steps: [JSONValue], name: String = "Fake", connected: Bool = true) throws -> AgentProfile {
        try profile(script: ["steps": .array(steps)], name: name, connected: connected)
    }

    /// A connected profile that starts the fake agent on the next of `launches` each time
    /// it is started.
    static func profile(launches: [[JSONValue]]) throws -> AgentProfile {
        try profile(script: ["launches": .array(launches.map(JSONValue.array))])
    }

    private static func profile(script json: JSONValue, name: String = "Fake", connected: Bool = true) throws -> AgentProfile {
        try #require(FileManager.default.isExecutableFile(atPath: executable.path), "FakeACPAgent not built at \(executable.path)")
        let script = FileManager.default.temporaryDirectory.appending(path: "fake-agent-\(UUID().uuidString).json")
        try json.serialized().write(to: script)
        var profile = AgentProfile(
            name: name,
            command: executable.path,
            arguments: ["--script", script.path, "--pids", script.path + ".pids"]
        )
        if connected { profile.recordConnect(of: profile.launch, result: .passed(models: .empty)) }
        return profile
    }

    /// The ids of the processes started from `profile`, a profile built from steps or launches, oldest
    /// first.
    static func processIDs(of profile: AgentProfile) throws -> [pid_t] {
        let file = try #require(profile.arguments.last)
        return try String(contentsOfFile: file, encoding: .utf8)
            .split(separator: "\n")
            .map { try #require(pid_t($0)) }
    }

    /// The id of the process last started from `profile`.
    static func processID(of profile: AgentProfile) throws -> pid_t {
        try #require(try processIDs(of: profile).last)
    }

    /// Whether the process `pid` is still running. A process that has exited but not yet been reaped
    /// still counts; the connection manager reaps its agents before it reports them closed.
    static func isRunning(_ pid: pid_t) -> Bool {
        kill(pid, 0) == 0
    }

    /// A connected profile that starts the fake agent on one of the `Fixtures/ACP` scripts.
    static func profile(fixture: String) throws -> AgentProfile {
        let script = try #require(Bundle.module.url(forResource: fixture, withExtension: "json", subdirectory: "Fixtures/ACP"))
        var profile = AgentProfile(name: "Fake", command: executable.path, arguments: ["--script", script.path])
        profile.recordConnect(of: profile.launch, result: .passed(models: .empty))
        return profile
    }

    // MARK: Steps

    static let sessionID = "agent-session-1"

    /// `initialize`, answered by an agent with every capability a Session needs. It reopens Sessions with
    /// `session/resume` when `resume`, offers `session/load` when `load`, and takes extra directories
    /// when `extraDirectories`.
    static func initialize(resume: Bool = true, load: Bool = false, extraDirectories: Bool = true) -> [JSONValue] {
        var sessionCapabilities: [String: JSONValue] = [:]
        if extraDirectories { sessionCapabilities["additionalDirectories"] = [:] }
        if resume { sessionCapabilities["resume"] = [:] }
        return [
            ["expectRequest": ["method": "initialize", "params": ["protocolVersion": 1]]],
            [
                "respond": [
                    "to": "initialize",
                    "result": [
                        "protocolVersion": 1,
                        "agentCapabilities": [
                            "loadSession": .bool(load),
                            "sessionCapabilities": .object(sessionCapabilities),
                        ],
                        "authMethods": [],
                    ],
                ],
            ],
        ]
    }

    /// `session/new`, matched against `params` and answered with ``sessionID``. With `models`, the answer
    /// offers them as the values of a `model` option whose id is `modelOptionID`, the first being current.
    static func newSession(params: JSONValue? = nil, models: [String]? = nil, modelOptionID: String = "model") -> [JSONValue] {
        newSession(params: params, configOptions: models.map { [selectOption(id: modelOptionID, category: "model", values: $0)] })
    }

    /// `session/new`, matched against `params` and answered with ``sessionID`` and, when given,
    /// `configOptions`.
    static func newSession(params: JSONValue? = nil, configOptions: JSONValue?) -> [JSONValue] {
        var expect: [String: JSONValue] = ["method": "session/new"]
        expect["params"] = params
        var result: [String: JSONValue] = ["sessionId": .string(sessionID)]
        result["configOptions"] = configOptions
        return [
            ["expectRequest": .object(expect)],
            ["respond": ["to": "session/new", "result": .object(result)]],
        ]
    }

    /// A select config option whose id is `id`, in `category`, offering `values`, each named after its
    /// value capitalized, with `current` — the first value when `nil` — as its current value.
    static func selectOption(id: String, category: String, values: [String], current: String? = nil) -> JSONValue {
        [
            "id": .string(id),
            "name": .string(id.capitalized),
            "category": .string(category),
            "type": "select",
            "currentValue": .string(current ?? values.first ?? ""),
            "options": .array(values.map { ["value": .string($0), "name": .string($0.capitalized)] }),
        ]
    }

    /// The answer reopening a Session, offering `models` as ``newSession(params:models:modelOptionID:)``'s
    /// does when given.
    private static func reopenResult(models: [String]?, modelOptionID: String) -> JSONValue {
        reopenResult(configOptions: models.map { [selectOption(id: modelOptionID, category: "model", values: $0)] })
    }

    /// The answer reopening a Session, with `configOptions` when given.
    private static func reopenResult(configOptions: JSONValue?) -> JSONValue {
        var result: [String: JSONValue] = [:]
        result["configOptions"] = configOptions
        return .object(result)
    }

    /// The handshake and `session/new`: everything before a Session's first prompt. With `models`, the
    /// agent offers them: see ``newSession(params:models:modelOptionID:)``.
    static func opening(newSessionParams: JSONValue? = nil, models: [String]? = nil, modelOptionID: String = "model") -> [JSONValue] {
        initialize() + newSession(params: newSessionParams, models: models, modelOptionID: modelOptionID)
    }

    /// `session/set_config_option` putting ``sessionID`` on `model`, through the option `optionID`, which
    /// the agent accepts, answering with `configOptions` — or, when `refusing`, answers with an error.
    static func setModel(
        _ model: String,
        optionID: String = "model",
        refusing: Bool = false,
        configOptions: JSONValue = []
    ) -> [JSONValue] {
        setConfigOption(optionID, to: model, refusal: refusing ? "Unknown model" : nil, configOptions: configOptions)
    }

    /// `session/set_config_option` setting ``sessionID``'s Effort to `effort`, through the option
    /// `optionID`, which the agent accepts, answering with `configOptions` — or, when `refusing`, answers
    /// with an error.
    static func setEffort(
        _ effort: String,
        optionID: String = "effort",
        refusing: Bool = false,
        configOptions: JSONValue = []
    ) -> [JSONValue] {
        setConfigOption(optionID, to: effort, refusal: refusing ? "Unknown effort" : nil, configOptions: configOptions)
    }

    /// `session/set_config_option` setting ``sessionID``'s Fast mode to `fastMode`, through the option
    /// `optionID`, which the agent accepts, answering with `configOptions` — or, when `refusing`, answers
    /// with an error.
    static func setFastMode(
        _ fastMode: String,
        optionID: String = "fast",
        refusing: Bool = false,
        configOptions: JSONValue = []
    ) -> [JSONValue] {
        setConfigOption(optionID, to: fastMode, refusal: refusing ? "Fast mode unavailable" : nil, configOptions: configOptions)
    }

    /// `session/set_config_option` setting ``sessionID``'s option `optionID` to `value`, answered with
    /// `configOptions` — or, given a `refusal`, with an error carrying it.
    private static func setConfigOption(
        _ optionID: String,
        to value: String,
        refusal: String?,
        configOptions: JSONValue
    ) -> [JSONValue] {
        let method = "session/set_config_option"
        let respond: JSONValue = if let refusal {
            ["respond": ["to": .string(method), "error": ["code": -32602, "message": .string(refusal)]]]
        } else {
            ["respond": ["to": .string(method), "result": ["configOptions": configOptions]]]
        }
        return [expectSetConfigOption(optionID, to: value), respond]
    }

    /// A `session/set_config_option` putting ``sessionID`` on `model` through the option `optionID`.
    static func expectSetModel(_ model: String, optionID: String = "model") -> JSONValue {
        expectSetConfigOption(optionID, to: model)
    }

    /// A `session/set_config_option` setting ``sessionID``'s option `optionID` to `value`.
    static func expectSetConfigOption(_ optionID: String, to value: String) -> JSONValue {
        [
            "expectRequest": [
                "method": "session/set_config_option",
                "params": ["sessionId": .string(sessionID), "configId": .string(optionID), "value": .string(value)],
            ],
        ]
    }

    /// The handshake of an agent offering both `session/resume` and `session/load`, then `session/resume`
    /// of ``sessionID``: everything before a reconnected Session's next prompt. With `models`, the answer
    /// offers them as ``newSession(params:models:modelOptionID:)``'s does.
    static func resuming(models: [String]? = nil, modelOptionID: String = "model") -> [JSONValue] {
        resuming(configOptions: models.map { [selectOption(id: modelOptionID, category: "model", values: $0)] })
    }

    /// ``resuming(models:modelOptionID:)``, its answer offering `configOptions` when given.
    static func resuming(configOptions: JSONValue?) -> [JSONValue] {
        initialize(resume: true, load: true) + [
            ["expectRequest": ["method": "session/resume", "params": ["sessionId": .string(sessionID)]]],
            ["respond": ["to": "session/resume", "result": reopenResult(configOptions: configOptions)]],
        ]
    }

    /// The handshake of an agent offering only `session/load`, then `session/load` of ``sessionID``,
    /// which replays `history` before answering. With `models`, the answer offers them as
    /// ``newSession(params:models:modelOptionID:)``'s does.
    static func loading(replaying history: [JSONValue] = [], models: [String]? = nil, modelOptionID: String = "model") -> [JSONValue] {
        initialize(resume: false, load: true)
            + [["expectRequest": ["method": "session/load", "params": ["sessionId": .string(sessionID)]]]]
            + history
            + [["respond": ["to": "session/load", "result": reopenResult(models: models, modelOptionID: modelOptionID)]]]
    }

    /// A `session/prompt` whose text is `text`. With `preamble`, the text is led by a block of Hercules's
    /// own, whatever it says — a Session's first Turn, or a later one whose setup changed (ADR 0013).
    static func expectPrompt(_ text: String, preamble: Bool = false) -> JSONValue {
        let lead: [JSONValue] = preamble ? [["type": "text"]] : []
        return expectPrompt(lead + [["type": "text", "text": .string(text)]])
    }

    /// A `session/prompt` whose content blocks match `prompt`.
    static func expectPrompt(_ prompt: [JSONValue]) -> JSONValue {
        [
            "expectRequest": [
                "method": "session/prompt",
                "params": ["sessionId": .string(sessionID), "prompt": .array(prompt)],
            ],
        ]
    }

    static func endTurn(_ stopReason: String = "end_turn") -> JSONValue {
        ["respond": ["to": "session/prompt", "result": ["stopReason": .string(stopReason)]]]
    }

    static func update(_ update: JSONValue) -> JSONValue {
        ["notify": ["method": "session/update", "params": ["sessionId": .string(sessionID), "update": update]]]
    }

    static func messageChunk(_ text: String) -> JSONValue {
        update(["sessionUpdate": "agent_message_chunk", "content": ["type": "text", "text": .string(text)]])
    }

    static func thoughtChunk(_ text: String) -> JSONValue {
        update(["sessionUpdate": "agent_thought_chunk", "content": ["type": "text", "text": .string(text)]])
    }

    static let hang: JSONValue = ["hang": [:]]
}
