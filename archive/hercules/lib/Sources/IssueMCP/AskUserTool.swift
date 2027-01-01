import Foundation
import MCP
import Store

/// The blocking `ask_user` tool, served by the `hercules` server beside the other tools (ADR 0014) and
/// refused unless the Session's running Turn — an attended one — switches it on (ADR 0012). A Turn
/// nobody is watching can't block on a question.
let askUserTool = Tool(
    name: HerculesMCP.askUserToolName,
    description: """
        Ask the user a question and wait for their answer. Use this whenever you need a decision, a \
        preference, or a fact only they have; it is the only way to reach them without ending your \
        turn. Offer the answers you would otherwise have spelled out in prose as options — the user \
        picks one (or several, with multiSelect), and may add a note that qualifies or replaces what \
        they picked. The call blocks until they answer, and returns \
        {"answers":[{"header":…,"selected":[…],"note":…}]}, keyed by the headers you supplied.
        """,
    inputSchema: .object([
        "type": .string("object"),
        "properties": .object([
            "questions": .object([
                "type": .string("array"),
                "description": .string("The questions to put to the user."),
                "items": .object([
                    "type": .string("object"),
                    "properties": .object([
                        "header": .object([
                            "type": .string("string"),
                            "description": .string(
                                "A short title for the question. The answer comes back under it, so make it distinct."
                            ),
                        ]),
                        "question": .object([
                            "type": .string("string"),
                            "description": .string("The question itself, as the user reads it."),
                        ]),
                        "multiSelect": .object([
                            "type": .string("boolean"),
                            "description": .string("Whether the user may pick more than one option."),
                        ]),
                        "options": .object([
                            "type": .string("array"),
                            "description": .string(
                                "The answers on offer. The user may also answer in their own words instead."
                            ),
                            "items": .object([
                                "type": .string("object"),
                                "properties": .object([
                                    "label": .object([
                                        "type": .string("string"),
                                        "description": .string(
                                            "The option as a short phrase. It comes back verbatim, so it is the option's identity."
                                        ),
                                    ]),
                                    "description": .object([
                                        "type": .string("string"),
                                        "description": .string("What picking this option would mean."),
                                    ]),
                                ]),
                                "required": .array([.string("label"), .string("description")]),
                            ]),
                        ]),
                    ]),
                    "required": .array([
                        .string("header"), .string("question"), .string("multiSelect"), .string("options"),
                    ]),
                ]),
            ]),
        ]),
        "required": .array([.string("questions")]),
    ])
)
