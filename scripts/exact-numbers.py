#!/usr/bin/env python3
"""Patch the vendored Blockfrost OpenAPI spec so ledger numbers decode exactly.

Run it on a freshly downloaded upstream ``openapi.yaml`` (it is idempotent, so
running it again on an already patched spec changes nothing):

    python3 scripts/exact-numbers.py [path/to/openapi.yaml]

What it does, with a plain-text, indentation-aware edit (Python 3 stdlib only,
so the file's formatting and comments survive):

1. Rewrites OpenAPI 3.1 ``- type: 'null'`` branches inside ``anyOf`` into the
   OpenAPI 3.0.3 ``nullable: true`` that swift-openapi-generator understands.
2. Adds the ``ledger_*`` component schemas. ``openapi-generator-config.yaml``
   overrides them with ``typeOverrides`` to ``Foundation.Decimal``,
   ``Swift.UInt64`` and ``Swift.Int64``.
3. Points every ledger ratio and ledger integer listed in ``TARGETS`` at those
   schemas (ratios that upstream types as ``number`` would otherwise decode as
   ``Double``, and integers as ``Int``).
4. Points free-form JSON that carries ledger numbers (``governance_description``,
   the named ``cost_models`` map, datum ``json_value``, transaction and asset
   metadata, native scripts) at ``ledger_json``, overridden to ``LedgerJSON`` so numbers decode as exact ``Decimal``.
5. Gives the raw Plutus cost-model maps a typed schema (``[String: [Int64]]``)
   instead of an untyped ``OpenAPIObjectContainer``, which stores numbers as
   ``Double``.

The script fails loudly if a target is missing or not a number, so a renamed
field upstream shows up when the spec is refreshed.
"""

from __future__ import annotations

import re
import sys
from pathlib import Path

DEFAULT_SPEC = Path(__file__).resolve().parent.parent / "Sources/SwiftBlockfrostAPI/openapi.yaml"

REF_PREFIX = "#/components/schemas/"

# name -> (OpenAPI type, nullable, description)
LEDGER_SCHEMAS: dict[str, tuple[str, bool, str]] = {
    "ledger_decimal": (
        "number",
        False,
        "Exact ledger rational (ratio, price, threshold). Decoded as Foundation.Decimal.",
    ),
    "ledger_decimal_nullable": (
        "number",
        True,
        "Exact ledger rational (ratio, price, threshold), or null. Decoded as Foundation.Decimal.",
    ),
    "ledger_uint64": (
        "integer",
        False,
        "Unsigned ledger integer (0...2^64-1). Decoded as Swift.UInt64.",
    ),
    "ledger_uint64_nullable": (
        "integer",
        True,
        "Unsigned ledger integer (0...2^64-1), or null. Decoded as Swift.UInt64.",
    ),
    "ledger_int64": (
        "integer",
        False,
        "Signed ledger integer (-2^63...2^63-1). Decoded as Swift.Int64.",
    ),
    "ledger_json": (
        "object",
        False,
        "Free-form ledger JSON. Decoded as LedgerJSON (numbers as exact Decimal).",
    ),
    "ledger_json_nullable": (
        "object",
        True,
        "Free-form ledger JSON, or null. Decoded as LedgerJSON (numbers as exact Decimal).",
    ),
}

DECIMAL = "decimal"
UINT64 = "uint64"
COST_MODELS = "cost_models"
JSON = "json"
ANY_JSON = "any_json"

PROTOCOL_RATIOS = [
    "a0",
    "rho",
    "tau",
    "decentralisation_param",
    "price_mem",
    "price_step",
    "pvt_motion_no_confidence",
    "pvt_committee_normal",
    "pvt_committee_no_confidence",
    "pvt_hard_fork_initiation",
    "dvt_motion_no_confidence",
    "dvt_committee_normal",
    "dvt_committee_no_confidence",
    "dvt_update_to_constitution",
    "dvt_hard_fork_initiation",
    "dvt_p_p_network_group",
    "dvt_p_p_economic_group",
    "dvt_p_p_technical_group",
    "dvt_p_p_gov_group",
    "dvt_treasury_withdrawal",
    "pvtpp_security_group",
    "pvt_p_p_security_group",
    "min_fee_ref_script_cost_per_byte",
]

PROTOCOL_INTEGERS = [
    "min_fee_a",
    "min_fee_b",
    "max_block_size",
    "max_tx_size",
    "max_block_header_size",
    "e_max",
    "n_opt",
    "protocol_major_ver",
    "protocol_minor_ver",
    "collateral_percent",
    "max_collateral_inputs",
]

