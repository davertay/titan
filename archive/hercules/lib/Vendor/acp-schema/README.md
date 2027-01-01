# Vendored ACP schema

A pinned copy of the [Agent Client Protocol](https://agentclientprotocol.com) JSON schema. The Swift
types in `lib/Sources/ACP/Generated/ACPTypes.swift` are generated from it.

| File | Source |
| --- | --- |
| `schema.json` | `schema/v1/schema.json` at tag `v1.7.0` of [agentclientprotocol/agent-client-protocol](https://github.com/agentclientprotocol/agent-client-protocol) (the stable schema, not `schema.unstable.json`) |
| `meta.json` | `schema/v1/meta.json` at the same tag: the method names and protocol version |
| `VERSION` | The tag above; the generator stamps it into `ACPSchema.release` |

Do not edit these files by hand. They change only when the pin moves.

## Regenerating the Swift types

Regeneration is a deliberate, reviewed step. It is **not** part of `make build`, so a build never
depends on the generator; the generated file is checked in.

```bash
make acp-types   # runs lib/Scripts/generate-acp-types.py (python3, standard library only)
```

Review the diff to `ACPTypes.swift` like any other change. The generator prints a warning for any
definition it can't model; those come out as `JSONValue` and need handling by hand or a generator fix.

## Moving the pin

1. Download the stable `schema.json` and `meta.json` for the new tag:

   ```bash
   TAG=v1.8.0
   for f in schema.json meta.json; do
     curl -fsSL "https://raw.githubusercontent.com/agentclientprotocol/agent-client-protocol/$TAG/schema/v1/$f" \
       -o "lib/Vendor/acp-schema/$f"
   done
   echo "$TAG" > lib/Vendor/acp-schema/VERSION
   ```

2. Run `make acp-types`, then `make test-lib`.
3. Commit the schema and the regenerated types together, and read the upstream changelog for
   behaviour changes the types can't show.

## What the generator produces

- Object definitions become structs with explicit `Codable` conformance and a public memberwise init.
- String unions become enums with an `unknown(String)` case, so a newer agent's values still decode.
- Tagged unions (`type`, `sessionUpdate`, `outcome`, …) become enums with one case per tag and an
  `unknown(JSONValue)` case.
- The schema's tolerant-decoding hints are honoured: `x-deserialize-default-on-error` decodes a bad
  field as `nil` or its default, and `x-deserialize-skip-invalid-items` drops bad list items.
- The JSON-RPC envelopes (`AgentRequest`, `ClientResponse`, …) and `Error` are skipped: the
  handwritten JSON-RPC layer in `lib/Sources/ACP` owns framing. Method names come from `meta.json`
  as `ACPMethod`.
