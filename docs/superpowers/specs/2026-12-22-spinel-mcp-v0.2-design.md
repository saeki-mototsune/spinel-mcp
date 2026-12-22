# spinel-mcp v0.2: close the remaining known differences — design

Date: 2026-12-22 · Status: approved (scope and approach). Builds on
`2026-12-22-spinel-mcp-design.md` (v0.1, as built).

## Intent

v0.1 lists 15 differences from ruby-sdk 1.14.0 in README "Differences from
ruby-sdk". Close the ones Spinel allows, so a tool definition written for
ruby-sdk behaves the same under spinel-mcp, and release it as 0.2.0.

## Goals

1. **Tool argument validation against the input schema** (ruby-sdk
   `Configuration#validate_tool_call_arguments`, default `true`).
   - `MCP::Server.new(..., validate_tool_call_arguments: true)`; `false`
     turns it off.
   - On `tools/call`, after the missing-required check (unchanged), validate
     `arguments` against the tool's `inputSchema`. On failure answer a result
     with `isError: true` and text `"Invalid arguments: " + errors.join(", ")`,
     as upstream `InputSchema#validate_arguments` / `error_tool_response`.
   - Error strings follow json_schemer's format as upstream prints them
     (e.g. ``value at `/a` is not a string``, ``object at root is missing
     required properties: x``). Where a string is not obvious, run upstream
     under CRuby and copy it; a snapshot test pins each keyword's message.
2. **One JSON Schema validator, `MCP::Tool::Schema` (practical 2020-12
   subset)**, used both for argument validation and for the definition-time
   metaschema check (which today covers only type / required / properties /
   items). Keywords: `type` (incl. arrays of types, `integer` vs `number`),
   `enum`, `const`, `required`, `properties`, `additionalProperties` (bool or
   schema), `patternProperties`, `items` (schema), `prefixItems`,
   `minItems`/`maxItems`, `uniqueItems`, `minLength`/`maxLength` (code
   points), `pattern`, `minimum`/`maximum`/`exclusiveMinimum`/
   `exclusiveMaximum`/`multipleOf`, `minProperties`/`maxProperties`,
   `anyOf`/`oneOf`/`allOf`/`not`, local `$ref` (`#`, `#/$defs/...`,
   `#/definitions/...`, JSON-pointer escapes). Unknown keywords (incl.
   `format`, remote `$ref`, `unevaluated*`, `dependent*`, `if/then/else`)
   are ignored — listed in README Differences.
   - Must never raise on any schema/value; cyclic `$ref` is bounded.
   - Spinel-compatible: values are poly JSON; narrow with `MCP::J`.
3. **JSON-RPC batches**, as upstream `JsonRpcHandler.handle`: `[]` →
   `-32600 Invalid Request`, data `"Request is an empty array"`; each element
   processed; notifications produce nothing; one response is hoisted out of
   the array; none → `""`. Over stdio and `handle_json`.
4. **stdio transport**: `max_line_bytes:` (default 4 MiB = 4 * 1024 * 1024);
   a longer line is answered as upstream does (read upstream
   `stdio_transport.rb` for the exact answer and recovery); `Interrupt`
   (Ctrl-C) ends `open` quietly, as upstream.
5. **Small differences**:
   - a `define_resource` block may also return an `MCP::Resource::TextContents`
     or an Array of them (String still works);
   - annotation hints are sent as given (no boolean coercion), as upstream;
   - `self` inside `define_tool` / `define_prompt` / `define_resource` blocks is
     the tool / prompt / resource (via `instance_exec`) **if Spinel 2026.11.29
     compiles it**; otherwise it stays documented.

## Non-goals

`call(args, server_context)` positional; `define` returning instances;
`return` in define blocks; stateless `handle_json` (second initialize);
HTTP transport class; client / OAuth / sessions / SSE and the other v0.1
non-goals; changing `J.int`'s 18-digit limit (documented only);
`validate_tool_call_results` (output schema validation) — off by default
upstream.

## Constraints

- Wire output identical to upstream for the same definitions and requests,
  except what README Differences lists.
- Passes `spin test` on Spinel 2026.11.29 (355f03cb, CI's) and matz/spinel
  main; CRuby is the oracle.
- No new dependencies; only `json` outside `mcp/`.
- `handle_json` never raises.

## Approaches considered

1. **Practical subset validator in Ruby (chosen).** Covers what tool schemas
   use; messages copied from json_schemer.
2. **Full 2020-12** — large, and `pattern` regex dialect differences
   (ECMA vs Ruby) remain anyway.
3. **No validation, keep documenting** — leaves the biggest behavioural gap.

## Done when

README Differences updated (removed items gone, ignored keywords listed),
spec/CHANGELOG 0.2.0 entry, version 0.2.0 in spin.toml and `MCP::VERSION`,
tests per goal, CI green.
