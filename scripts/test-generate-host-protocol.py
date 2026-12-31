#!/usr/bin/env python3
"""Tests for generate-host-protocol.py. Run them with `make test-scripts`."""

import importlib.util
import json
import sys
import tempfile
import unittest
from pathlib import Path

sys.dont_write_bytecode = True
spec = importlib.util.spec_from_file_location("generator", Path(__file__).with_name("generate-host-protocol.py"))
generator = importlib.util.module_from_spec(spec)
sys.modules["generator"] = generator
spec.loader.exec_module(generator)


def generate(definitions, writer=generator.SwiftWriter):
    return writer(generator.Reader({"$defs": definitions}).read()).write()


def generate_typescript(definitions):
    return generate(definitions, generator.TypeScriptWriter)


def record(schema, required=()):
    return {"type": "object", "properties": {"value": schema}, "required": list(required)}


def variant(tag, **properties):
    return {
        "type": "object",
        "properties": {"type": {"const": tag}, **properties},
        "required": ["type", *properties],
    }


class SupportedShapes(unittest.TestCase):
    def test_field_types(self):
        cases = [
            ({"type": "string"}, "String"),
            ({"type": "integer"}, "Int"),
            ({"type": "number"}, "Double"),
            ({"type": "boolean"}, "Bool"),
            ({}, "JSONValue"),
            ({"$ref": "#/$defs/Thing"}, "Thing"),
            ({"type": "array", "items": {"type": "string"}}, "[String]"),
            ({"type": "object", "additionalProperties": {"type": "integer"}}, "[String: Int]"),
            ({"type": "object", "additionalProperties": True}, "[String: JSONValue]"),
        ]
        for schema, swift in cases:
            with self.subTest(swift=swift):
                output = generate({"Thing": {"type": "string"}, "Example": record(schema, ["value"])})
                self.assertIn(f"public var value: {swift}\n", output)
                self.assertIn(f"container.decode({swift}.self, forKey: .value)", output)

    def test_optional_field_is_left_out_when_empty(self):
        output = generate({"Example": record({"type": "string"})})
        self.assertIn("public var value: String?\n", output)
        self.assertIn("init(value: String? = nil)", output)
        self.assertIn("container.decodeIfPresent(String.self, forKey: .value)", output)
        self.assertIn("container.encodeIfPresent(self.value, forKey: .value)", output)

    def test_object_without_fields(self):
        output = generate({"Example": {"type": "object", "properties": {}}})
        self.assertIn(
            "  public init(from decoder: any Decoder) throws {\n"
            "    _ = try decoder.container(keyedBy: DynamicCodingKey.self)\n"
            "  }\n",
            output,
        )
        self.assertIn(
            "  public func encode(to encoder: any Encoder) throws {\n"
            "    _ = encoder.container(keyedBy: DynamicCodingKey.self)\n"
            "  }\n",
            output,
        )


class TypeScriptShapes(unittest.TestCase):
    def test_field_types(self):
        thing = {"$ref": "#/$defs/Thing"}
        cases = [
            ({"type": "string"}, "string", "coding.string", "value.value"),
            ({"type": "integer"}, "number", "coding.integer", "value.value"),
            ({"type": "number"}, "number", "coding.number", "value.value"),
            ({"type": "boolean"}, "boolean", "coding.boolean", "value.value"),
            ({}, "JSONValue", "coding.any", "value.value"),
            (thing, "Thing", "decodeThing", "encodeThing(value.value)"),
            ({"type": "array", "items": {"type": "string"}}, "string[]", "coding.array(coding.string)", "value.value"),
            (
                {"type": "array", "items": thing},
                "Thing[]",
                "coding.array(decodeThing)",
                "value.value.map((item) => encodeThing(item))",
            ),
            (
                {"type": "object", "additionalProperties": thing},
                "{ [key: string]: Thing }",
                "coding.map(decodeThing)",
                "coding.encodeMap(value.value, (item) => encodeThing(item))",
            ),
        ]
        for schema, kind, decoder, encoded in cases:
            with self.subTest(kind=kind, decoder=decoder):
                output = generate_typescript({"Thing": {"type": "string"}, "Example": record(schema, ["value"])})
                self.assertIn(f"  value: {kind};\n", output)
                self.assertIn(f'value: coding.required(object, "value", {decoder}, path)', output)
                self.assertIn(f"return {{ value: {encoded} }};", output)

    def test_optional_field_is_left_out_when_empty(self):
        output = generate_typescript({"Example": record({"type": "string"})})
        self.assertIn("  value?: string;\n", output)
        self.assertIn('...coding.optional(object, "value", coding.string, path)', output)
        self.assertIn('...coding.encodeOptional("value", value.value, (field) => field)', output)

    def test_object_without_fields(self):
        output = generate_typescript({"Example": {"type": "object", "properties": {}}})
        self.assertIn("export type Example = {\n};\n", output)
        self.assertIn(
            'export function decodeExample(json: JSONValue, path = ""): Example {\n'
            "  const object = coding.object(json, path);\n"
            "  return {};\n"
            "}\n",
            output,
        )
        self.assertIn("export function encodeExample(value: Example): JSONValue {\n  return {};\n}\n", output)

    def test_field_name_that_is_not_an_identifier(self):
        schema = {"type": "object", "properties": {"a-b": {"type": "string"}}, "required": ["a-b"]}
        output = generate_typescript({"Example": schema})
        self.assertIn('  "a-b": string;\n', output)
        self.assertIn('return { "a-b": value["a-b"] };', output)

    def test_variant_type_cannot_share_a_definition_name(self):
        with self.assertRaisesRegex(generator.SchemaError, "'ExampleThing'"):
            generate_typescript({"Example": {"oneOf": [variant("thing")]}, "ExampleThing": {"type": "string"}})


