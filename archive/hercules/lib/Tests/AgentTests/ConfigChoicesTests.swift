import ACP
import Foundation
import Testing

@testable import Agent

@Suite("Config options — finding the model, Effort and Fast mode options")
struct ConfigChoicesTests {
    private func options(_ json: String) throws -> [SessionConfigOption] {
        try JSONDecoder().decode([SessionConfigOption].self, from: Data(json.utf8))
    }

    @Test func ungroupedOptionsAreKeptInOrder() throws {
        let options = try options("""
            [
              { "id": "mode", "name": "Mode", "category": "mode", "type": "select", "currentValue": "default",
                "options": [{ "value": "default", "name": "Manual" }] },
              { "id": "model", "name": "Model", "category": "model", "type": "select", "currentValue": "opus",
                "options": [
                  { "value": "default", "name": "Default (recommended)", "description": "Opus" },
                  { "value": "opus", "name": "Opus 5.5" }
                ] }
            ]
            """)

        #expect(options.modelOption == SelectConfigOption(
            id: "model",
            choices: ConfigChoices(
                choices: [
                    .init(value: "default", name: "Default (recommended)", description: "Opus"),
                    .init(value: "opus", name: "Opus 5.5"),
                ],
                defaultValue: "opus"
            )
        ))
    }

    @Test func groupedOptionsAreFlattenedInOrder() throws {
        let options = try options("""
            [
              { "id": "llm", "name": "Model", "category": "model", "type": "select", "currentValue": "gpt-5.5",
                "options": [
                  { "group": "frontier", "name": "Frontier", "options": [
                    { "value": "gpt-6-luna", "name": "GPT-6 Luna" },
                    { "value": "gpt-5.6-terra", "name": "GPT-5.6 Terra", "description": "Balanced" }
                  ] },
                  { "group": "older", "name": "Older", "options": [{ "value": "gpt-5.5", "name": "GPT-5.5" }] }
                ] }
            ]
            """)

        #expect(options.modelOption == SelectConfigOption(
            id: "llm",
            choices: ConfigChoices(
                choices: [
                    .init(value: "gpt-6-luna", name: "GPT-6 Luna"),
                    .init(value: "gpt-5.6-terra", name: "GPT-5.6 Terra", description: "Balanced"),
                    .init(value: "gpt-5.5", name: "GPT-5.5"),
                ],
                defaultValue: "gpt-5.5"
            )
        ))
    }

    @Test func noModelOptionIsNil() throws {
        let options = try options("""
            [
              { "id": "effort", "name": "Effort", "category": "thought_level", "type": "select", "currentValue": "high",
                "options": [{ "value": "high", "name": "High" }] },
              { "id": "fast", "name": "Fast mode", "category": "model_config", "type": "boolean", "currentValue": false }
            ]
            """)

        #expect(options.modelOption == nil)
        #expect([SessionConfigOption]().modelOption == nil)
    }

    @Test func aModelOptionThatIsntASelectIsSkipped() throws {
        let options = try options("""
            [
              { "id": "turbo", "name": "Turbo", "category": "model", "type": "boolean", "currentValue": true },
              { "id": "model", "name": "Model", "category": "model", "type": "select", "currentValue": "a",
                "options": [{ "value": "a", "name": "A" }] }
            ]
            """)

        #expect(options.modelOption?.id == "model")
    }

    @Test func effortAndFastModeAreFoundByCategoryWhateverTheirIDs() throws {
        let options = try options("""
            [
              { "id": "collaboration_mode", "name": "Collaboration mode", "category": "collaboration_mode",
                "type": "select", "currentValue": "default", "options": [{ "value": "default", "name": "Default" }] },
              { "id": "reasoning_effort", "name": "Reasoning effort", "category": "thought_level", "type": "select",
                "currentValue": "medium",
                "options": [{ "value": "low", "name": "Low" }, { "value": "medium", "name": "Medium" }] },
              { "id": "fast", "name": "Fast mode", "category": "model_config", "type": "select", "currentValue": "off",
                "options": [{ "value": "on", "name": "On" }, { "value": "off", "name": "Off" }] }
            ]
            """)

        #expect(options.effortOption == SelectConfigOption(
            id: "reasoning_effort",
            choices: ConfigChoices(choices: [.init(value: "low", name: "Low"), .init(value: "medium", name: "Medium")], defaultValue: "medium")
        ))
        #expect(options.fastModeOption == SelectConfigOption(
            id: "fast",
            choices: ConfigChoices(choices: [.init(value: "on", name: "On"), .init(value: "off", name: "Off")], defaultValue: "off")
        ))
        #expect(ModelOptions(options) == ModelOptions(effort: options.effortOption?.choices, fastMode: options.fastModeOption?.choices))
    }

    @Test func noEffortOrFastModeOptionIsNil() throws {
        let options = try options("""
            [
              { "id": "model", "name": "Model", "category": "model", "type": "select", "currentValue": "a",
                "options": [{ "value": "a", "name": "A" }] },
              { "id": "fast", "name": "Fast mode", "category": "_model_config", "type": "select", "currentValue": "off",
                "options": [{ "value": "off", "name": "Off" }] }
            ]
            """)

        #expect(options.effortOption == nil)
        #expect(options.fastModeOption == nil)
        #expect(ModelOptions(options) == ModelOptions())
    }

    @Test func theDefaultChoiceIsTheOneWhoseValueIsTheDefault() {
        let choices = ConfigChoices(
            choices: [
                .init(value: "default", name: "Default (recommended)"),
                .init(value: "opus", name: "Opus 5.5"),
            ],
            defaultValue: "opus"
        )

        #expect(choices.defaultChoice == .init(value: "opus", name: "Opus 5.5"))
    }

    @Test func aDefaultTheAgentDoesntListHasNoChoice() {
        let choices = [ConfigChoices.Choice(value: "opus", name: "Opus 5.5")]

        #expect(ConfigChoices(choices: choices, defaultValue: "sonnet").defaultChoice == nil)
        #expect(ConfigChoices(choices: choices, defaultValue: nil).defaultChoice == nil)
        #expect(ConfigChoices.empty.defaultChoice == nil)
    }
}
