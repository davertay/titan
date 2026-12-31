#!/usr/bin/env python3
"""Tests for generate-host-protocol.py. Run them with `make test-scripts`."""

import importlib.util
import sys
import unittest
from pathlib import Path

sys.dont_write_bytecode = True
spec = importlib.util.spec_from_file_location("generator", Path(__file__).with_name("generate-host-protocol.py"))
generator = importlib.util.module_from_spec(spec)
sys.modules["generator"] = generator
spec.loader.exec_module(generator)


def generate(definitions, **extra):
    protocol = generator.Reader({"$defs": definitions, **extra}).read()
    return generator.SwiftWriter(protocol).write()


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


if __name__ == "__main__":
    unittest.main()
