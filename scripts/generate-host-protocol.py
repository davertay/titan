#!/usr/bin/env python3
"""Generate the host protocol types from protocol/host-protocol.schema.json.

Run it with `make protocol`. The output is checked in. An unsupported schema shape is an error.
"""

import json
import re
import sys
from dataclasses import dataclass
from pathlib import Path
from typing import List, Optional, Union

ROOT = Path(__file__).resolve().parent.parent
SCHEMA = ROOT / "protocol" / "host-protocol.schema.json"
SWIFT_OUTPUT = ROOT / "core" / "Sources" / "HostProtocol" / "Generated" / "HostProtocol.swift"

TAG = "type"
UNKNOWN = "unknown"


class SchemaError(Exception):
    pass


# MARK: - Model: what the reader produces and the writers consume


@dataclass(frozen=True)
class Scalar:
    kind: str  # "string", "integer", "number", "boolean" or "json"


@dataclass(frozen=True)
class Reference:
    name: str


@dataclass(frozen=True)
class ArrayOf:
    element: "Type"


@dataclass(frozen=True)
class MapOf:
    value: "Type"


Type = Union[Scalar, Reference, ArrayOf, MapOf]


@dataclass(frozen=True)
class Field:
    name: str
    description: Optional[str]
    type: Type
    required: bool


@dataclass(frozen=True)
class ObjectDefinition:
    name: str
    description: Optional[str]
    fields: List[Field]


@dataclass(frozen=True)
class Variant:
    tag: str
    description: Optional[str]
    fields: List[Field]


@dataclass(frozen=True)
class UnionDefinition:
    name: str
    description: Optional[str]
    variants: List[Variant]


@dataclass(frozen=True)
class EnumValue:
    raw: str
    description: Optional[str]


@dataclass(frozen=True)
class EnumDefinition:
    name: str
    description: Optional[str]
    values: List[EnumValue]


@dataclass(frozen=True)
class AliasDefinition:
    name: str
    description: Optional[str]
    type: Type


@dataclass(frozen=True)
class Constant:
    name: str
    description: Optional[str]
    value: int


@dataclass(frozen=True)
class Protocol:
    constants: List[Constant]
    definitions: list


# MARK: - Reader


def check_keys(schema, allowed, what):
    if not isinstance(schema, dict):
        raise SchemaError(f"{what} must be an object")
    extra = sorted(set(schema) - set(allowed) - {"description"})
    if extra:
        raise SchemaError(f"{what} has unsupported keywords: {', '.join(extra)}")


def unique(names, what):
    seen = set()
    for name in names:
        if name in seen:
            raise SchemaError(f"duplicate {what} {name!r}")
        seen.add(name)


def is_integer(value):
    return isinstance(value, int) and not isinstance(value, bool)


