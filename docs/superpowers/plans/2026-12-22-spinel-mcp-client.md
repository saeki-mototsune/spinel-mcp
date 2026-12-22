# spinel-mcp 0.2.0 Client Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** `MCP::Client` with stdio and Streamable HTTP transports, API-compatible with ruby-sdk 1.14.0's client for the 0.2.0 scope; release 0.2.0.

**Architecture:** `MCP::Client` builds JSON-RPC requests and reads answers; it talks to a transport object through upstream's transport interface (below; the transport performs the handshake). `Client::Stdio` (IO.popen) and `Client::HTTP` (net/http) implement it. Tests drive the client against this package's own `MCP::Server`.

**Tech Stack:** Spinel + CRuby, `spin test` snapshots, stdlib `json`, `net/http`, `uri`, `securerandom` (if Spinel has it).

**Spec:** `docs/superpowers/specs/2026-12-22-spinel-mcp-client-design.md`

**Upstream reference:** ruby-sdk v1.14.0 at `/tmp/claude-0/s/745680842579/scratchpad/ref/ruby-sdk/lib` — `mcp/client.rb`, `mcp/client/tool.rb`, `mcp/client/paginated_result.rb`, `mcp/client/stdio.rb`, `mcp/client/http.rb`. Runs under CRuby here.

## Global Constraints

- Same wire messages as upstream's client for the same calls, except README-listed differences.
- `spin test` passes on release Spinel 2026.11.29 (`/tmp/claude-0/s/745680842579/scratchpad/spinel-rel/prefix/bin`) and matz/spinel main (`/tmp/claude-0/s/745680842579/scratchpad/spinel-main/prefix/bin`); `rm -rf build` between; CRuby is the oracle.
- Parsed JSON is poly — narrow with `MCP::J`; one return type per method; `mcp_`-prefixed names for anything called on a Class held in a variable.
- Only documented error classes escape the client.
- `script/check-standalone` allow-list extended only by the stdlib the client needs; it must keep passing.
- Commits: subject, blank line, `Co-Authored-By: <model> <noreply@anthropic.com>` only.

## Transport interface (fixed here; Tasks 2 and 3 implement it)

Upstream `lib/mcp/client/stdio.rb` and `lib/mcp/client/http.rb` are NORMATIVE
for transport behaviour (order, messages, error_types, wire bytes); deliberate
deviations are listed in the task-1 contract and go to the README. As
upstream, the transport performs the `initialize` handshake in its own
`connect`; `MCP::Client#connect` delegates to it, and `server_info`,
`protocol_version` and `connected?` read the transport's. (Task 1 replaced the
three-method block that stood here.)

```ruby
transport.connect(client_info: nil, protocol_version: nil, capabilities: {}) -> Hash
    # InitializeResult, cached (no I/O when connected); built with MCP::Client::Wire.initialize_request /
    # .initialize_result / .initialized_notification; failures -> RequestHandlerError (Wire's messages),
    # a modern version -> ArgumentError before any I/O; HTTP sends initialized through send_request.
transport.server_info -> Hash or nil
transport.protocol_version -> String or nil
transport.connected? -> true/false
transport.send_request(request: Hash) -> Hash (HTTP: nil for 202 / empty body; the client copes)
    # Stdio: RuntimeError before connect (upstream); matches by id (Wire.answers?), answers ping (Wire.pong),
    #   skips other server requests and notifications; bad "jsonrpc" -> :internal_error.
    # HTTP: no connected check; JSON body: no id check; SSE: skip other ids, accept null/absent id,
    #   answer server ping (Wire.pong) and others (Wire.method_not_found) by POST; bad "jsonrpc" -> :parse_error;
    #   statuses 400/401/403/404(+session: SessionExpiredError)/422/other mapped as upstream.
transport.send_notification(notification: Hash) -> nil   # Stdio: start + connect first, as upstream
transport.close -> nil
```
The comments in `mcp/client.rb` and `mcp/client/wire.rb` carry the helper details.

## Review Focus

- A server answer whose `id` is a different type than sent (Integer vs String) or that never arrives (timeout): a clear `RequestHandlerError`, no hang.
- A server that sends a `ping` request or a notification before the response: answered/dropped, the response still returned.
- `tools` with a server that keeps returning the same `nextCursor`: stops at `max_pages` as upstream.
- A server that dies mid-session (stdio EOF, HTTP connection refused): `RequestHandlerError`, not a crash.
- Non-ASCII in arguments and results round-trips.

---

### Task 1: `MCP::Client` core

