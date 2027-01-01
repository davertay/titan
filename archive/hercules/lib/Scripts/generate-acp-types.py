#!/usr/bin/env python3
"""Generates Swift types for the Agent Client Protocol from the vendored JSON schema.

Reads   lib/Vendor/acp-schema/{schema.json,meta.json,VERSION}
Writes  lib/Sources/ACP/Generated/ACPTypes.swift

Run it through `make acp-types` from the repository root. It is deliberately not part of the build:
the output is checked in and a regeneration is reviewed like any other change (see
lib/Vendor/acp-schema/README.md). Standard library only, so it needs nothing beyond `python3`.

The generator is written for the shapes the ACP schema actually uses rather than JSON Schema in
general; a definition it can't model is emitted as `JSONValue` and listed on stderr.
"""

import json
import re
import sys
from pathlib import Path

LIB = Path(__file__).resolve().parent.parent
SCHEMA_DIR = LIB / "Vendor" / "acp-schema"
OUTPUT = LIB / "Sources" / "ACP" / "Generated" / "ACPTypes.swift"

# JSON-RPC envelopes and the error object. The handwritten JSON-RPC layer owns framing, so these are
# not generated; payloads are routed by method name instead (see `ACPMethod`).
SKIPPED = {
    "AgentRequest", "AgentResponse", "AgentNotification",
    "ClientRequest", "ClientResponse", "ClientNotification",
    "Error",
}

SWIFT_KEYWORDS = {
    "associatedtype", "class", "deinit", "enum", "extension", "fileprivate", "func", "import", "init",
    "inout", "internal", "let", "open", "operator", "private", "protocol", "public", "rethrows",
    "static", "struct", "subscript", "typealias", "var", "break", "case", "continue", "default",
    "defer", "do", "else", "fallthrough", "for", "guard", "if", "in", "repeat", "return", "switch",
    "where", "while", "as", "catch", "false", "is", "nil", "super", "self", "Self", "throw", "throws",
    "true", "try",
}

CONFORMANCES = "Codable, Hashable, Sendable"


class Unsupported(Exception):
    pass


# MARK: - Naming

def camel(name, upper=False):
    parts = [p for p in re.split(r"[_\-\s/]+", name.lstrip("_$")) if p]
    if not parts:
        raise Unsupported(f"can't name {name!r}")
    head = parts[0]
    words = [head[0].upper() + head[1:] if upper else head[0].lower() + head[1:]]
    words += [p[0].upper() + p[1:] for p in parts[1:]]
    return "".join(words)


def identifier(name):
    return f"`{name}`" if name in SWIFT_KEYWORDS else name


def bare(name):
    return name.strip("`")


def ref_name(ref):
    return ref.rsplit("/", 1)[-1]


def doc(text, indent=""):
    if not text:
        return []
    return [f"{indent}///{(' ' + line) if line else ''}" for line in text.strip().splitlines()]


# MARK: - Schema helpers

def without_null(variants):
    return [v for v in variants if v.get("type") != "null"]


def union_of(schema):
    return schema.get("oneOf") or schema.get("anyOf")


def resolve(schema):
    """The Swift type for an inline schema, and whether `null` is allowed."""
    if "$ref" in schema:
        return ref_name(schema["$ref"]), False
    if "allOf" in schema and len(schema["allOf"]) == 1:
        return resolve(schema["allOf"][0])
    if "anyOf" in schema or "oneOf" in schema:
        variants = union_of(schema)
        rest = without_null(variants)
        if len(rest) == 1:
            swift, nullable = resolve(rest[0])
            return swift, nullable or len(rest) != len(variants)
        raise Unsupported("inline union")
    kind = schema.get("type")
    nullable = False
    if isinstance(kind, list):
        nullable = "null" in kind
        rest = [k for k in kind if k != "null"]
        if len(rest) != 1:
            raise Unsupported(f"type list {kind}")
        kind = rest[0]
    if kind is None:
        return "JSONValue", False
    if kind == "string":
        return "String", nullable
    if kind == "integer":
        return "Int", nullable
    if kind == "number":
        return "Double", nullable
    if kind == "boolean":
        return "Bool", nullable
    if kind == "array":
        element, _ = resolve(schema.get("items", {}))
        return f"[{element}]", nullable
    if kind == "object" and "properties" not in schema:
        additional = schema.get("additionalProperties", True)
        value = "JSONValue" if additional is True else resolve(additional)[0]
        return f"[String: {value}]", nullable
    raise Unsupported(f"inline {kind}")