class Reader:
    def __init__(self, schema):
        check_keys(schema, {"$schema", "title", "x-constants", "$defs"}, "the schema")
        self.constants = schema.get("x-constants", {})
        self.definitions = schema.get("$defs", {})

    def read(self):
        return Protocol(
            constants=[self.named(self.read_constant, *item) for item in self.constants.items()],
            definitions=[self.named(self.read_definition, *item) for item in self.definitions.items()],
        )

    def named(self, read, name, schema):
        try:
            return read(name, schema)
        except SchemaError as error:
            raise SchemaError(f"{name}: {error}") from None

    def read_constant(self, name, schema):
        check_keys(schema, {"const"}, "a constant")
        if not is_integer(schema.get("const")):
            raise SchemaError("a constant must be an integer")
        return Constant(name, schema.get("description"), schema["const"])

    def read_definition(self, name, schema):
        if not re.fullmatch(r"[A-Z][A-Za-z0-9]*", name):
            raise SchemaError("a definition's name must be letters and digits, starting with a capital")
        description = schema.get("description") if isinstance(schema, dict) else None
        if isinstance(schema, dict):
            if "oneOf" in schema:
                return UnionDefinition(name, description, self.read_variants(schema))
            if "anyOf" in schema:
                return EnumDefinition(name, description, self.read_enum_values(schema))
            if "properties" in schema:
                return ObjectDefinition(name, description, self.read_fields(schema, "an object"))
        return AliasDefinition(name, description, self.read_type(schema))

    def read_variants(self, schema):
        check_keys(schema, {"oneOf"}, "a tagged union")
        if not isinstance(schema["oneOf"], list) or not schema["oneOf"]:
            raise SchemaError("oneOf must be a non-empty list")
        variants = [self.read_variant(variant) for variant in schema["oneOf"]]
        unique([variant.tag for variant in variants], "message type")
        return variants

    def read_variant(self, schema):
        properties = schema.get("properties") if isinstance(schema, dict) else None
        tag_schema = properties.get(TAG) if isinstance(properties, dict) else None
        if not isinstance(tag_schema, dict) or not isinstance(tag_schema.get("const"), str):
            raise SchemaError(f"every oneOf variant must be an object with a constant string {TAG!r} property")
        tag = tag_schema["const"]
        check_keys(tag_schema, {"const"}, f"the {TAG!r} of variant {tag!r}")
        if tag == UNKNOWN:
            raise SchemaError(f"the message type {UNKNOWN!r} is reserved")
        if TAG not in schema.get("required", []):
            raise SchemaError(f"variant {tag!r} must require {TAG!r}")
        fields = self.read_fields(schema, f"variant {tag!r}", skip=TAG)
        return Variant(tag, schema.get("description"), fields)

    def read_enum_values(self, schema):
        check_keys(schema, {"anyOf"}, "an open string enum")
        variants = schema["anyOf"]
        if not isinstance(variants, list):
            raise SchemaError("anyOf must be a list")
        values, open_variants = [], 0
        for variant in variants:
            if isinstance(variant, dict) and isinstance(variant.get("const"), str):
                check_keys(variant, {"const"}, f"enum value {variant['const']!r}")
                if variant["const"] == UNKNOWN:
                    raise SchemaError(f"the enum value {UNKNOWN!r} is reserved")
                values.append(EnumValue(variant["const"], variant.get("description")))
            elif variant == {"type": "string"}:
                open_variants += 1
            else:
                raise SchemaError("anyOf is only supported for an open string enum")
        if not values or open_variants != 1:
            raise SchemaError('an open string enum needs constant strings and one {"type": "string"}')
        unique([value.raw for value in values], "enum value")
        return values

    def read_fields(self, schema, what, skip=None):
        check_keys(schema, {"type", "properties", "required"}, what)
        if schema.get("type") != "object":
            raise SchemaError(f'{what} with properties must have "type": "object"')
        properties, required = schema["properties"], schema.get("required", [])
        if not isinstance(properties, dict) or not isinstance(required, list):
            raise SchemaError(f"{what} has malformed properties or required")
        missing = [name for name in required if name not in properties]
        if missing:
            raise SchemaError(f"{what} requires undefined properties: {', '.join(map(str, missing))}")
        return [
            self.read_field(name, field, name in required) for name, field in properties.items() if name != skip
        ]

    def read_field(self, name, schema, required):
        try:
            field_type = self.read_type(schema)
        except SchemaError as error:
            raise SchemaError(f"property {name!r}: {error}") from None
        description = schema.get("description") if isinstance(schema, dict) else None
        return Field(name, description, field_type, required)

    def read_type(self, schema):
        if schema is True:
            return Scalar("json")
        if not isinstance(schema, dict):
            raise SchemaError(f"unsupported schema {json.dumps(schema)}")
        if "$ref" in schema:
            check_keys(schema, {"$ref"}, "a reference")
            return self.read_reference(schema["$ref"])
        kind = schema.get("type")
        if kind is None:
            check_keys(schema, set(), "a schema without a type")
            return Scalar("json")
        if kind in ("string", "integer", "number", "boolean"):
            check_keys(schema, {"type"}, f"a {kind}")
            return Scalar(kind)
        if kind == "array":
            check_keys(schema, {"type", "items"}, "an array")
            if "items" not in schema:
                raise SchemaError("an array needs items")
            return ArrayOf(self.read_type(schema["items"]))
        if kind == "object":
            if "properties" in schema:
                raise SchemaError("an inline object is not supported, move it to $defs")
            check_keys(schema, {"type", "additionalProperties"}, "a map")
            if "additionalProperties" not in schema:
                raise SchemaError("an object needs properties or additionalProperties")
            return MapOf(self.read_type(schema["additionalProperties"]))
        raise SchemaError(f"unsupported type {json.dumps(kind)}")

    def read_reference(self, reference):
        prefix = "#/$defs/"
        name = reference[len(prefix) :] if isinstance(reference, str) and reference.startswith(prefix) else None
        if name not in self.definitions:
            raise SchemaError(f"unresolved reference {json.dumps(reference)}")
        return Reference(name)


# MARK: - Swift writer

SWIFT_KEYWORDS = set(
    """
    associatedtype class deinit enum extension fileprivate func import init inout internal let open operator
    private protocol public rethrows static struct subscript typealias var break case continue default defer do
    else fallthrough for guard if in repeat return switch where while as catch false is nil super self Self
    throw throws true try
    """.split()
)

SWIFT_CONSTANTS = "HostProtocolConstants"