class UnsupportedShapes(unittest.TestCase):
    def assert_rejected(self, schema, message):
        with self.assertRaisesRegex(generator.SchemaError, f"^Example: .*{message}"):
            generate({"Example": schema})

    def test_definitions(self):
        text = {"type": "string"}
        cases = {
            "allOf": ({"allOf": [text]}, "allOf"),
            "closed enum": ({"enum": ["a"]}, "enum"),
            "enum without an open value": ({"anyOf": [{"const": "a"}]}, "open string enum"),
            "integer constants": ({"anyOf": [{"const": 1}, {"type": "integer"}]}, "open string enum"),
            "untagged union": ({"oneOf": [text, {"type": "integer"}]}, "'type' property"),
            "optional tag": ({"oneOf": [{**variant("a"), "required": []}]}, "must require 'type'"),
            "duplicate tags": ({"oneOf": [variant("a"), variant("a")]}, "duplicate message type"),
            "properties merged with a union": ({**record(text), "oneOf": [variant("a")]}, "properties"),
            "closed object": ({**record(text), "additionalProperties": False}, "additionalProperties"),
            "object without a shape": ({"type": "object"}, "needs properties"),
            "undefined required property": (record(text, ["other"]), "other"),
        }
        for name, (schema, message) in cases.items():
            with self.subTest(name):
                self.assert_rejected(schema, message)

    def test_fields(self):
        cases = {
            "nullable": {"type": ["string", "null"]},
            "null": {"type": "null"},
            "constraint": {"type": "string", "minLength": 1},
            "default": {"type": "string", "default": "a"},
            "constant": {"const": 1},
            "inline object": record({}),
            "inline union": {"oneOf": [variant("a")]},
            "array without items": {"type": "array"},
            "unresolved reference": {"$ref": "#/$defs/Missing"},
        }
        for name, schema in cases.items():
            with self.subTest(name):
                self.assert_rejected(record(schema), "property 'value'")

    def test_unknown_is_reserved(self):
        self.assert_rejected({"oneOf": [variant("unknown")]}, "reserved")
        self.assert_rejected({"oneOf": [variant("Unknown")]}, "reserved")
        self.assert_rejected({"anyOf": [{"const": "unknown"}, {"type": "string"}]}, "reserved")

    def test_self_is_not_a_swift_name(self):
        self.assert_rejected({"type": "object", "properties": {"self": {"type": "string"}}}, "'self'")
        self.assert_rejected({"oneOf": [variant("self")]}, "'self'")

    def test_nested_struct_cannot_hide_another_type(self):
        text = {"type": "string"}
        self.assert_rejected({"oneOf": [variant("string", text=text)]}, "hide")
        self.assert_rejected({"oneOf": [variant("example", text=text)]}, "hide")


class Check(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.folder = Path(folder.name)

    def example_problems(self, definitions, **examples):
        for direction, values in examples.items():
            subfolder = self.folder / direction.replace("_", "-")
            subfolder.mkdir()
            for index, value in enumerate(values):
                text = value if isinstance(value, str) else json.dumps(value)
                (subfolder / f"{index}.json").write_text(text, encoding="utf-8")
        protocol = generator.Reader({"$defs": definitions}).read()
        return [message for _, message in generator.example_problems(protocol, self.folder)]

    def test_output_problems(self):
        current, stale, missing = (self.folder / name for name in ("current", "stale", "missing"))
        current.write_bytes(b"new\n")
        stale.write_bytes(b"new\r\n")
        problems = generator.output_problems({path: "new\n" for path in (current, stale, missing)})
        self.assertEqual([path for path, _ in problems], [stale, missing])
        self.assertFalse(missing.exists())

    def test_every_type_without_an_example_is_named(self):
        definitions = {
            "DaemonMessage": {"oneOf": [variant("command", command={"$ref": "#/$defs/Command"}), variant("ping")]},
            "HostMessage": {"oneOf": [variant("event", event={"$ref": "#/$defs/Event"})]},
            "Command": {"oneOf": [variant("start"), variant("error")]},
            "Event": {"oneOf": [variant("started"), variant("error")]},
        }
        problems = self.example_problems(
            definitions,
            daemon_to_host=[{"type": "command", "command": {"type": "start"}}],
            host_to_daemon=["{", {"type": "event", "event": {"type": "error"}}],
        )
        self.assertEqual(len(problems), 4)
        self.assertIn("not valid JSON", problems[0])
        self.assertIn("DaemonMessage type 'ping'", problems[1])
        self.assertIn("Command type 'error'", problems[2])
        self.assertIn("Event type 'started'", problems[3])

    def test_types_are_found_inside_every_shape(self):
        leaf = {"$ref": "#/$defs/Leaf"}
        definitions = {
            "DaemonMessage": {
                "oneOf": [
                    variant(
                        "command",
                        array={"type": "array", "items": leaf},
                        map={"type": "object", "additionalProperties": leaf},
                        object={"$ref": "#/$defs/Object"},
                    )
                ]
            },
            "HostMessage": {"$ref": "#/$defs/DaemonMessage"},
            "Object": record(leaf),
            "Leaf": {"oneOf": [variant("a"), variant("b"), variant("c")]},
        }
        message = {
            "type": "command",
            "array": [{"type": "a"}],
            "map": {"key": {"type": "b"}},
            "object": {"value": {"type": "c"}},
        }
        self.assertEqual(self.example_problems(definitions, host_to_daemon=[message]), [])


if __name__ == "__main__":
    unittest.main()