EPOCH_PARAMS = ["components", "schemas", "epoch_param_content", "properties"]
PROPOSAL_PARAMS = ["components", "schemas", "proposal_parameters", "properties", "parameters", "properties"]
GENESIS = ["components", "schemas", "genesis_content", "properties"]
ERA_PARAMS = ["components", "schemas", "network-eras", "items", "properties", "parameters", "properties"]
EVALUATE_UTXOS = ["paths", "/utils/txs/evaluate/utxos", "post", "requestBody"]

# (path of YAML keys, kind). Each key is matched as the shallowest line `key:`
# (or `- key:`) inside the previous key's block.
TARGETS: list[tuple[list[str], str]] = (
    [(EPOCH_PARAMS + [name], DECIMAL) for name in PROTOCOL_RATIOS]
    + [(EPOCH_PARAMS + [name], UINT64) for name in PROTOCOL_INTEGERS]
    + [(EPOCH_PARAMS + ["cost_models_raw"], COST_MODELS)]
    + [(PROPOSAL_PARAMS + [name], DECIMAL) for name in PROTOCOL_RATIOS]
    + [(PROPOSAL_PARAMS + [name], UINT64) for name in PROTOCOL_INTEGERS]
    + [(PROPOSAL_PARAMS + ["cost_models"], COST_MODELS)]
    + [
        (GENESIS + ["active_slots_coefficient"], DECIMAL),
        (GENESIS + ["slot_length"], DECIMAL),
        (GENESIS + ["update_quorum"], UINT64),
        (GENESIS + ["network_magic"], UINT64),
        (GENESIS + ["epoch_length"], UINT64),
        (GENESIS + ["slots_per_kes_period"], UINT64),
        (GENESIS + ["max_kes_evolutions"], UINT64),
        (GENESIS + ["security_param"], UINT64),
        (ERA_PARAMS + ["epoch_length"], UINT64),
        (ERA_PARAMS + ["slot_length"], DECIMAL),
        (ERA_PARAMS + ["safe_zone"], UINT64),
        (["components", "schemas", "committee", "properties", "quorum", "properties", "numerator"], UINT64),
        (["components", "schemas", "committee", "properties", "quorum", "properties", "denominator"], UINT64),
        (["components", "schemas", "tx_content_pool_certs", "items", "properties", "margin_cost"], DECIMAL),
        (["components", "schemas", "pool_list_extended", "items", "properties", "margin_cost"], DECIMAL),
        (["components", "schemas", "pool", "properties", "margin_cost"], DECIMAL),
        # Ogmios additional UTxO set sent to /utils/txs/evaluate/utxos.
        (EVALUATE_UTXOS + ["coins"], UINT64),
        (EVALUATE_UTXOS + ["assets", "additionalProperties"], UINT64),
        # Free-form JSON that carries ledger numbers (OpenAPIObjectContainer
        # would hold them as Double).
        (["components", "schemas", "proposal", "properties", "governance_description"], JSON),
        (EPOCH_PARAMS + ["cost_models"], JSON),
        (["components", "schemas", "script_datum", "properties", "json_value"], JSON),
        (["components", "schemas", "asset", "properties", "onchain_metadata"], JSON),
        # Metadata and native scripts can be any JSON value, which upstream spells as an
        # anyOf/oneOf of the kinds.
        (["components", "schemas", "tx_content_metadata", "items", "properties", "json_metadata"], ANY_JSON),
        (["components", "schemas", "tx_metadata_label_json", "items", "properties", "json_metadata"], ANY_JSON),
        (["components", "schemas", "script_json", "properties", "json"], ANY_JSON),
    ]
)


def indent_of(line: str) -> int:
    return len(line) - len(line.lstrip(" "))


def is_content(line: str) -> bool:
    stripped = line.strip()
    return bool(stripped) and not stripped.startswith("#")


def key_indent(line: str) -> int:
    """Indent of the key on this line, looking past a leading `- `."""
    indent = indent_of(line)
    rest = line[indent:]
    while rest.startswith("- "):
        indent += 2
        rest = rest[2:]
    return indent


def block_end(lines: list[str], start: int) -> int:
    """Index one past the last line of the block whose key is on `start`."""
    own = key_indent(lines[start])
    i = start + 1
    while i < len(lines):
        if is_content(lines[i]) and indent_of(lines[i]) <= own:
            break
        i += 1
    return i