# Names the generated code uses itself, or that Swift doesn't allow for a nested type.
SWIFT_RESERVED_TYPES = set(
    """
    Any Bool Codable CodingKey CodingKeys Decoder Double DynamicCodingKey Encoder Hashable Int JSONValue
    Protocol RawRepresentable Self Sendable String TagKey Type
    """.split()
) | {SWIFT_CONSTANTS}

SWIFT_SCALARS = {"string": "String", "integer": "Int", "number": "Double", "boolean": "Bool", "json": "JSONValue"}

CONFORMANCES = "Codable, Hashable, Sendable"


def camel(name):
    parts = [part for part in re.split(r"[_\-\s/]+", name.lstrip("_$")) if part]
    result = "".join(part[0].upper() + part[1:] for part in parts)
    if not re.fullmatch(r"[A-Za-z][A-Za-z0-9]*", result):
        raise SchemaError(f"can't make a Swift name from {name!r}")
    return result[0].lower() + result[1:]


def identifier(name):
    swift = camel(name)
    if swift == "self":
        raise SchemaError(f"{name!r} can't be used as a Swift name")
    return f"`{swift}`" if swift in SWIFT_KEYWORDS else swift


def case_identifier(name):
    swift = identifier(name)
    if swift == UNKNOWN:
        raise SchemaError(f"{name!r} becomes the reserved Swift case {UNKNOWN!r}")
    return swift


def swift_type(field_type):
    if isinstance(field_type, Scalar):
        return SWIFT_SCALARS[field_type.kind]
    if isinstance(field_type, Reference):
        return field_type.name
    if isinstance(field_type, ArrayOf):
        return f"[{swift_type(field_type.element)}]"
    return f"[String: {swift_type(field_type.value)}]"


def doc(text):
    return [f"/// {line}".rstrip() for line in text.strip().splitlines()] if text else []


def indented(lines):
    return [f"  {line}" if line else "" for line in lines]


def block(header, body):
    return [f"{header} {{"] + indented(body) + ["}"]


