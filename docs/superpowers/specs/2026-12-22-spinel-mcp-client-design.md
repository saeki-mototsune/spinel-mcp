# spinel-mcp 0.2.0: MCP::Client — design

Date: 2026-12-22 · Status: approved (scope: stdio + Streamable HTTP).
Builds on the server-side specs (`2026-12-22-spinel-mcp-design.md`,
`2026-12-22-spinel-mcp-v0.2-design.md`, released as 0.1.1).

## Intent

Port the client half of ruby-sdk 1.14.0 (`MCP::Client`) so a Spinel program
can connect to MCP servers — local ones over stdio and remote ones over
Streamable HTTP — and list and call their tools, prompts and resources, with
the same API shape as the gem. Released as 0.2.0.

## Goals

1. `MCP::Client.new(transport:, max_pages: MCP::Client::MAX_PAGES)` with:
   - `connect(client_info: nil, protocol_version: nil, capabilities: {})` —
     the legacy handshake as upstream `connect_legacy`: `initialize` request
     (protocolVersion defaults to the latest handshake version 2025-11-25,
     clientInfo defaults as upstream), checks the server's answer the way
     upstream does (unsupported protocol version → error), then sends
     `notifications/initialized`. Readers: `server_info`, `protocol_version`,
     `server_capabilities`, `instructions`, `connected?`.
   - `ping`.
   - `list_tools(cursor: nil)` → result object with `tools`
     (`MCP::Client::Tool`: name, title, description, input_schema,
     output_schema, annotations, meta) and `next_cursor`; `tools` fetches all
     pages (guarded by `max_pages`, as upstream `fetch_all_pages`).
   - `call_tool(name: nil, tool: nil, arguments: nil)` → the JSON-RPC
     response Hash, as upstream.
   - `list_prompts` / `prompts`, `get_prompt(name:, arguments: nil)`.
   - `list_resources` / `resources`, `list_resource_templates` /
     `resource_templates`, `read_resource(uri:)`.
   - Errors as upstream: a JSON-RPC error answer raises
     `MCP::Client::ServerError` (message, code, data); transport failures
     raise upstream's `RequestHandlerError` equivalent. Read upstream
     `lib/mcp/client.rb` for names and messages.
   - Request ids as upstream (UUID strings via `SecureRandom.uuid`, if Spinel
     has it; else a documented fallback).
   - A server→client `ping` request arriving while waiting is answered
     automatically; any other server→client request is answered
     `-32601 Method not found`; server notifications are ignored.
2. `MCP::Client::Stdio.new(command:, args: [], env: nil, inherit_env: false,
   read_timeout: nil, max_line_bytes: 4 MiB)`:
   - spawns the server with `IO.popen([env, command, *args], "r+")`
     (Spinel has no `Open3.popen3`); the child's stderr goes to the parent's
     stderr (documented difference: upstream captures it on a thread);
   - environment: upstream passes only a small base set unless
     `inherit_env: true` — reproduce if Spinel's `IO.popen` supports
     `unsetenv_others:`, otherwise document;
   - newline-delimited JSON; `read_timeout` via `IO.select`; `close` ends the
     child (close stdin, wait, as upstream's order).
3. `MCP::Client::HTTP.new(url:, headers: {}, read_timeout: ...)` (Streamable
   HTTP, `net/http`): POST each message with
   `Accept: application/json, text/event-stream`; answer body JSON or an SSE
   stream (parse `data:` events, take the response whose id matches,
   answer server→client pings in-stream as upstream if it does); keep
   `Mcp-Session-Id` from the initialize answer and send it after; send
   `MCP-Protocol-Version` after initialize as upstream; `close` sends
   `DELETE` with the session id as upstream; 202 for notifications; HTTP
   errors mapped as upstream (404 with a session → session expired, etc.).
   https via the openssl package. No standing GET SSE stream.

## Non-goals (0.2.0)

OAuth / authorization providers, tasks, elicitation / sampling / roots
handlers and MRTR (`input_required`), completion, skills, cancellation,
`server/discover` and the modern (stateless 2026-07-28) lifecycle,
progress, the standing GET notification stream, proxies and HTTP/2.

## Constraints

- Same wire messages as upstream's client for the same calls (request
  shape, headers, ordering), except README-listed differences.
- Passes `spin test` on Spinel 2026.11.29 (CI) and matz/spinel main; CRuby
  is the oracle. Only stdlib requires outside `mcp/` that Spinel provides
  (`json`, `net/http`, `uri`, `openssl` via net/https, `securerandom` if
  available) — update `script/check-standalone`'s allow-list accordingly.
- Parsed answers are poly; narrow with `MCP::J`. Never raise anything but
  the documented error classes.
- Tests: client ↔ this package's own server in-process (a fake transport
  calling `Server#handle_json`), over stdio (spawning a built example
  server binary), and over HTTP (a spinel-http test server or a small
  TCPServer stub — builder's call; spinel-http must not become a runtime
  dependency of the package).

## Approaches considered

1. **Port the gem's client surface for the 0.2.0 scope, both transports
   (chosen).**
2. stdio only — smaller, but no remote servers.
3. Full upstream client incl. OAuth/tasks/MRTR — far larger; not needed now.

## As built (0.2.0)

Where this section and the text above differ, this section is what was built.

- Lifecycle: `initialize` only. `connect` has no `mode:` and sends no
  `server/discover` probe. The handshake is performed by the transport, as
  upstream.
- Stdio: `Process.spawn` with two `IO.pipe`s, not `IO.popen` (the Spinel
  release has none). The child's stderr is discarded (`File::NULL`), not
  passed to the parent; upstream drains it on a thread and drops it, to the
  same effect. `env:` / `inherit_env:` work as upstream. Requests are sent one
  at a time.
- Server requests are handled per transport, as upstream: stdio answers `ping`
  and leaves the rest unanswered; HTTP answers `ping` and refuses the rest
  with `-32601`.
- HTTP is opt-in: `require "mcp/client/http"` after `require "mcp"`. https
  under Spinel also needs `require "openssl"` in the program.
- HTTP sends `Accept-Encoding: identity` on every request.
- Besides the documented error classes, caller mistakes raise `ArgumentError`,
  and stdio raises `RuntimeError` before `connect` and
  `JSON::GeneratorError` for unwritable arguments, as upstream.
- The other differences are listed in the README.

## Done when

README gains a Client section (+ differences), CHANGELOG 0.2.0, version
0.2.0, tests per goal on both compilers, CI green.