def find_key(lines: list[str], start: int, end: int, key: str) -> int:
    pattern = re.compile(r"^\s*(?:- )*" + re.escape(key) + r":(\s|$)")
    matches = [i for i in range(start, end) if pattern.match(lines[i])]
    if matches:
        # A direct child wins over a deeper key of the same name.
        return min(matches, key=lambda i: (key_indent(lines[i]), i))
    raise SystemExit(f"exact-numbers: key {key!r} not found in lines {start + 1}-{end}")


def locate(lines: list[str], path: list[str]) -> tuple[int, int]:
    start, end = 0, len(lines)
    line = -1
    for key in path:
        line = find_key(lines, start, end, key)
        start, end = line + 1, block_end(lines, line)
    return line, end


def child_lines(lines: list[str], line: int, end: int) -> tuple[int, list[int]]:
    """Child indent and indices of direct child lines of the block at `line`."""
    children = [i for i in range(line + 1, end) if is_content(lines[i])]
    if not children:
        raise SystemExit(f"exact-numbers: empty block at line {line + 1}")
    child_indent = min(indent_of(lines[i]) for i in children)
    return child_indent, [i for i in children if indent_of(lines[i]) == child_indent]


def fix_null_any_of(lines: list[str]) -> int:
    """`anyOf: [..., {type: 'null'}]` (OAS 3.1) -> `nullable: true` (OAS 3.0)."""
    fixed = 0
    i = 0
    while i < len(lines):
        if re.match(r"^\s*- type: 'null'\s*$", lines[i]) or re.match(r'^\s*- type: "null"\s*$', lines[i]):
            item_indent = indent_of(lines[i])
            j = i - 1
            while j >= 0 and not (is_content(lines[j]) and indent_of(lines[j]) < item_indent):
                j -= 1
            if j < 0 or not re.match(r"^\s*anyOf:\s*$", lines[j]):
                raise SystemExit(f"exact-numbers: `type: 'null'` outside anyOf at line {i + 1}")
            any_of = j
            parent_indent = indent_of(lines[any_of])
            del lines[i]
            end = block_end(lines, any_of)
            if not mapping_has_key(lines, any_of, "nullable"):
                lines.insert(end, " " * parent_indent + "nullable: true")
            fixed += 1
            continue
        i += 1
    return fixed


def mapping_has_key(lines: list[str], line: int, key: str) -> bool:
    """Whether the mapping that holds the key on `line` also has `key`."""
    own = indent_of(lines[line])
    pattern = re.compile(r"^\s*" + re.escape(key) + r":")
    for step in (-1, 1):
        k = line + step
        while 0 <= k < len(lines):
            if is_content(lines[k]):
                if indent_of(lines[k]) < own or (indent_of(lines[k]) == own and lines[k].lstrip().startswith("- ")):
                    break
                if indent_of(lines[k]) == own and pattern.match(lines[k]):
                    return True
            k += step
    return False


def add_ledger_schemas(lines: list[str]) -> int:
    components, components_end = locate(lines, ["components", "schemas"])
    child_indent, children = child_lines(lines, components, components_end)
    existing = {lines[i].strip().rstrip(":") for i in children}
    missing = [name for name in LEDGER_SCHEMAS if name not in existing]
    block: list[str] = []
    for name in missing:
        kind, nullable, description = LEDGER_SCHEMAS[name]
        pad = " " * child_indent
        block.append(f"{pad}{name}:")
        block.append(f"{pad}  type: {kind}")
        if nullable:
            block.append(f"{pad}  nullable: true")
        block.append(f"{pad}  description: {description}")
    lines[components + 1 : components + 1] = block
    return len(missing)


def retarget_number(lines: list[str], path: list[str], kind: str) -> bool:
    line, end = locate(lines, path)
    child_indent, children = child_lines(lines, line, end)
    values = {lines[i].strip().split(":", 1)[0]: (i, lines[i].strip().split(":", 1)[1].strip()) for i in children}
    if "$ref" in values:
        if REF_PREFIX + "ledger_" not in values["$ref"][1]:
            raise SystemExit(f"exact-numbers: {'.'.join(path)} already references {values['$ref'][1]}")
        return False
    type_value = values.get("type", (None, None))[1]
    if type_value not in ("number", "integer"):
        raise SystemExit(f"exact-numbers: {'.'.join(path)} is type {type_value!r}, expected number/integer")
    nullable = values.get("nullable", (None, "false"))[1] == "true"
    name = f"ledger_{kind}" + ("_nullable" if nullable else "")
    drop = {values[key][0] for key in ("type", "format", "nullable") if key in values}
    kept = [lines[i] for i in range(line + 1, end) if i not in drop]
    lines[line + 1 : end] = [" " * child_indent + f"$ref: '{REF_PREFIX}{name}'"] + kept
    return True