def default_literal(swift, value):
    if isinstance(value, bool) and swift == "Bool":
        return "true" if value else "false"
    if isinstance(value, (int, float)) and not isinstance(value, bool) and swift in ("Int", "Double"):
        return json.dumps(value)
    if isinstance(value, str) and swift == "String":
        return json.dumps(value)
    if value == [] and swift.startswith("[") and ":" not in swift:
        return "[]"
    if value == {} and swift.startswith("[String:"):
        return "[:]"
    return None


# MARK: - Properties and structs

class Property:
    def __init__(self, json_name, schema, required):
        self.json_name = json_name
        self.name = identifier(camel(json_name))
        self.doc = schema.get("description")
        self.type, nullable = resolve(schema)
        self.default = None
        if json_name in required and not nullable:
            self.optional = False
        else:
            self.default = default_literal(self.type, schema.get("default")) if "default" in schema else None
            self.optional = self.default is None
        self.lenient = bool(schema.get("x-deserialize-default-on-error")) and (self.optional or self.default)
        self.lossy = bool(schema.get("x-deserialize-skip-invalid-items")) and self.type.startswith("[")

    @property
    def declared_type(self):
        return f"{self.type}?" if self.optional else self.type

    def init_parameter(self):
        suffix = " = nil" if self.optional else (f" = {self.default}" if self.default else "")
        return f"{self.name}: {self.declared_type}{suffix}"

    def decode_line(self):
        key = f".{bare(self.name)}"
        if self.lossy:
            fetch = f"container.decodeLossyArrayIfPresent({self.type}.self, forKey: {key})"
        else:
            fetch = f"container.decodeIfPresent({self.type}.self, forKey: {key})"
        if self.optional:
            value = f"try? {fetch}" if self.lenient else f"try {fetch}"
        elif self.default:
            value = f"(try? {fetch}) ?? {self.default}" if self.lenient else f"try {fetch} ?? {self.default}"
        elif self.lossy:
            value = f"try {fetch} ?? []"
        else:
            value = f"try container.decode({self.type}.self, forKey: {key})"
        return f"self.{bare(self.name)} = {value}"

    def encode_line(self):
        method = "encodeIfPresent" if self.optional else "encode"
        return f"try container.{method}({self.name}, forKey: .{bare(self.name)})"


def properties_of(schema, skip=()):
    required = set(schema.get("required", []))
    return [
        Property(name, prop, required)
        for name, prop in schema.get("properties", {}).items()
        if name not in skip
    ]


def emit_struct(name, description, properties, indent="", variant=None):
    """A struct with explicit Codable conformance. `variant` is an extra `(swift type, doc)` stored as
    `variant` and coded against the same JSON object as the properties."""
    i, j, k = indent, indent + "    ", indent + "        "
    lines = doc(description, i) + [f"{i}public struct {name}: {CONFORMANCES} {{"]
    for prop in properties:
        lines += doc(prop.doc, j) + [f"{j}public var {prop.name}: {prop.declared_type}"]
    if variant:
        lines += doc(variant[1], j) + [f"{j}public var variant: {variant[0]}"]
    params = [p.init_parameter() for p in properties] + ([f"variant: {variant[0]}"] if variant else [])
    lines += ["", f"{j}public init({', '.join(params)}) {{"]
    lines += [f"{k}self.{bare(p.name)} = {p.name}" for p in properties]
    if variant:
        lines += [f"{k}self.variant = variant"]
    lines += [f"{j}}}"]
    if properties:
        lines += ["", f"{j}private enum CodingKeys: String, CodingKey {{"]
        lines += [f"{k}case {p.name} = {json.dumps(p.json_name)}" for p in properties]
        lines += [f"{j}}}"]
    lines += ["", f"{j}public init(from decoder: any Decoder) throws {{"]
    if properties:
        lines += [f"{k}let container = try decoder.container(keyedBy: CodingKeys.self)"]
        lines += [f"{k}{p.decode_line()}" for p in properties]
    if variant:
        lines += [f"{k}self.variant = try {variant[0]}(from: decoder)"]
    lines += [f"{j}}}", "", f"{j}public func encode(to encoder: any Encoder) throws {{"]
    if properties:
        lines += [f"{k}var container = encoder.container(keyedBy: CodingKeys.self)"]
        lines += [f"{k}{p.encode_line()}" for p in properties]
    if variant:
        lines += [f"{k}try variant.encode(to: encoder)"]
    if not properties and not variant:
        lines += [f"{k}_ = encoder.container(keyedBy: DynamicCodingKey.self)"]
    lines += [f"{j}}}", f"{i}}}"]
    return lines