**Files:** Create `mcp/client.rb` (Client, errors), `mcp/client/tool.rb`, `mcp/client/results.rb` (list results); modify `mcp.rb`; Test `test/client.rb` (+ `.expected`) with a test-local in-process transport class that feeds requests to an `MCP::Server#handle_json` built in the test (and can inject a server ping / notification / wrong-id answer / an endless `nextCursor`).

**Interfaces:**
- Produces: `MCP::Client.new(transport:, max_pages: MAX_PAGES)`, `connect(client_info: nil, protocol_version: nil, capabilities: {})`, `connected?`, `server_info`, `protocol_version`, `server_capabilities`, `instructions`, `ping`, `list_tools(cursor: nil)`, `tools`, `call_tool(name: nil, tool: nil, arguments: nil)`, `list_prompts`, `prompts`, `get_prompt(name:, arguments: nil)`, `list_resources`, `resources`, `list_resource_templates`, `resource_templates`, `read_resource(uri:)`; `MCP::Client::Tool` readers; list result readers (`tools`/`prompts`/`resources`/`resource_templates`, `next_cursor`, `meta`); error classes `MCP::Client::ServerError` (code, data) and `MCP::Client::RequestHandlerError` — names, messages and return shapes exactly as upstream (read it).
- Request ids: as upstream (`SecureRandom.uuid`); if Spinel lacks securerandom, a deterministic per-client counter String and a README note.

- [ ] Step 1: `test/client.rb` — connect (answers' serverInfo/capabilities/instructions/protocolVersion read back), the request sent by connect and the `notifications/initialized` that follows (print the raw messages the fake transport saw — compare with upstream's client run against the same fake transport under CRuby), ping, tools (2 pages), call_tool success / isError / server error (-32602 raises ServerError with code and data), prompts + get_prompt, resources + read_resource + resource_templates, `max_pages` stop, injected server ping answered, Japanese text round trip.
- [ ] Step 2: FAIL. Step 3: implement. Step 4: PASS on both compilers; raw request messages identical to upstream's (except ids). Step 5: commit `MCP::Client: connect, tools, prompts, resources`.

### Task 2: `MCP::Client::Stdio`

**Files:** Create `mcp/client/stdio.rb`; modify `mcp.rb`; Test `test/client_stdio.rb` (+ `.expected`) spawning a server: build a tiny server program the test can run — e.g. `examples/stdio` binary built by the test harness is not available inside `spin test`, so spawn `ruby` with a CRuby script using this package (`ruby -I<pkg root> -e ...`) when running under CRuby, and under Spinel spawn the same script with `ruby` too (the client is what is under test; the server just needs to answer). Document this in the test.

**Interfaces:** `MCP::Client::Stdio.new(command:, args: [], env: nil, inherit_env: false, read_timeout: nil, max_line_bytes: 4 * 1024 * 1024)` implementing the transport interface; `close`.

- [ ] Steps: test (connect, tools, call_tool through a real child; read_timeout with a child that never answers → RequestHandlerError; child exiting → RequestHandlerError; env handling) → FAIL → implement (IO.popen "r+", IO.select timeout) → PASS both compilers → commit `Client::Stdio`.

### Task 3: `MCP::Client::HTTP`

**Files:** Create `mcp/client/http.rb`; modify `mcp.rb`; Test `test/client_http.rb` (+ `.expected`) against a small in-test HTTP server on 127.0.0.1 (a `TCPServer` thread serving canned / `MCP::Server#handle_json` answers: JSON reply, SSE reply with a ping request before the response, 202 for notifications, `Mcp-Session-Id` handling, 404-with-session, DELETE on close).

**Interfaces:** `MCP::Client::HTTP.new(url:, headers: {}, read_timeout: nil)` (match upstream's keywords where they exist) implementing the transport interface; `close`.

- [ ] Steps: test → FAIL → implement (net/http; SSE `data:` parsing as upstream's parser for events/ids/multi-line data) → PASS both compilers; compare request headers and bodies with upstream's `Client::HTTP` against the same stub under CRuby → commit `Client::HTTP`.

### Task 4: Docs, version 0.2.0, CI

**Files:** README (Client section: stdio and HTTP examples, the differences list for the client: popen/stderr, no OAuth/tasks/MRTR/etc.), CHANGELOG 0.2.0, `spin.toml` + `MCP::VERSION` 0.2.0, `test/args.rb.expected`, `script/check-standalone` allow-list, `.github/workflows/ci.yml` (a client example step if cheap: build `examples/client` that spawns the stdio example and calls its tool).

- [ ] Steps: edit → `ruby script/check-standalone` → `spin test` both compilers → CI example sequence → commit `0.2.0: client docs and version`.
