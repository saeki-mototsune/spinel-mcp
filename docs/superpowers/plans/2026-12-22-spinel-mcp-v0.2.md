# spinel-mcp v0.2 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Close the remaining known differences from ruby-sdk 1.14.0 that Spinel allows (argument validation, full-subset schema checks, batches, stdio limits, small API gaps) and release 0.2.0.

**Architecture:** A new JSON Schema validator `MCP::Tool::Schema` (practical 2020-12 subset, json_schemer-format messages) backs both definition-time schema checks and `tools/call` argument validation. Batches and the stdio changes are local to `MCP::Server#handle_json` and `StdioTransport`.

**Tech Stack:** Ruby compiled by Spinel; `spin test` snapshot tests with CRuby 3.3 as oracle; stdlib `json` only.

**Spec:** `docs/superpowers/specs/2026-12-22-spinel-mcp-v0.2-design.md` (and v0.1's `2026-12-22-spinel-mcp-design.md` for everything not changed).

**Upstream reference:** ruby-sdk v1.14.0 at `/tmp/claude-0/s/745680842579/scratchpad/ref/ruby-sdk/lib` (loads under CRuby here with its json_schemer dependency installed). To get an exact upstream message, run upstream under CRuby with the same schema/input and copy its output.

## Global Constraints

- Wire output identical to upstream for the same definitions and requests, except what README "Differences from ruby-sdk" lists.
- `spin test` passes on Spinel 2026.11.29 (`/tmp/claude-0/s/745680842579/scratchpad/spinel-rel/prefix/bin`, CI's) and matz/spinel main (`/tmp/claude-0/s/745680842579/scratchpad/spinel-main/prefix/bin`); `rm -rf build` between compilers. CRuby is the oracle.
- Only `json` may be required outside `mcp/`; `ruby script/check-standalone` passes.
- `MCP::Server#handle_json` never raises for any input; the validator never raises for any schema or value.
- Parsed JSON is poly: narrow with `MCP::J` before typed calls; one return type per method; `mcp_`-prefixed names for anything called on a Class held in a variable.
- Commits: subject, blank line, `Co-Authored-By: <model> <noreply@anthropic.com>` only.

## Review Focus

- A schema whose `$ref` points at itself (`{"$ref":"#"}`) or two `$defs` that reference each other: validation terminates and answers (no stack overflow).
- `integer` vs `number`: `1.0` is an integer for JSON Schema, `1.5` is not; `true` is not a number.
- `minLength`/`maxLength` on non-ASCII strings count code points ("日本" has length 2).
- A batch mixing a notification, a request and an invalid element: answers only the request and the invalid element, in order.
- A stdio line longer than `max_line_bytes`: answered as upstream, and the next line is still served.

Each line has its test in the owning task.

---

### Task 1: `MCP::Tool::Schema` validator

**Files:**
- Create: `mcp/tool/schema.rb`
- Modify: `mcp.rb` (require), `mcp/tool.rb` only to require the file
- Test: `test/schema.rb` (+ `.expected`)

**Interfaces:**
- Produces: `MCP::Tool::Schema.errors(schema, value) -> Array[String]` — `schema` and `value` are JSON values (String-keyed Hashes, Arrays, scalars, nil); returns json_schemer-format error strings in json_schemer's order; `[]` when valid. Never raises. Keywords exactly as the spec's Goal 2 list; others ignored. `$ref` resolution depth-bounded (e.g. 50) — a bound hit yields no error for that branch (document in a comment).

- [ ] **Step 1: Write `test/schema.rb`.** For every supported keyword, one passing and one failing value, printing `JSON.generate(MCP::Tool::Schema.errors(schema, value))`. Include the Review Focus cases: `{"$ref":"#"}` self-reference, mutually referencing `$defs`, `1.0`/`1.5`/`true` against `{"type":"integer"}`, `"日本"` against `{"maxLength":1}`, nested `properties` paths with `~`/`/` escaping, `oneOf` matching two branches, `additionalProperties: false` with an extra key. Generate the expected strings by running the SAME schema/value pairs through upstream (`JSONSchemer.schema(schema).validate(value)` formatted the way upstream `InputSchema#fully_validate` formats them — read `lib/mcp/tool/schema.rb`/`input_schema.rb`) and paste them into a comment-free `.expected` after confirming `spin test --regen` (CRuby run of our implementation) produces the same file.
- [ ] **Step 2:** `spin test schema.rb` — Expected: FAIL (no `MCP::Tool::Schema`).
- [ ] **Step 3:** Implement `mcp/tool/schema.rb`.
- [ ] **Step 4:** `spin test schema.rb` on both compilers — Expected: PASS; and `diff` of our CRuby output vs upstream's for every case — Expected: identical (list any unavoidable difference for README).
- [ ] **Step 5:** Commit `Tool::Schema: a JSON Schema validator with json_schemer's messages`.

### Task 2: Definition-time schema checks via `Tool::Schema`

**Files:**
- Modify: `mcp/tool.rb` (the `Invalid JSON Schema` check at ~line 153), remove or reduce `mcp/tool/schema_check.rb`
- Test: `test/definitions.rb` (extend), `.expected`

**Interfaces:**
- Consumes: `MCP::Tool::Schema.errors(schema, value)`.
- Produces: input/output schemas (class DSL and `define`) are checked by validating the schema against the 2020-12 metaschema restricted to the supported keywords (embed it as a JSON String constant parsed once, e.g. `MCP::Tool::Schema::METASCHEMA`), raising `ArgumentError, "Invalid JSON Schema: " + errors.join(", ")` as today.

- [ ] **Step 1:** Add cases to `test/definitions.rb`: invalid `minLength: -1`, `enum: "x"`, `pattern: 5`, `anyOf: {}`, `$defs` with a bad subschema, a valid schema using every supported keyword (prints `accepted`). Expected messages from upstream (same method as Task 1).
- [ ] **Step 2:** Run — Expected: FAIL on the new cases.
- [ ] **Step 3:** Implement; existing `definitions.rb` cases must keep their output.
- [ ] **Step 4:** `spin test` (both compilers) — Expected: all pass.
- [ ] **Step 5:** Commit `Schema checks cover every supported keyword`.

### Task 3: `tools/call` argument validation

**Files:**
- Modify: `mcp/server.rb` (`Server.new` keyword, `mcp_call_tool` ~line 468)
- Test: `test/validation.rb` (+ `.expected`)

**Interfaces:**
- Consumes: `MCP::Tool::Schema.errors`.
- Produces: `MCP::Server.new(..., validate_tool_call_arguments: true)`. After the missing-required check, if enabled and errors non-empty → `isError` result, text `"Invalid arguments: " + errors.join(", ")`.

- [ ] **Step 1:** `test/validation.rb`: a tool with `{a: {type: "integer", minimum: 1}, b: {type: "string", enum: ["x","y"]}}`, `required: ["a"]`; calls with valid args, `a: "1"`, `a: 0`, `b: "z"`, missing `a` (still "Missing required arguments: a"), an extra property (allowed), and the same bad call on a server built with `validate_tool_call_arguments: false` (tool runs). Expected answers copied from upstream run with the same tool.
- [ ] **Step 2:** FAIL. **Step 3:** implement. **Step 4:** both compilers PASS. **Step 5:** commit `tools/call validates arguments against the input schema`.

### Task 4: JSON-RPC batches

**Files:**
- Modify: `mcp/server.rb` (`handle_json` ~line 191–202), `mcp/server_session.rb` if it duplicates the batch refusal
- Test: `test/batch.rb` (+ `.expected`); update `test/server_jsonrpc.rb.expected` lines that showed "Batches are not supported"

**Interfaces:**
- Produces: `handle_json("[...]")` per spec Goal 3 (empty → -32600 data "Request is an empty array"; per-element answers; single answer hoisted; none → "").

- [ ] **Step 1:** `test/batch.rb`: `[]`; `[ping]`; `[ping, notification]`; `[notification]`; `[ping, 5, {"jsonrpc":"2.0","id":2,"method":"nope"}]`; a batch through `StdioTransport`. Expected from upstream.
- [ ] Steps 2–4 as above. **Step 5:** commit `Accept JSON-RPC batches, as ruby-sdk`.

### Task 5: stdio line limit and quiet Ctrl-C

**Files:**
- Modify: `mcp/stdio_transport.rb`
- Test: `test/stdio_transport.rb` (extend)

**Interfaces:**
- Produces: `StdioTransport.new(server, input:, output:, max_line_bytes: 4 * 1024 * 1024)`; `ArgumentError, "max_line_bytes must be a positive Integer"` otherwise; an over-long line handled exactly as upstream `read_frame` and its caller (read `lib/mcp/server/transports/stdio_transport.rb` ~lines 60–200: the answer written, how the rest of the line is skipped); `Interrupt` inside `open` → return quietly.

- [ ] **Step 1:** Extend `test/stdio_transport.rb`: `max_line_bytes: 16` with a 40-byte line followed by a short valid line (the short one is still answered); invalid `max_line_bytes: 0`. (Interrupt: a fake input whose `gets` raises `Interrupt` → `open` returns nil, nothing written.)
- [ ] Steps 2–4 as above (both compilers). **Step 5:** commit `stdio: max_line_bytes and a quiet Ctrl-C`.

### Task 6: Small differences

**Files:**
- Modify: `mcp/server.rb` (define_resource read ~DefinedResource), `mcp/tool.rb` (`mcp_given_annotations` ~line 208), `mcp/tool/annotations.rb` if hints are coerced there, `mcp/tool/defined.rb`, `mcp/prompt/defined.rb`
- Test: `test/definitions.rb`, `test/resources.rb` (extend)

**Interfaces:**
- Produces: a `define_resource` block may return a String, an `MCP::Resource::TextContents`, or an Array of them; annotation hints are sent as given (upstream `Annotations#to_h`), and `self` in define blocks is the Defined tool/prompt/resource via `instance_exec` — only if both compilers build and run it; if not, leave `self` as is and keep it in README Differences.

- [ ] **Step 1:** Tests: define_resource returning TextContents and `[TextContents, TextContents]`; `annotations: { read_only_hint: "yes" }` listed as upstream does (run upstream to see); a define_tool block reading `self.tool_name` (or recording `self.class`) — printed.
- [ ] Steps 2–4. **Step 5:** commit `define blocks: contents objects, hints as given, self`.

### Task 7: Docs and 0.2.0

**Files:**
- Modify: `README.md` (Differences: remove closed items, add the validator's ignored keywords and any unavoidable message differences found in Tasks 1–6; document `validate_tool_call_arguments:` and `max_line_bytes:`), `CHANGELOG.md` (0.2.0 entry), `spin.toml` and `mcp.rb` (`0.2.0`), v0.2 spec (mark "as built" deviations).

- [ ] **Step 1:** Edit docs; bump versions.
- [ ] **Step 2:** `ruby script/check-standalone` and `spin test` on both compilers, plus the CI stdio example sequence — Expected: all pass.
- [ ] **Step 3:** Commit `0.2.0: docs and version`.