# MARK: - Unions

def string_constants(variants):
    """The constant variants of a string enum. At most one plain-string variant is allowed: the
    schema's open "other" value, which `.unknown` covers."""
    if all(v.get("type") == "string" for v in variants):
        constants = [v for v in variants if "const" in v]
        if constants and len(variants) - len(constants) <= 1:
            return constants
    return None


def integer_constants(variants):
    if all(v.get("type") == "integer" for v in variants) and any("const" in v for v in variants):
        if sum(1 for v in variants if "const" not in v) <= 1:
            return variants
    return None


def discriminator(schema, variants):
    """The property name that tags a union's variants, or `None` for an untagged union."""
    declared = schema.get("discriminator", {}).get("propertyName")
    candidates = [declared] if declared else sorted({
        name for v in variants for name, prop in v.get("properties", {}).items() if "const" in prop
    })
    for tag in candidates:
        tagged = [v for v in variants if "const" in v.get("properties", {}).get(tag, {})]
        untagged = [v for v in variants if tag not in v.get("properties", {})]
        if tagged and len(untagged) <= 1:
            return tag
    return None


def emit_string_enum(name, description, variants, indent=""):
    i, j, k = indent, indent + "    ", indent + "        "
    cases = [(identifier(camel(v["const"])), v["const"], v.get("description")) for v in variants]
    lines = doc(description, i) + [f"{i}public enum {name}: RawRepresentable, {CONFORMANCES} {{"]
    for case, _, text in cases:
        lines += doc(text, j) + [f"{j}case {case}"]
    lines += [f"{j}/// A value this version of the schema doesn't know.", f"{j}case unknown(String)", ""]
    lines += [f"{j}public init(rawValue: String) {{", f"{k}switch rawValue {{"]
    lines += [f"{k}case {json.dumps(raw)}: self = .{bare(case)}" for case, raw, _ in cases]
    lines += [f"{k}default: self = .unknown(rawValue)", f"{k}}}", f"{j}}}", ""]
    lines += [f"{j}public var rawValue: String {{", f"{k}switch self {{"]
    lines += [f"{k}case .{bare(case)}: {json.dumps(raw)}" for case, raw, _ in cases]
    lines += [f"{k}case .unknown(let rawValue): rawValue", f"{k}}}", f"{j}}}", ""]
    lines += [
        f"{j}public init(from decoder: any Decoder) throws {{",
        f"{k}self.init(rawValue: try decoder.singleValueContainer().decode(String.self))",
        f"{j}}}", "",
        f"{j}public func encode(to encoder: any Encoder) throws {{",
        f"{k}var container = encoder.singleValueContainer()",
        f"{k}try container.encode(rawValue)",
        f"{j}}}", f"{i}}}",
    ]
    return lines


def emit_integer_constants(name, description, variants):
    lines = doc(description) + [f"public struct {name}: RawRepresentable, {CONFORMANCES} {{"]
    lines += ["    public var rawValue: Int", "", "    public init(rawValue: Int) {", "        self.rawValue = rawValue", "    }"]
    for v in variants:
        if "const" not in v:
            continue
        lines += [""] + doc(v.get("description"), "    ")
        lines += [f"    public static let {identifier(camel(v['title']))} = {name}(rawValue: {v['const']})"]
    lines += [
        "", "    public init(from decoder: any Decoder) throws {",
        "        rawValue = try decoder.singleValueContainer().decode(Int.self)",
        "    }", "",
        "    public func encode(to encoder: any Encoder) throws {",
        "        var container = encoder.singleValueContainer()",
        "        try container.encode(rawValue)",
        "    }", "}",
    ]
    return lines