def retarget_json(lines: list[str], path: list[str]) -> bool:
    line, end = locate(lines, path)
    child_indent, children = child_lines(lines, line, end)
    values = {lines[i].strip().split(":", 1)[0]: (i, lines[i].strip().split(":", 1)[1].strip()) for i in children}
    if "$ref" in values:
        if REF_PREFIX + "ledger_json" not in values["$ref"][1]:
            raise SystemExit(f"exact-numbers: {'.'.join(path)} already references {values['$ref'][1]}")
        return False
    if values.get("type", (None, None))[1] != "object" or values.get("additionalProperties", (None, None))[1] != "true":
        raise SystemExit(f"exact-numbers: {'.'.join(path)} is not a free-form object (type: object, additionalProperties: true)")
    nullable = values.get("nullable", (None, "false"))[1] == "true"
    name = "ledger_json" + ("_nullable" if nullable else "")
    drop = {values[key][0] for key in ("type", "additionalProperties", "nullable") if key in values}
    kept = [lines[i] for i in range(line + 1, end) if i not in drop]
    lines[line + 1 : end] = [" " * child_indent + f"$ref: '{REF_PREFIX}{name}'"] + kept
    return True


def retarget_any_json(lines: list[str], path: list[str]) -> bool:
    """An `anyOf`/`oneOf` with a free-form object branch -> `ledger_json`."""
    line, end = locate(lines, path)
    child_indent, children = child_lines(lines, line, end)
    keys = {lines[i].strip().split(":", 1)[0]: i for i in children}
    if "$ref" in keys:
        if REF_PREFIX + "ledger_json" not in lines[keys["$ref"]]:
            raise SystemExit(f"exact-numbers: {'.'.join(path)} already has another reference")
        return False
    choice = keys.get("anyOf", keys.get("oneOf"))
    if choice is None:
        raise SystemExit(f"exact-numbers: {'.'.join(path)} is not an anyOf or oneOf")
    # The branches may sit at the same indent as the key.
    choice_end = next((i for i in children if i > choice and not lines[i].lstrip().startswith("- ")), end)
    if not any(lines[i].strip() == "additionalProperties: true" for i in range(choice, choice_end)):
        raise SystemExit(f"exact-numbers: {'.'.join(path)} has no free-form object branch")
    nullable = "nullable" in keys and lines[keys["nullable"]].strip().endswith("true")
    drop = set(range(choice, choice_end)) | ({keys["nullable"]} if "nullable" in keys else set())
    kept = [lines[i] for i in range(line + 1, end) if i not in drop]
    name = "ledger_json" + ("_nullable" if nullable else "")
    lines[line + 1 : end] = [" " * child_indent + f"$ref: '{REF_PREFIX}{name}'"] + kept
    return True


def type_cost_models(lines: list[str], path: list[str]) -> bool:
    line, end = locate(lines, path)
    child_indent, children = child_lines(lines, line, end)
    for i in children:
        stripped = lines[i].strip()
        if stripped == "additionalProperties: true":
            pad = " " * child_indent
            lines[i : i + 1] = [
                f"{pad}additionalProperties:",
                f"{pad}  type: array",
                f"{pad}  items:",
                f"{pad}    $ref: '{REF_PREFIX}ledger_int64'",
            ]
            return True
        if stripped == "additionalProperties:":
            return False
    raise SystemExit(f"exact-numbers: {'.'.join(path)} has no additionalProperties")


def main() -> None:
    spec = Path(sys.argv[1]) if len(sys.argv) > 1 else DEFAULT_SPEC
    text = spec.read_text()
    lines = text.split("\n")

    nulls = fix_null_any_of(lines)
    schemas = add_ledger_schemas(lines)
    changed = 0
    for path, kind in TARGETS:
        if kind == COST_MODELS:
            changed += type_cost_models(lines, path)
        elif kind == JSON:
            changed += retarget_json(lines, path)
        elif kind == ANY_JSON:
            changed += retarget_any_json(lines, path)
        else:
            changed += retarget_number(lines, path, kind)

    new_text = "\n".join(lines)
    if new_text != text:
        spec.write_text(new_text)
    print(
        f"exact-numbers: {spec.name}: {nulls} null anyOf fixed, {schemas} schemas added, "
        f"{changed}/{len(TARGETS)} fields retargeted"
    )


if __name__ == "__main__":
    main()