class SwiftWriter:
    def __init__(self, protocol):
        self.protocol = protocol
        self.definition_names = {definition.name for definition in protocol.definitions}

    def write(self):
        lines = [
            "// GENERATED FILE - DO NOT EDIT.",
            "// Generated by scripts/generate-host-protocol.py from protocol/host-protocol.schema.json.",
            "// Regenerate with `make protocol`.",
            "",
        ]
        lines += block(f"public enum {SWIFT_CONSTANTS}", self.constants())
        for definition in self.protocol.definitions:
            try:
                lines += [""] + doc(definition.description) + self.definition(definition)
            except SchemaError as error:
                raise SchemaError(f"{definition.name}: {error}") from None
        return "\n".join(lines) + "\n"

    def constants(self):
        lines = []
        for constant in self.protocol.constants:
            lines += doc(constant.description)
            lines += [f"public static let {identifier(constant.name)} = {constant.value}"]
        return lines

    def definition(self, definition):
        if definition.name in SWIFT_RESERVED_TYPES:
            raise SchemaError("the name is reserved in Swift")
        if isinstance(definition, ObjectDefinition):
            return self.struct(definition.name, definition.fields)
        if isinstance(definition, UnionDefinition):
            return self.tagged_union(definition)
        if isinstance(definition, EnumDefinition):
            return self.string_enum(definition)
        return [f"public typealias {definition.name} = {swift_type(definition.type)}"]

    def struct(self, name, fields):
        # (Swift name, Swift type, field)
        properties = [(identifier(field.name), swift_type(field.type), field) for field in fields]
        unique([swift for swift, _, _ in properties], "Swift property")

        body, parameters, decoding, encoding = [], [], [], []
        for swift, kind, field in properties:
            suffix, default, method = ("", "", "") if field.required else ("?", " = nil", "IfPresent")
            body += doc(field.description) + [f"public var {swift}: {kind}{suffix}"]
            parameters += [f"{swift}: {kind}{suffix}{default}"]
            decoding += [f"self.{swift} = try container.decode{method}({kind}.self, forKey: .{swift})"]
            encoding += [f"try container.encode{method}(self.{swift}, forKey: .{swift})"]

        if properties:
            keys = [f"case {swift} = {json.dumps(field.name)}" for swift, _, field in properties]
            body += [""] + block("private enum CodingKeys: String, CodingKey", keys) + [""]
            decoding = ["let container = try decoder.container(keyedBy: CodingKeys.self)"] + decoding
            encoding = ["var container = encoder.container(keyedBy: CodingKeys.self)"] + encoding
        else:
            decoding = ["_ = try decoder.container(keyedBy: DynamicCodingKey.self)"]
            encoding = ["_ = encoder.container(keyedBy: DynamicCodingKey.self)"]

        assignments = [f"self.{swift} = {swift}" for swift, _, _ in properties]
        body += block(f"public init({', '.join(parameters)})", assignments)
        body += [""] + block("public init(from decoder: any Decoder) throws", decoding)
        body += [""] + block("public func encode(to encoder: any Encoder) throws", encoding)
        return block(f"public struct {name}: {CONFORMANCES}", body)

    def tagged_union(self, definition):
        cases, structs, decoding, encoding = [], [], [], []
        for variant in definition.variants:
            case, raw = case_identifier(variant.tag), json.dumps(variant.tag)
            payload = self.payload_name(variant) if variant.fields else None
            encode_tag = [
                "var container = encoder.container(keyedBy: TagKey.self)",
                f"try container.encode({raw}, forKey: .tag)",
            ]
            cases += doc(variant.description)
            if payload:
                cases += [f"case {case}({payload})"]
                structs += [""] + self.struct(payload, variant.fields)
                decoding += [f"case {raw}: self = .{case}(try {payload}(from: decoder))"]
                encoding += [f"case .{case}(let value):"] + indented(encode_tag + ["try value.encode(to: encoder)"])
            else:
                cases += [f"case {case}"]
                decoding += [f"case {raw}: self = .{case}"]
                encoding += [f"case .{case}:"] + indented(encode_tag)
        unique([case_identifier(variant.tag) for variant in definition.variants], "Swift case")

        cases += [f"/// A `{TAG}` this version of the schema doesn't know, kept as its original JSON."]
        cases += [f"case {UNKNOWN}(JSONValue)"]
        decoding += [f"default: self = .{UNKNOWN}(try JSONValue(from: decoder))"]
        encoding += [f"case .{UNKNOWN}(let value):", "  try value.encode(to: encoder)"]

        body = cases + structs
        body += [""] + block("private enum TagKey: String, CodingKey", [f"case tag = {json.dumps(TAG)}"])
        body += [""] + block(
            "public init(from decoder: any Decoder) throws",
            ["let container = try decoder.container(keyedBy: TagKey.self)"]
            + self.switch("try container.decode(String.self, forKey: .tag)", decoding),
        )
        body += [""] + block("public func encode(to encoder: any Encoder) throws", self.switch("self", encoding))
        return block(f"public enum {definition.name}: {CONFORMANCES}", body)

    def payload_name(self, variant):
        swift = camel(variant.tag)
        name = swift[0].upper() + swift[1:]
        # Inside the union the nested struct would hide the other type.
        if name in SWIFT_RESERVED_TYPES or name in self.definition_names:
            raise SchemaError(f"the Swift struct for variant {variant.tag!r} would hide another type named {name}")
        return name

    def string_enum(self, definition):
        values = [(case_identifier(value.raw), json.dumps(value.raw), value) for value in definition.values]
        unique([case for case, _, _ in values], "Swift case")

        body = []
        for case, _, value in values:
            body += doc(value.description) + [f"case {case}"]
        body += ["/// A value this version of the schema doesn't know.", f"case {UNKNOWN}(String)"]
        from_raw = [f"case {raw}: self = .{case}" for case, raw, _ in values]
        from_raw += [f"default: self = .{UNKNOWN}(rawValue)"]
        to_raw = [f"case .{case}: {raw}" for case, raw, _ in values]
        to_raw += [f"case .{UNKNOWN}(let rawValue): rawValue"]
        body += [""] + block("public init(rawValue: String)", self.switch("rawValue", from_raw))
        body += [""] + block("public var rawValue: String", self.switch("self", to_raw))
        body += [""] + block(
            "public init(from decoder: any Decoder) throws",
            ["self.init(rawValue: try decoder.singleValueContainer().decode(String.self))"],
        )
        body += [""] + block(
            "public func encode(to encoder: any Encoder) throws",
            ["var container = encoder.singleValueContainer()", "try container.encode(rawValue)"],
        )
        return block(f"public enum {definition.name}: RawRepresentable, {CONFORMANCES}", body)

    def switch(self, subject, cases):
        return [f"switch {subject} {{"] + cases + ["}"]


def main():
    try:
        protocol = Reader(json.loads(SCHEMA.read_text(encoding="utf-8"))).read()
        swift = SwiftWriter(protocol).write()
    except SchemaError as error:
        print(f"{SCHEMA.relative_to(ROOT)}: error: {error}", file=sys.stderr)
        return 1

    SWIFT_OUTPUT.parent.mkdir(parents=True, exist_ok=True)
    SWIFT_OUTPUT.write_text(swift, encoding="utf-8")
    print(f"Wrote {SWIFT_OUTPUT.relative_to(ROOT)}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