def emit_tagged_enum(name, description, variants, tag, indent=""):
    i, j, k, m = indent, indent + "    ", indent + "        ", indent + "            "
    cases, nested = [], []
    for v in variants:
        props = v.get("properties", {})
        tag_schema = props.get(tag)
        if tag_schema is not None and "const" not in tag_schema:
            continue  # the schema's catch-all "other" variant: covered by `.unknown`
        raw = tag_schema["const"] if tag_schema else None
        case = identifier(camel(raw if raw is not None else (v.get("title") or ref_name(v["allOf"][0]["$ref"]))))
        extra = {n: p for n, p in props.items() if n != tag}
        if "allOf" in v:
            if extra or len(v["allOf"]) != 1:
                raise Unsupported(f"variant {case} mixes a reference and properties")
            payload = resolve(v["allOf"][0])[0]
        elif extra:
            payload = camel(bare(case), upper=True)
            nested += [""] + emit_struct(payload, None, properties_of(v, skip={tag}), indent=j)
        elif any(key in v for key in ("anyOf", "oneOf")):
            raise Unsupported(f"variant {case} is itself a union")
        else:
            payload = None
        cases.append((case, raw, payload, v.get("description")))
    if sum(1 for c in cases if c[1] is None) > 1:
        raise Unsupported("more than one untagged variant")

    lines = doc(description, i) + [f"{i}public enum {name}: {CONFORMANCES} {{"]
    for case, _, payload, text in cases:
        lines += doc(text, j) + [f"{j}case {case}" + (f"({payload})" if payload else "")]
    lines += [f"{j}/// A variant this version of the schema doesn't know, kept as its raw JSON.", f"{j}case unknown(JSONValue)"]
    lines += nested
    lines += ["", f"{j}private enum TagKey: String, CodingKey {{", f"{k}case tag = {json.dumps(tag)}", f"{j}}}"]
    lines += ["", f"{j}public init(from decoder: any Decoder) throws {{"]
    lines += [f"{k}let container = try decoder.container(keyedBy: TagKey.self)"]
    lines += [f"{k}switch try container.decodeIfPresent(String.self, forKey: .tag) {{"]
    has_default = False
    for case, raw, payload, _ in cases:
        label = "nil" if raw is None else json.dumps(raw)
        has_default = has_default or raw is None
        value = f".{bare(case)}(try {payload}(from: decoder))" if payload else f".{bare(case)}"
        lines += [f"{k}case {label}: self = {value}"]
    lines += [f"{k}default: self = .unknown(try JSONValue(from: decoder))", f"{k}}}", f"{j}}}"]
    lines += ["", f"{j}public func encode(to encoder: any Encoder) throws {{", f"{k}switch self {{"]
    for case, raw, payload, _ in cases:
        pattern = f".{bare(case)}(let value)" if payload else f".{bare(case)}"
        lines += [f"{k}case {pattern}:"]
        if raw is not None:
            lines += [
                f"{m}var container = encoder.container(keyedBy: TagKey.self)",
                f"{m}try container.encode({json.dumps(raw)}, forKey: .tag)",
            ]
        if payload:
            lines += [f"{m}try value.encode(to: encoder)"]
    lines += [f"{k}case .unknown(let value):", f"{m}try value.encode(to: encoder)", f"{k}}}", f"{j}}}", f"{i}}}"]
    return lines


def emit_untagged_enum(name, description, variants, indent=""):
    """Tries each variant in schema order; the first that decodes wins."""
    i, j, k, m = indent, indent + "    ", indent + "        ", indent + "            "
    cases = []
    for v in variants:
        if v.get("type") == "null":
            cases.append(("null", None, v.get("description")))
            continue
        payload, _ = resolve(v)
        title = v.get("title") or (ref_name(v["allOf"][0]["$ref"]) if "allOf" in v else payload)
        cases.append((identifier(camel(title)), payload, v.get("description")))

    lines = doc(description, i) + [f"{i}public enum {name}: {CONFORMANCES} {{"]
    for case, payload, text in cases:
        lines += doc(text, j) + [f"{j}case {case}" + (f"({payload})" if payload else "")]
    lines += ["", f"{j}public init(from decoder: any Decoder) throws {{"]
    lines += [f"{k}let container = try decoder.singleValueContainer()"]
    for case, payload, _ in cases:
        if payload is None:
            lines += [f"{k}if container.decodeNil() {{", f"{m}self = .{bare(case)}", f"{m}return", f"{k}}}"]
        else:
            lines += [f"{k}if let value = try? container.decode({payload}.self) {{", f"{m}self = .{bare(case)}(value)", f"{m}return", f"{k}}}"]
    lines += [
        f"{k}throw DecodingError.dataCorruptedError(in: container, debugDescription: \"No {name} variant matches\")",
        f"{j}}}", "",
        f"{j}public func encode(to encoder: any Encoder) throws {{",
        f"{k}switch self {{",
    ]
    # Payloads encode themselves so an object payload can share its parent's keyed container.
    for case, payload, _ in cases:
        if payload is None:
            lines += [f"{k}case .{bare(case)}:", f"{m}var container = encoder.singleValueContainer()", f"{m}try container.encodeNil()"]
        else:
            lines += [f"{k}case .{bare(case)}(let value): try value.encode(to: encoder)"]
    lines += [f"{k}}}", f"{j}}}", f"{i}}}"]
    return lines


def emit_union(name, description, schema, indent=""):
    variants = union_of(schema)
    if constants := string_constants(variants):
        return emit_string_enum(name, description, constants, indent)
    tag = discriminator(schema, variants)
    if tag:
        return emit_tagged_enum(name, description, variants, tag, indent)
    return emit_untagged_enum(name, description, variants, indent)


# MARK: - Definitions

def emit_definition(name, schema):
    description = schema.get("description")
    variants = union_of(schema)
    if "properties" in schema and variants:
        # An object whose shape also depends on a union: the shared properties plus a nested `Variant`
        # decoded from the same JSON object.
        union_doc = "The part of this object's shape that varies."
        body = emit_union("Variant", None, schema, indent="    ")
        lines = emit_struct(name, description, properties_of(schema), variant=("Variant", union_doc))
        return lines[:-1] + [""] + body + ["}"]
    if variants:
        if integer_constants(variants):
            return emit_integer_constants(name, description, variants)
        return emit_union(name, description, schema)
    if "properties" in schema or schema.get("type") == "object":
        return emit_struct(name, description, properties_of(schema))
    swift, _ = resolve(schema)
    return doc(description) + [f"public typealias {name} = {swift}"]


def emit_methods(meta):
    groups = [
        ("Agent", "agentMethods", "Methods the agent implements; the client calls them."),
        ("Client", "clientMethods", "Methods the client implements; the agent calls them."),
        ("ProtocolLevel", "protocolMethods", "Protocol-level methods either side may send."),
    ]
    lines = ["/// ACP method names, from the schema's `meta.json`.", "public enum ACPMethod {"]
    for swift, key, text in groups:
        lines += [f"    /// {text}", f"    public enum {swift} {{"]
        lines += [
            f"        public static let {identifier(camel(n))} = {json.dumps(v)}"
            for n, v in meta[key].items()
        ]
        lines += ["    }"]
    lines += ["}"]
    return lines


def main():
    schema = json.loads((SCHEMA_DIR / "schema.json").read_text())
    meta = json.loads((SCHEMA_DIR / "meta.json").read_text())
    release = (SCHEMA_DIR / "VERSION").read_text().strip()

    lines = [
        "// GENERATED FILE — DO NOT EDIT.",
        f"// Generated by lib/Scripts/generate-acp-types.py from the ACP {release} schema in",
        "// lib/Vendor/acp-schema. Regenerate with `make acp-types`; see that directory's README.md.",
        "",
        "import Foundation",
        "",
        "/// The pinned ACP schema these types were generated from.",
        "public enum ACPSchema {",
        "    /// The agent-client-protocol release the schema was vendored from.",
        f"    public static let release = {json.dumps(release)}",
        "    /// The protocol version the schema describes, sent in `initialize`.",
        f"    public static let protocolVersion: ProtocolVersion = {meta['version']}",
        "}",
        "",
    ] + emit_methods(meta)

    fallbacks = []
    for name, definition in schema["$defs"].items():
        if name in SKIPPED:
            continue
        try:
            body = emit_definition(name, definition)
        except Unsupported as reason:
            fallbacks.append(f"{name}: {reason}")
            body = doc(definition.get("description")) + [
                "/// Not modelled by the generator; decode the raw JSON by hand.",
                f"public typealias {name} = JSONValue",
            ]
        lines += ["", f"// MARK: - {name}", ""] + body

    OUTPUT.parent.mkdir(parents=True, exist_ok=True)
    OUTPUT.write_text("\n".join(lines) + "\n")
    print(f"Wrote {OUTPUT.relative_to(LIB.parent)}")
    for fallback in fallbacks:
        print(f"warning: emitted as JSONValue — {fallback}", file=sys.stderr)


if __name__ == "__main__":
    main()
